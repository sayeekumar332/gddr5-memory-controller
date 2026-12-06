`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_bank_fsm_formal - formal wrapper for the per-bank state machine
//
// Drives gddr5_bank_fsm with free inputs and checks every output, every cycle,
// against a specification model written separately from the RTL. The model keeps
// one "cycles since" counter per command (ACT, READ, WRITE, PRECHARGE, REFPB)
// and one open/closed flag. It decides which commands are legal and which are
// accepted, and the RTL's outputs must agree with it.
//
// Assumptions about the environment (the RTL's own contract):
//   - the first cycle is a reset;
//   - at most one command strobe (act, rd, wr, pre, refpb) per cycle, as on a
//     single command bus. Strobes may be illegal; the RTL must ignore them and
//     flag cmd_err.
//
// Shadow counters are 8 bits and saturate at 255, so every timing parameter must
// stay below 255. Verilog-2005. Run with formal/bank_fsm/bank_fsm.sby.
//   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_bank_fsm_formal #(
    parameter ROW_W   = 3,
    parameter TRCDRD  = 3,
    parameter TRCDWR  = 2,
    parameter TRAS    = 5,
    parameter TRC     = 8,
    parameter TRP     = 3,
    parameter TRTP    = 2,
    parameter TW2PRE  = 4,
    parameter TRFCPB  = 4
) (
    input wire             clk,
    input wire             rst_n,
    input wire             act,
    input wire             rd,
    input wire             wr,
    input wire             ap,
    input wire             pre,
    input wire             refpb,
    input wire [ROW_W-1:0] row
);

    wire [2:0]       state;
    wire [ROW_W-1:0] open_row;
    wire             row_valid, row_hit;
    wire             can_act, can_rd, can_wr, can_pre, can_refpb, idle, cmd_err;

    gddr5_bank_fsm #(
        .ROW_W(ROW_W), .TRCDRD(TRCDRD), .TRCDWR(TRCDWR), .TRAS(TRAS),
        .TRC(TRC), .TRP(TRP), .TRTP(TRTP), .TW2PRE(TW2PRE), .TRFCPB(TRFCPB)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .act(act), .rd(rd), .wr(wr), .ap(ap), .pre(pre), .refpb(refpb),
        .row(row),
        .state(state), .open_row(open_row), .row_valid(row_valid),
        .row_hit(row_hit), .can_act(can_act), .can_rd(can_rd),
        .can_wr(can_wr), .can_pre(can_pre), .can_refpb(can_refpb),
        .idle(idle), .cmd_err(cmd_err)
    );

    // state encoding (JESD212C.01 Table 33 order used by the RTL)
    localparam [2:0] S_IDLE = 3'd0, S_ACTIVATING = 3'd1, S_ACTIVE = 3'd2,
                     S_PRECHARGE = 3'd3, S_REFRESH = 3'd4;

    // A spacing of N cycles (N of 0 counts as 1) opens the gate in cycle t+N.
    localparam [7:0] M_RCDRD = (TRCDRD > 1) ? TRCDRD : 1;
    localparam [7:0] M_RCDWR = (TRCDWR > 1) ? TRCDWR : 1;
    localparam [7:0] M_RAS   = (TRAS   > 1) ? TRAS   : 1;
    localparam [7:0] M_RC    = (TRC    > 1) ? TRC    : 1;
    localparam [7:0] M_RP    = (TRP    > 1) ? TRP    : 1;
    localparam [7:0] M_RTP   = (TRTP   > 1) ? TRTP   : 1;
    localparam [7:0] M_W2P   = (TW2PRE > 1) ? TW2PRE : 1;
    localparam [7:0] M_RFC   = (TRFCPB > 1) ? TRFCPB : 1;
    localparam [7:0] M_COL   = (M_RCDRD > M_RCDWR) ? M_RCDRD : M_RCDWR;

    // ---- specification model -------------------------------------------------
    reg              m_open = 1'b0;     // a row is open (ACT accepted, not yet precharged)
    reg              m_ap   = 1'b0;     // auto-precharge pending
    reg [ROW_W-1:0]  m_row  = {ROW_W{1'b0}};
    reg [7:0] s_act = 8'd255, s_rd = 8'd255, s_wr = 8'd255;
    reg [7:0] s_pre = 8'd255, s_ref = 8'd255;

    wire m_idle      = !m_open && (s_pre >= M_RP) && (s_ref >= M_RFC);
    wire m_can_act   = m_idle && (s_act >= M_RC);
    wire m_can_ref   = m_can_act;
    wire m_can_rd    = m_open && (s_act >= M_RCDRD) && !m_ap;
    wire m_can_wr    = m_open && (s_act >= M_RCDWR) && !m_ap;
    wire m_pre_ready = m_open && (s_act >= M_RAS) && (s_rd >= M_RTP) && (s_wr >= M_W2P);
    wire m_can_pre   = m_pre_ready && !m_ap;
    wire m_ap_fire   = m_ap && m_pre_ready;

    wire [2:0] m_state = m_open ? ((s_act >= M_COL) ? S_ACTIVE : S_ACTIVATING)
                                : ((s_pre < M_RP) ? S_PRECHARGE
                                   : ((s_ref < M_RFC) ? S_REFRESH : S_IDLE));

    wire acc_act = act   && m_can_act;
    wire acc_rd  = rd    && m_can_rd;
    wire acc_wr  = wr    && m_can_wr;
    wire acc_pre = pre   && m_can_pre;
    wire acc_ref = refpb && m_can_ref;

    wire m_bad = (act && !m_can_act) || (rd && !m_can_rd) || (wr && !m_can_wr)
              || (pre && !m_can_pre) || (refpb && !m_can_ref);

    always @(posedge clk) begin
        if (!rst_n) begin
            m_open <= 1'b0; m_ap <= 1'b0; m_row <= {ROW_W{1'b0}};
            s_act <= 8'd255; s_rd <= 8'd255; s_wr <= 8'd255;
            s_pre <= 8'd255; s_ref <= 8'd255;
        end else begin
            if (s_act != 8'd255) s_act <= s_act + 8'd1;
            if (s_rd  != 8'd255) s_rd  <= s_rd  + 8'd1;
            if (s_wr  != 8'd255) s_wr  <= s_wr  + 8'd1;
            if (s_pre != 8'd255) s_pre <= s_pre + 8'd1;
            if (s_ref != 8'd255) s_ref <= s_ref + 8'd1;

            if (m_ap_fire) begin m_open <= 1'b0; m_ap <= 1'b0; s_pre <= 8'd1; end
            if (acc_act) begin
                m_open <= 1'b1; m_ap <= 1'b0; m_row <= row;
                s_act <= 8'd1; s_rd <= 8'd255; s_wr <= 8'd255;
            end
            if (acc_rd) begin if (ap) m_ap <= 1'b1; s_rd <= 8'd1; end
            if (acc_wr) begin if (ap) m_ap <= 1'b1; s_wr <= 8'd1; end
            if (acc_pre) begin m_open <= 1'b0; m_ap <= 1'b0; s_pre <= 8'd1; end
            if (acc_ref) s_ref <= 8'd1;
        end
    end

    // ---- previous-cycle samples ---------------------------------------------
    reg f_valid = 1'b0;
    reg p_rst_n, p_bad;
    always @(posedge clk) begin
        f_valid <= 1'b1;
        p_rst_n <= rst_n;
        p_bad   <= m_bad;
    end

    always @(*) if (!f_valid) assume (!rst_n);
    // one command strobe per cycle at most
    always @(*) assume (({2'b00, act} + {2'b00, rd} + {2'b00, wr} +
                         {2'b00, pre} + {2'b00, refpb}) <= 4'd1);

    // ---- the outputs agree with the model, every cycle ----------------------
    always @(posedge clk) if (f_valid) begin
        assert (can_act   == m_can_act);
        assert (can_refpb == m_can_ref);
        assert (can_rd    == m_can_rd);
        assert (can_wr    == m_can_wr);
        assert (can_pre   == m_can_pre);
        assert (idle      == m_idle);
        assert (state     == m_state);
        assert (row_valid == m_open);
        assert (row_hit   == (m_open && (row == m_row)));
        if (row_valid) assert (open_row == m_row);

        // direct restatements of the datasheet rules, independent of the model
        if (can_pre) assert (row_valid);
        if (can_rd || can_wr) assert (row_valid && state == S_ACTIVE ||
                                      row_valid && state == S_ACTIVATING);
        if (can_act) assert (!row_valid && idle);
    end

    // cmd_err flags exactly the illegal strobes of the previous cycle
    always @(posedge clk) if (f_valid) begin
        if (p_rst_n) assert (cmd_err == p_bad);
        else         assert (!cmd_err);
    end

`ifdef COVER_ALL
    always @(posedge clk) if (f_valid) begin
        cover (acc_act);
        cover (acc_rd);
        cover (acc_wr);
        cover (acc_rd && ap);
        cover (acc_wr && ap);
        cover (m_ap_fire);
        cover (acc_pre);
        cover (acc_ref);
        cover (cmd_err);
        cover (state == S_ACTIVATING);
        cover (state == S_ACTIVE);
        cover (state == S_PRECHARGE);
        cover (state == S_REFRESH);
        cover (row_hit);
        cover (can_pre);
    end
`endif

endmodule
