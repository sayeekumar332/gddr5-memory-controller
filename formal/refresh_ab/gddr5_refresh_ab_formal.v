`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_refresh_ab_formal - formal wrapper for the all-bank refresh scheduler
//
// Instantiates gddr5_refresh_ab with free inputs and checks it against a small
// specification model that is written separately from the RTL: an up-counter
// for the refresh interval and two "cycles since" counters for the tRFC and tRP
// gates. Only the module's ports are used, so the RTL is not touched.
//
// Verilog-2005. Run with SymbiYosys (formal/refresh_ab/refresh_ab.sby).
//
//   default build : no assumption on the parent except that the first cycle is
//                   a reset; the parent may issue any ack at any time, so the
//                   illegal-ack path is covered too.
//   -DCOOP        : adds a cooperative parent (banks always idle, no PRECHARGE
//                   ALL, REFRESH acknowledged as soon as it is offered) and
//                   proves that no deadline is missed and debt stays at 0 or 1.
//   -DCOVER_ALL   : reachability covers, so the proofs are not vacuous.
//
// Shadow counters are 8 bits and saturate at 255, so keep TRFC and TRP below
// 255 in this wrapper; TREFI may be up to 65535.
// -----------------------------------------------------------------------------
module gddr5_refresh_ab_formal #(
    parameter TREFI        = 7,
    parameter MAX_DEBT     = 3,
    parameter URGENT_DEBT  = 2,
    parameter TRFC         = 3,
    parameter TRP          = 2
) (
    input wire clk,
    input wire rst_n,
    input wire all_idle,
    input wire ref_ack,
    input wire pre_ack,
    input wire ref_sync
);

    wire        ref_valid, ref_urgent, ref_need_pre, ref_busy;
    wire [4:0]  debt;
    wire        err_overdue, err_ack;

    gddr5_refresh_ab #(
        .TREFI(TREFI), .MAX_DEBT(MAX_DEBT), .URGENT_DEBT(URGENT_DEBT),
        .TRFC(TRFC), .TRP(TRP)
    ) dut (
        .clk(clk), .rst_n(rst_n), .all_idle(all_idle),
        .ref_ack(ref_ack), .pre_ack(pre_ack), .ref_sync(ref_sync),
        .ref_valid(ref_valid), .ref_urgent(ref_urgent),
        .ref_need_pre(ref_need_pre), .ref_busy(ref_busy),
        .debt(debt), .err_overdue(err_overdue), .err_ack(err_ack)
    );

    // ---- specification model ------------------------------------------------
    // n counts cycles of the refresh interval; s_ref and s_pre count the cycles
    // since the last REFRESH and the last PRECHARGE ALL (255 = long ago).
    reg [15:0] n     = 16'd0;
    reg [7:0]  s_ref = 8'd255;
    reg [7:0]  s_pre = 8'd255;

    wire tick_m = (n == TREFI - 1);
    wire take_m = ref_ack && ref_valid;

    wire [7:0] trfc_m = (TRFC > 1) ? TRFC : 8'd1;
    wire [7:0] trp_m  = (TRP  > 1) ? TRP  : 8'd1;

    always @(posedge clk) begin
        if (!rst_n) begin
            n     <= 16'd0;
            s_ref <= 8'd255;
            s_pre <= 8'd255;
        end else begin
            n <= (ref_sync || tick_m) ? 16'd0 : n + 16'd1;
            if (ref_ack)            s_ref <= 8'd1;
            else if (s_ref != 8'd255) s_ref <= s_ref + 8'd1;
            if (pre_ack)            s_pre <= 8'd1;
            else if (s_pre != 8'd255) s_pre <= s_pre + 8'd1;
        end
    end

    // ---- previous-cycle samples ---------------------------------------------
    reg        f_valid = 1'b0;      // at least one clock edge has happened
    reg        p_rst_n, p_ack, p_valid, p_sync, p_tick, p_take;
    reg        p_err_overdue, p_err_ack;
    reg [4:0]  p_debt;

    always @(posedge clk) begin
        f_valid       <= 1'b1;
        p_rst_n       <= rst_n;
        p_ack         <= ref_ack;
        p_valid       <= ref_valid;
        p_sync        <= ref_sync;
        p_tick        <= tick_m;
        p_take        <= take_m;
        p_err_overdue <= err_overdue;
        p_err_ack     <= err_ack;
        p_debt        <= debt;
    end

    wire ok = f_valid && p_rst_n;   // the previous cycle was not a reset cycle

    // The first cycle is a reset, so the design starts in a defined state.
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- state and output properties ---------------------------------------
    always @(posedge clk) if (f_valid) begin
        // debt never exceeds the posting limit
        assert (debt <= MAX_DEBT);

        // REFRESH is offered exactly when debt is owed, every bank is idle and
        // both spacing gates are open
        assert (ref_valid == ((debt != 5'd0) && all_idle &&
                              (s_ref >= trfc_m) && (s_pre >= trp_m)));

        // ref_busy is high while the tRFC gate is closed
        assert (ref_busy == (s_ref < TRFC));

        // urgency flags
        assert (ref_urgent   == (debt >= URGENT_DEBT));
        assert (ref_need_pre == ((debt >= URGENT_DEBT) && !all_idle));
    end

    // the cycle after a reset cycle shows the reset values
    always @(posedge clk) if (f_valid && !p_rst_n) begin
        assert (debt == 5'd0);
        assert (!err_overdue);
        assert (!err_ack);
        assert (!ref_valid);
        assert (!ref_busy);
    end

    // ---- debt counter against the model ------------------------------------
    always @(posedge clk) if (ok) begin
        if (p_sync) begin
            assert (debt == 5'd0);                       // self-refresh exit
        end else if (p_tick && !p_take) begin
            if (p_debt >= MAX_DEBT) assert (debt == p_debt);   // deadline missed
            else                    assert (debt == p_debt + 5'd1);
        end else if (!p_tick && p_take) begin
            assert (debt == p_debt - 5'd1);
        end else begin
            assert (debt == p_debt);
        end
    end

    // ---- sticky error flags ---------------------------------------------------
    always @(posedge clk) if (ok) begin
        if (p_err_overdue) assert (err_overdue);
        if (err_overdue && !p_err_overdue)
            assert (!p_sync && p_tick && !p_take && p_debt >= MAX_DEBT);
        if (!p_sync && p_tick && !p_take && p_debt >= MAX_DEBT)
            assert (err_overdue);

        if (p_err_ack) assert (err_ack);
        if (err_ack && !p_err_ack) assert (p_ack && !p_valid);
        if (p_ack && !p_valid)     assert (err_ack);
    end

`ifdef COOP
    // ---- cooperative parent: no deadline is ever missed --------------------
    // TRFC must fit inside TREFI for this to hold; the default parameters do.
    always @(*) begin
        assume (all_idle);
        assume (!pre_ack);
        assume (!ref_sync);
        assume (ref_ack == ref_valid);
    end
    always @(posedge clk) if (f_valid) begin
        assert (!err_overdue);
        assert (!err_ack);
        assert (debt <= 5'd1);
    end
`endif

`ifdef COVER_ALL
    // ---- reachability: the properties above are not vacuous ----------------
    always @(posedge clk) if (f_valid) begin
        cover (ref_valid);
        cover (take_m);
        cover (ref_busy);
        cover (ref_urgent);
        cover (ref_need_pre);
        cover (debt == MAX_DEBT);
        cover (err_overdue);
        cover (err_ack);
        cover (ok && p_sync && p_debt != 5'd0);
    end
`endif

endmodule
