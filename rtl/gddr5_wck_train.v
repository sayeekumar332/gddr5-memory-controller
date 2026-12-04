`timescale 1ns/1ps
// gddr5_wck_train: WCK2CK training sequencer (SK hynix H5GQ2H24AFR, section 3.3).
//
// On a rising edge of `start` and with all banks idle it
//   1. enters training mode (MRS to MR3, A4 = 1) and waits TMRD,
//   2. checks the starting reading of both phase detectors (EDC0 for WCK01,
//      EDC2 for WCK23); a channel that reads "late" gets one inversion-bit
//      change (MRS to MR3) and is checked again,
//   3. sweeps each channel's delay up until its reading changes from early to
//      late, then moves back BACKOFF steps,
//   4. when PLL_ON = 1, resets the PLL (MRS to MR1) and waits TLK,
//   5. exits training mode (MRS to MR3, A4 = 0) and waits TMRD,
//   6. pulses `done`. `ok` tells whether both channels were aligned.
// The mode-register values are supplied by the caller: ENTER_OPS and EXIT_OPS
// hold four 12-bit values each, indexed by {WCK23 inverted, WCK01 inverted}.
// Commands go out as single-cycle MRS strobes on cmd_*; the caller routes them
// through the core's external command port and holds the scheduler.
`include "gddr5_cmds.vh"
module gddr5_wck_train #(
    parameter TMRD       = 6,
    parameter TLK        = 60000,   // placeholder: the datasheet text gives no number
    parameter SETTLE     = 4,
    parameter CONFIRM    = 3,
    parameter MAX_STEPS  = 64,
    parameter BACKOFF    = 0,
    parameter PLL_ON     = 0,
    parameter INV_FIX    = 1,
    parameter [47:0] ENTER_OPS = 48'd0,
    parameter [47:0] EXIT_OPS  = 48'd0,
    parameter [11:0] PLLRST_OP = 12'd0
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,         // a rising edge requests training
    input  wire        all_idle,
    input  wire        edc01_early,   // phase detector of WCK01: 1 early, 0 late
    input  wire        edc23_early,

    output wire        cmd_valid,     // an MRS command is on cmd_* this cycle
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    output wire        wck_zero,      // ask the PHY for the smallest WCK delay
    output wire        wck01_step,
    output wire        wck01_inc,
    output wire        wck23_step,
    output wire        wck23_inc,

    output wire        busy,          // a request is waiting or a run is going
    output wire        active,        // a run is going: the parent holds the scheduler
    output wire        done,          // one cycle at the end of every run
    output reg         ok,            // last run aligned both channels
    output reg         fail,          // last run did not
    output wire        inv01,         // WCK01 inversion bit as written to MR3
    output wire        inv23
);
    localparam [3:0] S_IDLE = 4'd0, S_ENT = 4'd1, S_CHKG = 4'd2, S_CHK = 4'd3,
                     S_INV = 4'd4, S_SWG = 4'd5, S_SW = 4'd6, S_PLL = 4'd7,
                     S_EXIT = 4'd8, S_FIN = 4'd9, S_W = 4'd10, S_CONF = 4'd11;
    localparam [17:0] G_MRD = TMRD;
    localparam [17:0] G_LK  = (TLK > TMRD) ? TLK : TMRD;   // never closer than tMRD

    function [17:0] w2;
        input [17:0] g;
        begin
            w2 = (g > 18'd2) ? (g - 18'd2) : 18'd0;
        end
    endfunction

    reg [3:0]  st, tgt;
    reg [17:0] cnt;
    reg        pend, start_q, tried, f0, f1, i01, i23;

    wire c0_fin, c1_fin, c0_ok, c1_ok, c0_late, c1_late;
    reg  go_chk, go_sweep;

    gddr5_wck_ch #(.SETTLE(SETTLE), .CONFIRM(CONFIRM), .MAX_STEPS(MAX_STEPS), .BACKOFF(BACKOFF))
        u_c0 (.clk(clk), .rst_n(rst_n), .go_chk(go_chk), .go_sweep(go_sweep),
              .edc_early(edc01_early), .step(wck01_step), .inc(wck01_inc),
              .fin(c0_fin), .r_ok(c0_ok), .r_late(c0_late));
    gddr5_wck_ch #(.SETTLE(SETTLE), .CONFIRM(CONFIRM), .MAX_STEPS(MAX_STEPS), .BACKOFF(BACKOFF))
        u_c1 (.clk(clk), .rst_n(rst_n), .go_chk(go_chk), .go_sweep(go_sweep),
              .edc_early(edc23_early), .step(wck23_step), .inc(wck23_inc),
              .fin(c1_fin), .r_ok(c1_ok), .r_late(c1_late));

    wire [1:0]  idx    = {i23, i01};
    wire [11:0] op_ent = ENTER_OPS[12*idx +: 12];
    wire [11:0] op_ext = EXIT_OPS[12*idx +: 12];

    assign cmd_valid = (st == S_ENT) || (st == S_INV) || (st == S_PLL) || (st == S_EXIT);
    assign cmd       = `GDDR5_CMD_MRS;
    assign cmd_bank  = (st == S_PLL) ? 4'd1 : 4'd3;
    assign cmd_addr  = {2'b00, (st == S_PLL) ? PLLRST_OP : (st == S_EXIT) ? op_ext : op_ent};
    assign wck_zero  = (st == S_ENT);
    assign busy      = (st != S_IDLE) || pend;
    assign active    = (st != S_IDLE);
    assign done      = (st == S_FIN);
    assign inv01     = i01;
    assign inv23     = i23;

    wire both = f0 && f1;
    wire chk_ok  = c0_ok && c1_ok;
    wire chk_fix = (c0_ok || c0_late) && (c1_ok || c1_late);

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_IDLE; tgt <= S_IDLE; cnt <= 18'd0; pend <= 1'b0; start_q <= 1'b0;
            tried <= 1'b0; f0 <= 1'b0; f1 <= 1'b0; i01 <= 1'b0; i23 <= 1'b0;
            ok <= 1'b0; fail <= 1'b0; go_chk <= 1'b0; go_sweep <= 1'b0;
        end else begin
            start_q <= start;
            if (start && !start_q) pend <= 1'b1;
            go_chk <= 1'b0; go_sweep <= 1'b0;
            if (c0_fin) f0 <= 1'b1;
            if (c1_fin) f1 <= 1'b1;
            case (st)
                S_IDLE: if (pend && all_idle) st <= S_CONF;
                // all_idle must still hold one cycle later, with the parent holding the
                // scheduler and refresh (active): a refresh issued in the accepting cycle
                // would show up here as a bank that is not idle.
                S_CONF: begin
                    if (all_idle) begin
                        pend <= 1'b0; tried <= 1'b0; ok <= 1'b0; fail <= 1'b0; st <= S_ENT;
                    end else st <= S_IDLE;
                end
                S_ENT, S_INV: begin
                    if (G_MRD > 18'd1) begin st <= S_W; cnt <= w2(G_MRD); tgt <= S_CHKG; end
                    else st <= S_CHKG;
                end
                S_CHKG: begin go_chk <= 1'b1; f0 <= 1'b0; f1 <= 1'b0; st <= S_CHK; end
                S_CHK: if (both) begin
                    if (chk_ok) st <= S_SWG;
                    else if (INV_FIX != 0 && !tried && chk_fix) begin
                        tried <= 1'b1;
                        if (c0_late) i01 <= ~i01;
                        if (c1_late) i23 <= ~i23;
                        st <= S_INV;
                    end else begin
                        fail <= 1'b1; st <= S_EXIT;
                    end
                end
                S_SWG: begin go_sweep <= 1'b1; f0 <= 1'b0; f1 <= 1'b0; st <= S_SW; end
                S_SW: if (both) begin
                    if (c0_ok && c1_ok) begin
                        ok <= 1'b1;
                        st <= (PLL_ON != 0) ? S_PLL : S_EXIT;
                    end else begin
                        fail <= 1'b1; st <= S_EXIT;
                    end
                end
                S_PLL: begin
                    if (G_LK > 18'd1) begin st <= S_W; cnt <= w2(G_LK); tgt <= S_EXIT; end
                    else st <= S_EXIT;
                end
                S_EXIT: begin
                    if (G_MRD > 18'd1) begin st <= S_W; cnt <= w2(G_MRD); tgt <= S_FIN; end
                    else st <= S_FIN;
                end
                S_W: begin
                    if (cnt == 18'd0) st <= tgt; else cnt <= cnt - 18'd1;
                end
                S_FIN: st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
