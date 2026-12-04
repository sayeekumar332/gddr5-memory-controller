`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_power - power-down and self-refresh manager
//
// Sequences the device into and out of precharge power-down (CKE# high, banks idle)
// and self-refresh (SRE command with CKE# high), per the SK hynix H5GQ2H24AFR
// datasheet sections 5.16 and 5.17 and Tables 27 to 29 and 44. It drives CKE#, the
// SRE and REFRESH commands (through the core's external command port), the core's
// `drain` and `hold`, and the refresh pause `ref_sync`.
//
//   request (req_sr, or req_pd and no refresh due)
//   DRAIN   core starts nothing new and precharges all; wait for the last READ or
//           WRITE to finish (tRDSRE, tWRSRE), every bank idle, and an empty bus
//   ENTRY   one cycle: CKE# high; for self-refresh the SRE command
//   PD / SR hold CKE# high for at least tPD (tCKE, tCKSRE + tCKSRX) from the entry
//   EXIT    CKE# low with NOP/DES; tXPN (power-down) or tXSNRW (self-refresh) before
//           the next command
//   REFCMD  self-refresh only: one REFRESH (impedance update, datasheet Figure 74),
//   RFC     then tRFC
//   TRAIN   optional: wait for train_done (WCK2CK training before any READ or WRITE)
//
// Power-down also ends when a refresh is due (ref_due), since the device cannot be
// refreshed in power-down; it is entered again once the refresh is done. Entering
// self-refresh from power-down goes through an exit first.
//
// A spacing of N cycles means the next step starts at least N cycles later. Counters
// are loaded with N - 1 when N > 1 (0 otherwise). Entry waits one cycle longer than
// the minimum, and so do the dwell and tRFC waits.
//
// All times are in clock cycles. Defaults are for the 6.0 Gbps grade at 1.5 V
// (tCK = 667 ps, CL 17, WL 5). Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_power #(
    parameter TCKE    = 16,    // CKE# minimum high and low pulse width
    parameter TCKSRE  = 16,    // valid CK after self-refresh entry
    parameter TCKSRX  = 16,    // valid CK before self-refresh exit
    parameter TPD     = 16,    // power-down entry to exit
    parameter TXPN    = 17,    // power-down exit to next command
    parameter TXSNRW  = 98,    // self-refresh exit to a non-READ/WRITE command (tRFC)
    parameter TRFC    = 98,
    parameter TRDSRE  = 19,    // READ to entry: CL + 2
    parameter TWRSRE  = 44,    // WRITE to entry: WL + BL/4 + 1 + max(tDAL, CRCWL + 2)
    parameter TRAIN_EN = 0,    // 1: wait for train_done after self-refresh exit
    parameter TRAIN_PD = 0     // 1: also after power-down exit (when TRAIN_EN = 1)
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        en,          // initialization is done
    input  wire        req_pd,      // wanted: power-down (level)
    input  wire        req_sr,      // wanted: self-refresh (level); wins over req_pd
    input  wire        ref_due,     // a refresh is due: leave or do not enter power-down
    input  wire        train_done,  // WCK2CK training finished (pulse)

    // from the core
    input  wire        all_idle,    // every bank idle, tRP and tRC elapsed
    input  wire        obs_valid,   // a command is on the bus this cycle
    input  wire [4:0]  obs_cmd,

    // to the core and the encoder
    output wire        cke_n,
    output wire        pm_valid,    // external command: SRE or REFRESH
    output wire [4:0]  pm_cmd,
    output wire        drain,
    output wire        hold,
    output wire        ref_sync,

    output wire        in_pd,
    output wire        in_sr,
    output wire        need_train,
    output wire        busy
);
    localparam CW = 16;

    function [CW-1:0] ld;
        input integer n;
        begin
            ld = (n > 1) ? (n[CW-1:0] - 1'b1) : {CW{1'b0}};
        end
    endfunction

    function integer imax;
        input integer a, b;
        begin
            imax = (a > b) ? a : b;
        end
    endfunction

    localparam D_PD   = imax(TPD, TCKE);
    localparam D_SR   = imax(TCKE, TCKSRE + TCKSRX);
    localparam W_XPN  = imax(TXPN, TCKE);
    localparam W_XSR  = imax(TXSNRW, TCKE);

    localparam [3:0] S_OFF = 4'd0, S_ACT = 4'd1, S_DRAIN = 4'd2, S_ENTRY = 4'd3,
                     S_PD = 4'd4, S_SR = 4'd5, S_XPD = 4'd6, S_XSR = 4'd7,
                     S_REF = 4'd8, S_RFC = 4'd9, S_TRAIN = 4'd10;

    reg [3:0]    st;
    reg          mode_sr;               // the mode latched in DRAIN
    reg [CW-1:0] cnt;
    reg [CW-1:0] rd_t, wr_t;            // time left after the last READ / WRITE

    wire is_rd = obs_valid && (obs_cmd == `GDDR5_CMD_RD || obs_cmd == `GDDR5_CMD_RDA ||
                               obs_cmd == `GDDR5_CMD_RDTR);
    wire is_wr = obs_valid && (obs_cmd == `GDDR5_CMD_WOM  || obs_cmd == `GDDR5_CMD_WOMA ||
                               obs_cmd == `GDDR5_CMD_WSM  || obs_cmd == `GDDR5_CMD_WSMA ||
                               obs_cmd == `GDDR5_CMD_WDM  || obs_cmd == `GDDR5_CMD_WDMA ||
                               obs_cmd == `GDDR5_CMD_WRTR);

    wire quiet   = (rd_t == 0) && (wr_t == 0) && all_idle && !obs_valid;
    wire want_dn = req_sr || (req_pd && !ref_due);

    always @(posedge clk) begin
        if (!rst_n) begin
            st      <= S_OFF;
            mode_sr <= 1'b0;
            cnt     <= {CW{1'b0}};
            rd_t    <= {CW{1'b0}};
            wr_t    <= {CW{1'b0}};
        end else begin
            if (is_rd)          rd_t <= ld(TRDSRE);
            else if (rd_t != 0) rd_t <= rd_t - 1'b1;
            if (is_wr)          wr_t <= ld(TWRSRE);
            else if (wr_t != 0) wr_t <= wr_t - 1'b1;

            case (st)
                S_OFF: if (en) st <= S_ACT;
                S_ACT: begin
                    if (want_dn) begin
                        st      <= S_DRAIN;
                        mode_sr <= req_sr;
                    end
                end
                S_DRAIN: begin
                    if (!mode_sr && req_sr) mode_sr <= 1'b1;      // upgrade to self-refresh
                    else if (mode_sr ? !req_sr : !req_pd) st <= S_ACT;
                    else if (quiet && (mode_sr || !ref_due)) begin
                        st  <= S_ENTRY;
                        cnt <= ld(mode_sr ? D_SR : D_PD);
                    end
                end
                S_ENTRY: st <= mode_sr ? S_SR : S_PD;
                S_PD: begin
                    if (cnt != 0) cnt <= cnt - 1'b1;
                    else if (!req_pd || ref_due || req_sr) begin
                        st  <= S_XPD;
                        cnt <= ld(W_XPN);
                    end
                end
                S_SR: begin
                    if (cnt != 0) cnt <= cnt - 1'b1;
                    else if (!req_sr) begin
                        st  <= S_XSR;
                        cnt <= ld(W_XSR);
                    end
                end
                S_XPD: begin
                    if (cnt != 0) cnt <= cnt - 1'b1;
                    else st <= (TRAIN_EN != 0 && TRAIN_PD != 0) ? S_TRAIN : S_ACT;
                end
                S_XSR: begin
                    if (cnt != 0) cnt <= cnt - 1'b1;
                    else st <= S_REF;
                end
                S_REF: begin
                    st  <= S_RFC;
                    cnt <= ld(TRFC);
                end
                S_RFC: begin
                    if (cnt != 0) cnt <= cnt - 1'b1;
                    else st <= (TRAIN_EN != 0) ? S_TRAIN : S_ACT;
                end
                S_TRAIN: if (train_done) st <= S_ACT;
                default: st <= S_OFF;
            endcase
        end
    end

    assign cke_n    = (st == S_ENTRY) || (st == S_PD) || (st == S_SR);
    assign pm_valid = ((st == S_ENTRY) && mode_sr) || (st == S_REF);
    assign pm_cmd   = (st == S_REF) ? `GDDR5_CMD_REF : `GDDR5_CMD_SRE;
    assign drain    = (st == S_DRAIN);
    assign hold     = (st != S_OFF) && (st != S_ACT) && (st != S_DRAIN);
    assign ref_sync = mode_sr && ((st == S_ENTRY) || (st == S_SR) || (st == S_XSR) ||
                                  (st == S_REF) || (st == S_RFC));
    assign in_pd    = (st == S_PD);
    assign in_sr    = (st == S_SR);
    assign need_train = (st == S_TRAIN);
    assign busy     = (st != S_OFF) && (st != S_ACT);

endmodule
