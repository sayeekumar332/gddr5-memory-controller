`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_refresh_formal - formal wrapper for the per-bank (REFPB) refresh scheduler
//
// Drives gddr5_refresh with free bank_can_refpb (16 bits), cmd_ok, ref_ack,
// ref_sync and, after the first cycle, rst_n. A ref_ack with no valid request is
// offered (err_ack must catch it). Assumptions:
//   - a reset in the first cycle;
//   - ref_ack and ref_sync are not high in the same cycle (they are different
//     commands, and the DUT contract is one command strobe per cycle).
//
// The specification model follows the rules in the module header and counts
// differently from the RTL:
//   - the interval is an up counter from reset, not a down counter;
//   - the bank set is kept as the banks already refreshed (done), not as the banks
//     still pending;
//   - the two spacing gates are "cycles since" counters compared with the limit,
//     not down counters;
//   - the bank is chosen by isolating the lowest set bit, not by a scan.
// Every output is compared every cycle.
//
// Rules checked from the header: a REFPB is offered only for a bank that is both
// in the set still to do and precharged; a bank is not refreshed twice in one set;
// the next set starts no sooner than TRFCPB cycles after the last REFPB of a set;
// any two REFPB are at least TRREFD cycles apart; debt rises by one per interval and
// falls by one per REFPB; err_overdue is raised when an interval ends with the
// debt already at MAX_DEBT.
// Verilog-2005.   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_refresh_formal #(
    parameter TREFIPB     = 5,
    parameter MAX_DEBT    = 3,
    parameter URGENT_DEBT = 2,
    parameter TRFCPB      = 3,
    parameter TRREFD      = 2,
    parameter REACH       = 0     // see the reachability block below
) (
    input wire        clk,
    input wire        rst_n,
    input wire [15:0] bank_can_refpb,
    input wire        cmd_ok,
    input wire        ref_ack,
    input wire        ref_sync
);
    wire        ref_valid, ref_urgent, ref_need_pre, err_overdue, err_ack;
    wire [3:0]  ref_bank;
    wire [4:0]  debt;
    wire [15:0] pending;

    gddr5_refresh #(.TREFIPB(TREFIPB), .MAX_DEBT(MAX_DEBT), .URGENT_DEBT(URGENT_DEBT),
                    .TRFCPB(TRFCPB), .TRREFD(TRREFD)) dut (
        .clk(clk), .rst_n(rst_n), .bank_can_refpb(bank_can_refpb), .cmd_ok(cmd_ok),
        .ref_ack(ref_ack), .ref_sync(ref_sync),
        .ref_valid(ref_valid), .ref_bank(ref_bank), .ref_urgent(ref_urgent),
        .ref_need_pre(ref_need_pre), .debt(debt), .pending(pending),
        .err_overdue(err_overdue), .err_ack(err_ack));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);
    always @(*) assume (!(ref_ack && ref_sync));

    // ---- helpers ---------------------------------------------------------------
    function [3:0] enc;           // index of the single set bit (0 when none)
        input [15:0] oh;
        begin
            enc[0] = oh[1]|oh[3]|oh[5]|oh[7]|oh[9]|oh[11]|oh[13]|oh[15];
            enc[1] = oh[2]|oh[3]|oh[6]|oh[7]|oh[10]|oh[11]|oh[14]|oh[15];
            enc[2] = oh[4]|oh[5]|oh[6]|oh[7]|oh[12]|oh[13]|oh[14]|oh[15];
            enc[3] = oh[8]|oh[9]|oh[10]|oh[11]|oh[12]|oh[13]|oh[14]|oh[15];
        end
    endfunction
    function [15:0] lowbit;
        input [15:0] v;
        begin lowbit = v & (~v + 16'd1); end
    endfunction

    // ---- model state -------------------------------------------------------------
    reg [15:0] m_t;       // cycles since the last interval tick (or reset)
    reg [15:0] m_done;    // banks refreshed in the current set
    reg [5:0]  m_debt;
    reg        m_over, m_nack;
    reg [7:0]  m_sr;      // cycles since the last REFPB, saturating
    reg [7:0]  m_ss;      // cycles since the last set was completed, saturating

    wire [15:0] m_pend  = ~m_done;
    wire [15:0] m_ready = m_pend & bank_can_refpb;
    wire        m_anyr  = (m_ready != 16'd0);
    wire        m_anyp  = (m_pend  != 16'd0);
    wire [3:0]  m_bank  = m_anyr ? enc(lowbit(m_ready)) : enc(lowbit(m_pend));
    wire        m_gate  = (m_sr >= TRREFD) && (m_ss >= TRFCPB);
    wire        m_valid = (m_debt != 6'd0) && m_anyr && cmd_ok && m_gate;
    wire        m_urg   = (m_debt >= URGENT_DEBT);
    wire        m_needp = m_urg && !m_anyr && m_anyp;
    wire        m_take  = ref_ack && m_valid;
    wire        m_tick  = (m_t == TREFIPB - 1);
    wire [15:0] m_bit   = 16'd1 << m_bank;
    wire        m_last  = m_take && ((m_pend & ~m_bit) == 16'd0);

    always @(posedge clk) begin
        if (!rst_n) begin
            m_t <= 16'd0; m_done <= 16'd0; m_debt <= 6'd0; m_over <= 1'b0; m_nack <= 1'b0;
            m_sr <= 8'hFF; m_ss <= 8'hFF;
        end else begin
            m_t <= m_tick ? 16'd0 : m_t + 16'd1;
            m_sr <= m_take ? 8'd1 : ((m_sr == 8'hFF) ? 8'hFF : m_sr + 8'd1);
            m_ss <= m_last ? 8'd1 : ((m_ss == 8'hFF) ? 8'hFF : m_ss + 8'd1);
            if (ref_sync || m_last) m_done <= 16'd0;
            else if (m_take)        m_done <= m_done | m_bit;
            if (m_tick && !m_take) begin
                if (m_debt >= MAX_DEBT) m_over <= 1'b1;
                else                    m_debt <= m_debt + 6'd1;
            end else if (m_take && !m_tick) begin
                m_debt <= m_debt - 6'd1;
            end
            if (ref_ack && !m_valid) m_nack <= 1'b1;
        end
    end

    // ---- checks ------------------------------------------------------------------
    always @(posedge clk) if (f_valid) begin
        assert (ref_valid    == m_valid);
        assert (ref_bank     == m_bank);
        assert (ref_urgent   == m_urg);
        assert (ref_need_pre == m_needp);
        assert (debt         == m_debt[4:0]);
        assert (pending      == m_pend);
        assert (err_overdue  == m_over);
        assert (err_ack      == m_nack);

        // rules that do not use the model's bookkeeping
        if (ref_valid) begin
            assert (pending[ref_bank]);             // not refreshed yet in this set
            assert (bank_can_refpb[ref_bank]);      // precharged and idle
            assert (debt != 5'd0);
        end
        assert (debt <= MAX_DEBT);
    end

`ifdef COVER_ALL
    always @(posedge clk) if (f_valid) begin
        cover (ref_valid && ref_ack);
        cover (ref_urgent);
        cover (ref_need_pre);
        cover (err_overdue);
        cover (err_ack);
        cover (m_tick && m_take);
        cover (ref_sync && pending != 16'hFFFF);
    end
`endif

    // Reachability of the deep cases. REACH = K asserts that condition K never
    // happens; the task is expected to FAIL, and that failure shows the condition
    // can be reached (see refresh_pb.sby). REACH = 0 disables all of them.
    //   1: a whole set of 16 banks has been refreshed
    //   2: the first REFPB of the next set, in the cycle the tRFCPB gate opens
    //   3: a REFPB taken while the interval ends in the same cycle
    wire [3:0] reach_cond;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = m_last;
    assign reach_cond[2] = ref_valid && (pending == 16'hFFFF) && (m_ss == TRFCPB);
    assign reach_cond[3] = m_tick && m_take;
    always @(posedge clk) if (f_valid && REACH != 0) assert (!reach_cond[REACH]);
endmodule
