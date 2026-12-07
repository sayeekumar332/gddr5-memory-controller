`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_init_formal - formal wrapper for the power-up sequencer
//
// Drives gddr5_init with a free `start` and, after the first cycle, a free rst_n
// (a reset in the middle of the sequence is offered, and so is `start` while the
// sequence runs or after it ends). The only assumption is a reset in the first
// cycle. The mode-register table is a fixed set of 16 distinct entries; N_MRS and
// N_MRS_A choose how many are used.
//
// The specification is a timeline. With t = 0 at the first RESET# cycle after the
// accepted `start`, the wrapper adds up the stated waits to get the cycle of each
// step, and says what every output must be at each t:
//   RESET#   low for max(T_RESET,1) cycles, then
//   ATS      max(T_ATS,1) cycles, then RESET# high and
//   ATH      max(T_ATH,1) cycles, then CKE# low;
//   PWR      until T_PWR cycles after the start of ATS (and after ATS and ATH),
//   NOP      max(NOP_COUNT,1) cycles, then
//   PRECHARGE ALL, then the group A writes, the WCK wait, the group B writes,
//   REFRESH, tRFC, REFRESH, tRFC, done
// where each command is followed by its stated spacing (at least one cycle), the
// WCK wait follows the last group A write (or the PRECHARGE ALL when there is no
// group A), and cmd_valid is low and `done` high from then on, until a reset.
// The commands, bank and address are compared at every cycle, NOP between commands.
//
// Verilog-2005.   REACH = K: see the end of the file.
// -----------------------------------------------------------------------------
module gddr5_init_formal #(
    parameter T_RESET      = 3,
    parameter T_ATS        = 2,
    parameter T_ATH        = 2,
    parameter T_PWR        = 10,
    parameter CKE_AT_RESET = 0,
    parameter NOP_COUNT    = 2,
    parameter TRP          = 2,
    parameter TMRD         = 2,
    parameter WCK_WAIT     = 3,
    parameter TRFC         = 3,
    parameter N_MRS        = 3,
    parameter N_MRS_A      = 1,
    parameter REACH        = 0
) (
    input wire clk,
    input wire rst_n,
    input wire start
);
    localparam [63:0]  BANKS = 64'h0123456789ABCDEF;
    localparam [191:0] OPS   = 192'h20BD19C5FFA1E8B9A9B778319FB64976F5814DB359217111;

    wire        reset_dev_n, cke_n, cmd_valid, busy, done;
    wire [4:0]  cmd;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;

    gddr5_init #(.T_RESET(T_RESET), .T_ATS(T_ATS), .T_ATH(T_ATH), .T_PWR(T_PWR),
                 .CKE_AT_RESET(CKE_AT_RESET), .NOP_COUNT(NOP_COUNT), .TRP(TRP), .TMRD(TMRD),
                 .WCK_WAIT(WCK_WAIT), .TRFC(TRFC), .N_MRS(N_MRS), .N_MRS_A(N_MRS_A),
                 .MRS_BANKS(BANKS), .MRS_OPS(OPS)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .reset_dev_n(reset_dev_n), .cke_n(cke_n),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr),
        .busy(busy), .done(done));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- the timeline (all constants) -------------------------------------------------
    function integer mx1;                      // a wait of n takes at least one cycle
        input integer n;
        begin mx1 = (n > 1) ? n : 1; end
    endfunction
    function integer sp_mrs;                   // spacing after write i (0-based)
        input integer i;
        begin sp_mrs = mx1(TMRD + (((i + 1) == N_MRS_A) ? WCK_WAIT : 0)); end
    endfunction
    function integer t_mrs;                    // cycle of write i
        input integer i;
        integer j;
        begin
            t_mrs = T_PRE + mx1(TRP + ((N_MRS_A == 0) ? WCK_WAIT : 0));
            for (j = 0; j < i; j = j + 1) t_mrs = t_mrs + sp_mrs(j);
        end
    endfunction
    localparam R      = mx1(T_RESET);
    localparam A      = mx1(T_ATS);
    localparam H      = mx1(T_ATH);
    localparam K_END  = ((T_PWR - 1) > (A + H)) ? (T_PWR - 1) : (A + H);
    localparam T_NOP  = R + K_END + 1;
    localparam T_PRE  = T_NOP + mx1(NOP_COUNT);
    localparam T_REF1 = (N_MRS > 0) ? (t_mrs(N_MRS - 1) + sp_mrs(N_MRS - 1))
                                    : (T_PRE + mx1(TRP + ((N_MRS_A == 0) ? WCK_WAIT : 0)));
    localparam T_REF2 = T_REF1 + mx1(TRFC);
    localparam T_DONE = T_REF2 + mx1(TRFC);

    // ---- cycles since the first RESET# cycle ----------------------------------------------
    reg        m_run;
    reg [13:0] tl;
    always @(posedge clk) begin
        if (!rst_n) begin m_run <= 1'b0; tl <= 14'd0; end
        else if (!m_run) begin
            if (start) begin m_run <= 1'b1; tl <= 14'd0; end
        end else if (tl != 14'h3FFF) tl <= tl + 14'd1;
    end

    // which write is on the bus this cycle (-1: none)
    integer wi, wsel;
    always @(*) begin
        wsel = -1;
        for (wi = 0; wi < N_MRS; wi = wi + 1)
            if (m_run && tl == t_mrs(wi)) wsel = wi;
    end
    wire is_pre  = m_run && (tl == T_PRE);
    wire is_ref  = m_run && (tl == T_REF1 || tl == T_REF2);
    wire is_done = m_run && (tl >= T_DONE);

    wire        e_rst_n = m_run && (tl >= R + A);
    wire        e_cke_n = (!m_run || tl < R + A + H) ? (CKE_AT_RESET != 0) : 1'b0;
    wire [4:0]  e_cmd   = is_pre ? `GDDR5_CMD_PREALL : (wsel >= 0) ? `GDDR5_CMD_MRS :
                          is_ref ? `GDDR5_CMD_REF : `GDDR5_CMD_NOP;
    wire [3:0]  e_bank  = (wsel >= 0) ? BANKS[4*wsel +: 4] : 4'd0;
    wire [13:0] e_addr  = (wsel >= 0) ? {2'b00, OPS[12*wsel +: 12]} : 14'd0;

    always @(posedge clk) if (f_valid) begin
        assert (reset_dev_n == e_rst_n);
        assert (cke_n       == e_cke_n);
        assert (cmd_valid   == !is_done);
        assert (busy        == (m_run && !is_done));
        assert (done        == is_done);
        if (!is_done) begin
            assert (cmd == e_cmd);
            assert (cmd_bank == e_bank);
            assert (cmd_addr == e_addr);
        end
    end

    // ---- reachability ----------------------------------------------------------------------
    // REACH = K asserts that condition K never happens; the task is expected to FAIL,
    // and the failure shows the condition can be reached (see init.sby).
    //   1: the sequence ends          2: a mode-register write
    //   3: the second REFRESH         4: PRECHARGE ALL
    //   5: `start` offered while the sequence runs
    wire [7:0] reach_cond;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = done;
    assign reach_cond[2] = cmd_valid && cmd == `GDDR5_CMD_MRS;
    assign reach_cond[3] = m_run && tl == T_REF2;
    assign reach_cond[4] = cmd_valid && cmd == `GDDR5_CMD_PREALL;
    assign reach_cond[5] = start && m_run && !done;
    always @(posedge clk) if (f_valid && REACH != 0 && REACH < 6) assert (!reach_cond[REACH]);
endmodule
