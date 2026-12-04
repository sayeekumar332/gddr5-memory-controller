`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_init - power-up (initialization) sequencer
//
// Runs the controller side of the power-up sequence of the SK hynix H5GQ2H24AFR
// datasheet (Rev 1.2, section 1.1, steps 5 to 19). Steps 1 to 4 (supplies, VREF,
// stable CK) are outside the controller; `start` is asserted once they are done.
//
//   RESET# low, NOP held                       (steps 5-7)   T_RESET cycles
//   CKE# set for the ADR/CMD termination      (step 8)      T_ATS cycles, then
//   RESET# high                                              T_ATH cycles
//   CKE# low                                  (step 9)
//   wait until T_PWR cycles after the start of the CKE# setup  (step 10)
//   NOP                                       (step 11)     NOP_COUNT cycles
//   PRECHARGE ALL, then tRP                   (step 12)
//   group A mode-register writes              (steps 13-16) tMRD after each
//   wait WCK_WAIT for stable WCK              (step 17)
//   group B mode-register writes              (step 18)     tMRD after each
//   REFRESH, tRFC, REFRESH, tRFC              (step 19)
//   done
//
// Training (step 20) is not part of this module.
//
// The mode registers to write are a table supplied by the caller: entry i has a
// register number MRS_BANKS[4*i +: 4] and a 12-bit opcode MRS_OPS[12*i +: 12].
// The first N_MRS_A entries are group A; the rest are group B. Values are
// device and system specific (latencies, termination, PLL, ...) and are not
// chosen here. At most 16 entries.
//
// A command is issued in one cycle; the next one may issue N cycles later, where
// N is the stated spacing (a spacing of 0 or 1 means the next cycle). Outside
// the command cycles the module drives NOP until it is done, then releases the
// bus (cmd_valid low).
//
// All timing parameters are in clock cycles. Defaults are for tCK = 667 ps.
// Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_init #(
    parameter T_RESET      = 300000,  // RESET# low: at least 200 us
    parameter T_ATS        = 15,      // CKE# setup before RESET# rises: 10 ns
    parameter T_ATH        = 15,      // CKE# hold after RESET# rises: 10 ns
    parameter T_PWR        = 300000,  // from the start of tATS: at least 200 us
    parameter CKE_AT_RESET = 0,       // CKE# level when RESET# rises: 0 = ZQ/2, 1 = ZQ (Table 1)
    parameter NOP_COUNT    = 2,       // NOP commands before PRECHARGE ALL (at least 2)
    parameter TRP          = 18,
    parameter TMRD         = 6,       // 4 ns
    parameter WCK_WAIT     = 64,      // extra wait for stable WCK after the group A writes
    parameter TRFC         = 98,
    parameter N_MRS        = 0,       // mode-register writes, 0 to 16
    parameter N_MRS_A      = 0,       // of which before the WCK wait
    parameter [63:0]  MRS_BANKS = 64'd0,
    parameter [191:0] MRS_OPS   = 192'd0
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,         // power and clock are stable: begin

    output wire        reset_dev_n,   // device RESET# (active low)
    output wire        cke_n,         // device CKE#, to the command encoder's cke_n_in

    output wire        cmd_valid,     // a command (NOP included) is on the bus
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    output wire        busy,          // the sequence is running
    output wire        done           // the sequence has finished (stays high)
);

    localparam CW = 24;

    localparam [3:0] ST_IDLE   = 4'd0;
    localparam [3:0] ST_RESET  = 4'd1;
    localparam [3:0] ST_ATS    = 4'd2;
    localparam [3:0] ST_ATH    = 4'd3;
    localparam [3:0] ST_PWR    = 4'd4;
    localparam [3:0] ST_NOP    = 4'd5;
    localparam [3:0] ST_PRE    = 4'd6;
    localparam [3:0] ST_MRS    = 4'd7;
    localparam [3:0] ST_REF    = 4'd8;
    localparam [3:0] ST_GAP    = 4'd9;
    localparam [3:0] ST_DONE   = 4'd10;

    reg [3:0]    st;
    reg [3:0]    gap_ret;           // state after the gap
    reg [CW-1:0] cnt;               // down counter for RESET, ATS, ATH, NOP, GAP
    reg [CW-1:0] since_ats;         // cycles since the start of tATS
    reg [4:0]    idx;               // next mode-register entry
    reg          ref_second;        // the second REFRESH is next

    // A spacing of N loads N-1 into a counter that is read as 0 on the last cycle.
    function [CW-1:0] ld;
        input integer n;
        begin
            if (n > 1) ld = n[CW-1:0] - 1'b1;
            else       ld = {CW{1'b0}};
        end
    endfunction

    wire [3:0]  mrs_bank = MRS_BANKS[4*idx +: 4];
    wire [11:0] mrs_op   = MRS_OPS[12*idx +: 12];

    assign reset_dev_n = (st != ST_IDLE) && (st != ST_RESET) && (st != ST_ATS);
    assign cke_n       = ((st == ST_IDLE) || (st == ST_RESET) || (st == ST_ATS) || (st == ST_ATH))
                         ? CKE_AT_RESET[0] : 1'b0;
    assign cmd_valid   = (st != ST_DONE);
    assign cmd         = (st == ST_PRE) ? `GDDR5_CMD_PREALL :
                         (st == ST_MRS) ? `GDDR5_CMD_MRS    :
                         (st == ST_REF) ? `GDDR5_CMD_REF    : `GDDR5_CMD_NOP;
    assign cmd_bank    = (st == ST_MRS) ? mrs_bank : 4'd0;
    assign cmd_addr    = (st == ST_MRS) ? {2'b00, mrs_op} : 14'd0;
    assign busy        = (st != ST_IDLE) && (st != ST_DONE);
    assign done        = (st == ST_DONE);

    // Issue the command of this cycle; go to nx after a gap of gn cycles.
    // (A gap of 0 or 1 goes straight to nx.)
    reg [3:0]    nx;
    reg [CW-1:0] gn;
    wire [4:0]   idx1 = idx + 5'd1;

    always @* begin
        nx = ST_DONE;
        gn = 0;
        case (st)
            ST_PRE: begin
                nx = (N_MRS > 0) ? ST_MRS : ST_REF;
                gn = TRP + ((N_MRS_A == 0) ? WCK_WAIT : 0);
            end
            ST_MRS: begin
                nx = (idx1 == N_MRS) ? ST_REF : ST_MRS;
                gn = TMRD + ((idx1 == N_MRS_A) ? WCK_WAIT : 0);
            end
            ST_REF: begin
                nx = ref_second ? ST_DONE : ST_REF;
                gn = TRFC;
            end
            default: ;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            st         <= ST_IDLE;
            gap_ret    <= ST_IDLE;
            cnt        <= {CW{1'b0}};
            since_ats  <= {CW{1'b0}};
            idx        <= 5'd0;
            ref_second <= 1'b0;
        end else begin
            if (st == ST_ATS || st == ST_ATH || st == ST_PWR)
                since_ats <= since_ats + 1'b1;

            case (st)
                ST_IDLE: begin
                    if (start) begin
                        st  <= ST_RESET;
                        cnt <= ld(T_RESET);
                    end
                end
                ST_RESET: begin
                    if (cnt == 0) begin
                        st        <= ST_ATS;
                        cnt       <= ld(T_ATS);
                        since_ats <= {CW{1'b0}};
                    end else cnt <= cnt - 1'b1;
                end
                ST_ATS: begin
                    if (cnt == 0) begin
                        st  <= ST_ATH;
                        cnt <= ld(T_ATH);
                    end else cnt <= cnt - 1'b1;
                end
                ST_ATH: begin
                    if (cnt == 0) st <= ST_PWR;
                    else          cnt <= cnt - 1'b1;
                end
                ST_PWR: begin
                    if (since_ats >= T_PWR - 1) begin
                        st  <= ST_NOP;
                        cnt <= ld(NOP_COUNT);
                    end
                end
                ST_NOP: begin
                    if (cnt == 0) st <= ST_PRE;
                    else          cnt <= cnt - 1'b1;
                end
                ST_PRE, ST_MRS, ST_REF: begin
                    if (st == ST_MRS) idx <= idx1;
                    if (st == ST_REF) ref_second <= 1'b1;
                    if (gn > 1) begin
                        st      <= ST_GAP;
                        gap_ret <= nx;
                        cnt     <= gn - 2;
                    end else begin
                        st <= nx;
                    end
                end
                ST_GAP: begin
                    if (cnt == 0) st <= gap_ret;
                    else          cnt <= cnt - 1'b1;
                end
                default: ;      // ST_DONE: stay
            endcase
        end
    end

endmodule
