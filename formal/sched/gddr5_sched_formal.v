`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_sched_formal - formal wrapper for the in-order command scheduler
//
// Drives gddr5_sched with every input free: the request (valid, write, bank, row,
// column), `hold`, the 16 bank states (row valid, open row, can_act, can_rd,
// can_wr, can_pre) and the timing flags (t_act_ok, t_rd_ok, t_wr_ok, t_pre_ok), and,
// after the first cycle, rst_n. The bank and timing inputs are not tied to the
// commands issued, so every combination is offered, including a row that appears or
// vanishes without a command. The only assumption is a reset in the first cycle.
//
// The model holds the request in its own registers and decides, from the header:
//   - one request is held at a time; it is accepted when valid and ready, and
//     ready is high when nothing is held or in the cycle the held request finishes;
//   - hit (row valid and equal), miss (row valid and different), empty (row invalid);
//   - a hit issues READ or WRITE (RDA / WOMA with auto-precharge) when the bank and
//     timing flags for that command are both high; a miss issues PRECHARGE; an
//     empty bank issues ACTIVE (the row on the address field); nothing issues while
//     `hold` is high or no request is held;
//   - with WMASK_EN, a write whose host mask (bit beat*4 + byte, 1 = inhibit) is zero issues
//     WOM (WOMA); with a non-zero mask it issues WDM (WDMA) when byte 0 equals byte 1 and byte 2
//     equals byte 3 in every beat (and MASK_FORCE_WSM is 0), else WSM (WSMA); cmd_wmask is the
//     mask of the held request (zero when WMASK_EN = 0);
//   - the strobes go to the bank of the held request only, and the timing tracker
//     sees the same command; `done` is the column command.
// Rules checked without the model: at most one strobe per cycle; a strobe only
// with its two legality flags high; no command while `hold` is high.
// Verilog-2005.   REACH = K: see the end of the file.
// -----------------------------------------------------------------------------
module gddr5_sched_formal #(
    parameter AUTO_PRECHARGE = 0,
    parameter WMASK_EN       = 0,
    parameter MASK_FORCE_WSM = 0,
    parameter REACH          = 0
) (
    input wire         clk,
    input wire         rst_n,
    input wire         req_valid,
    input wire         req_write,
    input wire [3:0]   req_bank,
    input wire [13:0]  req_row,
    input wire [6:0]   req_col,
    input wire [31:0]  req_wmask,
    input wire         hold,
    input wire [15:0]  bank_row_valid,
    input wire [223:0] bank_open_row,
    input wire [15:0]  bank_can_act,
    input wire [15:0]  bank_can_rd,
    input wire [15:0]  bank_can_wr,
    input wire [15:0]  bank_can_pre,
    input wire [15:0]  t_act_ok,
    input wire [15:0]  t_rd_ok,
    input wire [15:0]  t_wr_ok,
    input wire         t_pre_ok
);
    wire        req_ready, cmd_valid, bank_ap, t_issue_act, t_issue_rd, t_issue_wr, t_issue_pre;
    wire        busy, done;
    wire [4:0]  cmd;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;
    wire [15:0] bank_act, bank_rd, bank_wr, bank_pre;
    wire [31:0] cmd_wmask;

    gddr5_sched #(.AUTO_PRECHARGE(AUTO_PRECHARGE), .WMASK_EN(WMASK_EN),
                  .MASK_FORCE_WSM(MASK_FORCE_WSM)) dut (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_bank(req_bank), .req_row(req_row), .req_col(req_col), .req_wmask(req_wmask), .hold(hold),
        .bank_row_valid(bank_row_valid), .bank_open_row(bank_open_row),
        .bank_can_act(bank_can_act), .bank_can_rd(bank_can_rd), .bank_can_wr(bank_can_wr),
        .bank_can_pre(bank_can_pre), .t_act_ok(t_act_ok), .t_rd_ok(t_rd_ok),
        .t_wr_ok(t_wr_ok), .t_pre_ok(t_pre_ok),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr), .cmd_wmask(cmd_wmask),
        .bank_act(bank_act), .bank_rd(bank_rd), .bank_wr(bank_wr), .bank_pre(bank_pre),
        .bank_ap(bank_ap), .t_issue_act(t_issue_act), .t_issue_rd(t_issue_rd),
        .t_issue_wr(t_issue_wr), .t_issue_pre(t_issue_pre), .busy(busy), .done(done));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- model: the held request -------------------------------------------------
    reg        m_have, m_wr;
    reg [3:0]  m_bank;
    reg [13:0] m_row;
    reg [6:0]  m_col;
    reg [31:0] m_mask;

    // the state of the held request's bank, picked one bank at a time
    reg        s_valid, s_can_act, s_can_rd, s_can_wr, s_can_pre, s_t_act, s_t_rd, s_t_wr;
    reg [13:0] s_row;
    integer    bi;
    always @(*) begin
        s_valid = 1'b0; s_can_act = 1'b0; s_can_rd = 1'b0; s_can_wr = 1'b0; s_can_pre = 1'b0;
        s_t_act = 1'b0; s_t_rd = 1'b0; s_t_wr = 1'b0; s_row = 14'd0;
        for (bi = 0; bi < 16; bi = bi + 1) begin
            if (m_bank == bi) begin
                s_valid   = bank_row_valid[bi];
                s_row     = bank_open_row[14*bi +: 14];
                s_can_act = bank_can_act[bi]; s_can_rd = bank_can_rd[bi];
                s_can_wr  = bank_can_wr[bi];  s_can_pre = bank_can_pre[bi];
                s_t_act   = t_act_ok[bi];     s_t_rd = t_rd_ok[bi]; s_t_wr = t_wr_ok[bi];
            end
        end
    end

    wire m_hit   = s_valid && (s_row == m_row);
    wire m_miss  = s_valid && (s_row != m_row);
    wire m_empty = !s_valid;
    wire m_col_c = m_hit && (m_wr ? (s_can_wr && s_t_wr) : (s_can_rd && s_t_rd));
    wire m_pre_c = m_miss && s_can_pre && t_pre_ok;
    wire m_act_c = m_empty && s_can_act && s_t_act;
    wire m_run   = m_have && !hold;
    wire e_col   = m_run && m_col_c;
    wire e_pre   = m_run && m_pre_c;
    wire e_act   = m_run && m_act_c;
    wire e_ready = !m_have || e_col;

    always @(posedge clk) begin
        if (!rst_n) begin
            m_have <= 1'b0; m_wr <= 1'b0; m_bank <= 4'd0; m_row <= 14'd0; m_col <= 7'd0; m_mask <= 32'd0;
        end else if (req_valid && e_ready) begin
            m_have <= 1'b1; m_wr <= req_write; m_bank <= req_bank; m_row <= req_row;
            m_col <= req_col; m_mask <= (WMASK_EN != 0) ? req_wmask : 32'd0;
        end else if (e_col) begin
            m_have <= 1'b0;
        end
    end

    // mask class, written as XORs of neighbouring mask bits (no loop over beats)
    wire m_any   = (m_mask != 32'd0);
    wire m_pairs = (((m_mask ^ (m_mask >> 1)) & 32'h11111111) == 32'd0) &&
                   ((((m_mask >> 2) ^ (m_mask >> 3)) & 32'h11111111) == 32'd0);
    wire m_wdm   = m_wr && m_any && m_pairs && (MASK_FORCE_WSM == 0);
    wire m_wsm   = m_wr && m_any && !m_wdm;

    reg [4:0]  e_cmd;
    reg [13:0] e_addr;
    always @(*) begin
        e_cmd = `GDDR5_CMD_NOP; e_addr = 14'd0;
        if (e_act)      begin e_cmd = `GDDR5_CMD_ACT; e_addr = m_row; end
        else if (e_pre) begin e_cmd = `GDDR5_CMD_PRE; end
        else if (e_col) begin
            e_addr = {7'd0, m_col};
            if (m_wdm)      e_cmd = (AUTO_PRECHARGE != 0) ? `GDDR5_CMD_WDMA : `GDDR5_CMD_WDM;
            else if (m_wsm) e_cmd = (AUTO_PRECHARGE != 0) ? `GDDR5_CMD_WSMA : `GDDR5_CMD_WSM;
            else if (m_wr)  e_cmd = (AUTO_PRECHARGE != 0) ? `GDDR5_CMD_WOMA : `GDDR5_CMD_WOM;
            else      e_cmd = (AUTO_PRECHARGE != 0) ? `GDDR5_CMD_RDA  : `GDDR5_CMD_RD;
        end
    end

    wire [15:0] e_sel = 16'd0 | (16'd1 << m_bank);

    always @(posedge clk) if (f_valid) begin
        assert (req_ready == e_ready);
        assert (busy      == m_have);
        assert (done      == e_col);
        assert (cmd_valid == (e_col || e_pre || e_act));
        assert (cmd_bank  == m_bank);
        assert (cmd       == e_cmd);
        assert (cmd_addr  == e_addr);
        assert (cmd_wmask == m_mask);
        assert (bank_act  == (e_act ? e_sel : 16'd0));
        assert (bank_pre  == (e_pre ? e_sel : 16'd0));
        assert (bank_rd   == ((e_col && !m_wr) ? e_sel : 16'd0));
        assert (bank_wr   == ((e_col &&  m_wr) ? e_sel : 16'd0));
        assert (bank_ap   == (AUTO_PRECHARGE != 0));
        assert (t_issue_act == e_act);
        assert (t_issue_pre == e_pre);
        assert (t_issue_rd  == (e_col && !m_wr));
        assert (t_issue_wr  == (e_col &&  m_wr));

        // rules without the model
        assert ((bank_act != 0) + (bank_pre != 0) + (bank_rd != 0) + (bank_wr != 0) <= 1);
        assert (!hold || !cmd_valid);
        assert (cmd_valid == ((bank_act | bank_pre | bank_rd | bank_wr) != 0));
        if (bank_act != 0) assert (bank_can_act[cmd_bank] && t_act_ok[cmd_bank] && !bank_row_valid[cmd_bank]);
        if (bank_pre != 0) assert (bank_can_pre[cmd_bank] && t_pre_ok && bank_row_valid[cmd_bank]);
        if (bank_rd  != 0) assert (bank_can_rd[cmd_bank] && t_rd_ok[cmd_bank] && bank_row_valid[cmd_bank]);
        if (bank_wr  != 0) assert (bank_can_wr[cmd_bank] && t_wr_ok[cmd_bank] && bank_row_valid[cmd_bank]);
        if (bank_pre != 0) assert (bank_open_row[14*cmd_bank +: 14] != m_row);
        if (bank_rd != 0 || bank_wr != 0) assert (bank_open_row[14*cmd_bank +: 14] == m_row);
    end

    // ---- reachability --------------------------------------------------------------------
    // REACH = K asserts that condition K never happens; the task is expected to FAIL,
    // and the failure shows the condition can be reached (see sched.sby).
    //   1: ACTIVE   2: PRECHARGE   3: READ   4: WRITE
    //   5: a request accepted in the cycle the held one finishes (no lost cycle)
    //   6: `hold` stops a command that would otherwise issue
//   7: WDM or WDMA   8: WSM or WSMA   (with WMASK_EN)
    wire [8:0] reach_cond;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = e_act;
    assign reach_cond[2] = e_pre;
    assign reach_cond[3] = e_col && !m_wr;
    assign reach_cond[4] = e_col && m_wr;
    assign reach_cond[5] = req_valid && e_col && req_ready;
    assign reach_cond[6] = hold && m_have && (m_col_c || m_pre_c || m_act_c);
    assign reach_cond[7] = e_col && m_wdm;
    assign reach_cond[8] = e_col && m_wsm;
    always @(posedge clk) if (f_valid && REACH != 0 && REACH < 9) assert (!reach_cond[REACH]);
endmodule
