`timescale 1ns/1ps
// gddr5_addr_train: address training sequencer (JESD212C.01 5.2, datasheet 3.2).
//
// On a rising edge of `start` and with all banks idle it
//   1. enters address training mode (MRS to MR15 with the ADT bit set) and waits TMRD,
//   2. sweeps the address delay tap from 0 to NTAP-1. At each tap it sends NPAT patterns
//      with the special READ (command ADTRD). The device echoes the address pins on
//      DQ/DBI_n (Table 11); the echo is compared with the pattern. A tap passes when
//      every pattern comes back unchanged (it stops at the first mismatch),
//   3. takes the longest run of passing taps (the first one if two are equally long). If
//      it is at least MIN_WIDTH taps wide, the tap goes back to 0 and up to the middle of
//      the run, otherwise the training has failed and the tap stays at 0,
//   4. leaves training mode (MRS to MR15 with ADT clear) and waits TMRD + TADZ,
//   5. pulses `done`. `ok` / `fail` tell the result; `win_start`, `win_len` and `tap`
//      report the window and the final tap.
// The delay line itself is not part of this project (no PHY): it is driven through
// `adt_zero` (go to the smallest delay) and `adt_step` (one step up). Only the address
// pins move; the MRS commands that enter and leave the mode are single data rate and
// work without training (datasheet 4.10).
//
// Pattern bits are {BA3..BA0, A13..A0}. The caller supplies the MR15 opcodes. The
// commands go out as single-cycle strobes on cmd_*; the parent routes them through the
// core's external command port and holds the scheduler while `active` is high.
// Not covered: address bus inversion (ABI) during training, which the standard suggests
// training together with the address pins; run with ABI off.
`include "gddr5_cmds.vh"
module gddr5_addr_train #(
    parameter TMRD         = 6,
    parameter TADZ         = 4,       // cycles to wait after leaving the mode
    parameter SAMPLE_DLY   = 3,       // cycles from the READ cycle to the sampling cycle (>= 1);
                                      // must cover the encoder stage and tADR
    parameter SETTLE       = 2,       // cycles after a tap change before the next READ
    parameter NTAP         = 32,      // number of taps swept, 2..255
    parameter NPAT         = 38,      // patterns per tap, 1..38
    parameter PAT_FIRST    = 0,       // index of the first pattern used (PAT_FIRST + NPAT <= 38);
                                      // lets a short list reach every pin, e.g. in a proof
    parameter MIN_WIDTH    = 3,
    parameter HAS_A12A13   = 1,
    parameter [11:0] ENTER_OP = 12'h400,   // MR15, A10 = 1
    parameter [11:0] EXIT_OP  = 12'h000
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,         // a rising edge requests training
    input  wire        all_idle,
    input  wire [31:0] dq,            // device outputs, sampled in the sampling cycle
    input  wire [3:0]  dbi_n,

    output wire        cmd_valid,
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    output wire        adt_zero,      // ask the PHY for the smallest address delay
    output wire        adt_step,      // one step more delay

    output wire        busy,
    output wire        active,
    output wire        done,          // one cycle at the end of every run
    output reg         ok,
    output reg         fail,
    output reg  [7:0]  tap,           // current tap
    output reg  [7:0]  win_start,     // longest passing run of the last sweep
    output reg  [7:0]  win_len
);
    localparam [3:0] S_IDLE = 4'd0, S_CONF = 4'd1, S_ENT = 4'd2, S_RD = 4'd3, S_SMP = 4'd4,
                     S_TAPEND = 4'd5, S_STEP = 4'd6, S_DEC = 4'd7, S_ZERO = 4'd8,
                     S_MOVE = 4'd9, S_EXIT = 4'd10, S_FIN = 4'd11, S_W = 4'd12;
    localparam [15:0] G_MRD = (TMRD > 1) ? TMRD : 1;
    localparam [15:0] G_SMP = (SAMPLE_DLY > 1) ? SAMPLE_DLY : 1;
    localparam [15:0] G_SET = (SETTLE > 1) ? SETTLE : 1;
    localparam [15:0] G_EXT = G_MRD + TADZ;
    localparam [17:0] CMP_MASK = (HAS_A12A13 != 0) ? 18'h3FFFF : 18'h3CFFF;  // A13, A12 absent

    // test pattern i: walking one (0..17), walking zero (18..35), then two checkerboards
    function [17:0] pat;
        input [5:0] i;
        reg [17:0] one;
        begin
            one = 18'd1 << ((i < 6'd18) ? i : (i - 6'd18));
            if (i < 6'd18)       pat = one;
            else if (i < 6'd36)  pat = ~one;
            else if (i == 6'd36) pat = 18'h2AAAA;
            else                 pat = 18'h15555;
        end
    endfunction

    // Table 11: address bit seen on the DQ / DBI_n pins (bytes 0 and 2)
    // (the duplicate bytes 1 and 3 are allowed but not required by the standard: not read)
    /* verilator lint_off UNUSEDSIGNAL */
    function [17:0] echo;
        input [31:0] q;
        input [3:0]  d;
        begin
            echo[10] = q[0];  echo[9]  = q[2];  echo[14] = q[4];   // A10 A9 BA0
            echo[17] = q[6];  echo[16] = q[16]; echo[15] = q[18];  // BA3 BA2 BA1
            echo[11] = q[20]; echo[8]  = q[22]; echo[12] = d[0];   // A11 A8 A12
            echo[0]  = q[1];  echo[1]  = q[3];  echo[2]  = q[5];   // A0 A1 A2
            echo[3]  = q[7];  echo[4]  = q[17]; echo[5]  = q[19];  // A3 A4 A5
            echo[6]  = q[21]; echo[7]  = q[23]; echo[13] = d[2];   // A6 A7 A13
        end
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */

    reg [3:0]  st, tgt;
    reg [15:0] cnt;
    reg [5:0]  pi;
    reg        pend, start_q, bad, in_run;
    reg [7:0]  run_start, run_len, target;

    wire [17:0] p_now  = pat(pi + PAT_FIRST[5:0]);
    wire [17:0] e_now  = echo(dq, dbi_n);
    wire        miss   = ((e_now ^ p_now) & CMP_MASK) != 18'd0;
    wire [7:0]  ntap_m = NTAP - 1;

    assign cmd_valid = (st == S_ENT) || (st == S_RD) || (st == S_EXIT);
    assign cmd       = (st == S_RD) ? `GDDR5_CMD_ADTRD : `GDDR5_CMD_MRS;
    assign cmd_bank  = (st == S_RD) ? p_now[17:14] : 4'hF;
    assign cmd_addr  = (st == S_RD) ? p_now[13:0] : {2'b00, (st == S_EXIT) ? EXIT_OP : ENTER_OP};
    assign adt_zero  = (st == S_ENT) || (st == S_ZERO);
    assign adt_step  = (st == S_STEP) || (st == S_MOVE && tap != target);
    assign busy      = (st != S_IDLE) || pend;
    assign active    = (st != S_IDLE);
    assign done      = (st == S_FIN);

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_IDLE; tgt <= S_IDLE; cnt <= 16'd0; pi <= 6'd0; pend <= 1'b0; start_q <= 1'b0;
            bad <= 1'b0; in_run <= 1'b0; run_start <= 8'd0; run_len <= 8'd0; target <= 8'd0;
            ok <= 1'b0; fail <= 1'b0; tap <= 8'd0; win_start <= 8'd0; win_len <= 8'd0;
        end else begin
            start_q <= start;
            if (start && !start_q) pend <= 1'b1;
            case (st)
                S_IDLE: if (pend && all_idle) st <= S_CONF;
                // all_idle must still hold one cycle later (see gddr5_wck_train)
                S_CONF: begin
                    if (all_idle) begin
                        pend <= 1'b0; ok <= 1'b0; fail <= 1'b0; st <= S_ENT;
                    end else st <= S_IDLE;
                end
                S_ENT: begin
                    tap <= 8'd0; pi <= 6'd0; bad <= 1'b0; in_run <= 1'b0;
                    run_start <= 8'd0; run_len <= 8'd0; win_start <= 8'd0; win_len <= 8'd0;
                    cnt <= G_MRD - 16'd1; tgt <= S_RD; st <= S_W;
                end
                S_RD: begin cnt <= G_SMP - 16'd1; tgt <= S_SMP; st <= S_W; end
                S_SMP: begin
                    if (miss) begin
                        bad <= 1'b1; st <= S_TAPEND;
                    end else if (pi == NPAT - 1) st <= S_TAPEND;
                    else begin pi <= pi + 6'd1; st <= S_RD; end
                end
                S_TAPEND: begin
                    if (!bad) begin
                        if (!in_run) begin
                            in_run <= 1'b1; run_start <= tap; run_len <= 8'd1;
                            if (win_len == 8'd0) begin win_start <= tap; win_len <= 8'd1; end
                        end else begin
                            run_len <= run_len + 8'd1;
                            if (run_len + 8'd1 > win_len) begin
                                win_start <= run_start; win_len <= run_len + 8'd1;
                            end
                        end
                    end else in_run <= 1'b0;
                    st <= (tap == ntap_m) ? S_DEC : S_STEP;
                end
                S_STEP: begin
                    tap <= tap + 8'd1; pi <= 6'd0; bad <= 1'b0;
                    cnt <= G_SET - 16'd1; tgt <= S_RD; st <= S_W;
                end
                S_DEC: begin
                    if (win_len >= MIN_WIDTH) begin
                        target <= win_start + ((win_len - 8'd1) >> 1); ok <= 1'b1;
                    end else begin
                        target <= 8'd0; fail <= 1'b1;
                    end
                    st <= S_ZERO;
                end
                S_ZERO: begin
                    tap <= 8'd0; cnt <= G_SET - 16'd1; tgt <= S_MOVE; st <= S_W;
                end
                S_MOVE: begin
                    if (tap == target) begin
                        st <= S_EXIT;
                    end else begin
                        tap <= tap + 8'd1; cnt <= G_SET - 16'd1; tgt <= S_MOVE; st <= S_W;
                    end
                end
                S_EXIT: begin cnt <= G_EXT - 16'd1; tgt <= S_FIN; st <= S_W; end
                S_W: begin
                    if (cnt == 16'd0) st <= tgt; else cnt <= cnt - 16'd1;
                end
                S_FIN: st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
