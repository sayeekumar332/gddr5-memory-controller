`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_refresh_ab - all-bank REFRESH scheduler
//
// For devices that have only the all-bank REFRESH command (for example the
// SK hynix H5GQ2H24AFR, which has no REFPB). It decides WHEN a REFRESH is
// due and tells the parent when to close the banks first. It does not issue
// commands itself: the parent issues PRECHARGE ALL and REFRESH and answers
// with pre_ack and ref_ack.
//
// Rules, from the SK hynix H5GQ2H24AFR datasheet (Rev 1.2, section 5.15) and
// the equivalent JESD212C.01 text:
//   - all banks must be precharged before REFRESH;
//   - tRFC separates two REFRESH commands, and a REFRESH from any access
//     command that follows it;
//   - refreshes are required at an average interval of tREFI; up to eight may
//     be posted, so the gap between two REFRESH commands is at most 9 * tREFI.
//
// Mechanism: an interval timer adds one unit of debt every TREFI cycles; each
// acknowledged REFRESH pays one unit back. A REFRESH is offered whenever debt
// is above zero, every bank is idle, and both the tRP gate (after PRECHARGE
// ALL) and the tRFC gate (after REFRESH) are open. When debt reaches
// URGENT_DEBT the module asks the parent to stop issuing new row commands
// (ref_urgent) and to close the banks (ref_need_pre). If the interval timer
// fires while debt is already MAX_DEBT, a deadline was missed and err_overdue
// latches.
//
// ref_busy is high while the tRFC gate is closed: the parent must not issue
// ACTIVE or any other access command to the device in that time.
//
// Spacing convention: a spacing of N cycles loads N-1, so the gate opens in
// cycle t+N after a command in cycle t (0 and 1 both mean "next cycle").
// Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_refresh_ab #(
    parameter TREFI        = 2848,  // cycles between refresh obligations
    parameter MAX_DEBT     = 8,     // posting limit (datasheet: eight)
    parameter URGENT_DEBT  = 6,
    parameter TRFC         = 98,    // REFRESH to the next REFRESH or access command
    parameter TRP          = 18     // PRECHARGE ALL to REFRESH
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        all_idle,      // every bank precharged, no burst in progress
    input  wire        ref_ack,       // the parent issued REFRESH this cycle
    input  wire        pre_ack,       // the parent issued PRECHARGE ALL this cycle
    input  wire        ref_sync,      // self-refresh exit: the device refreshed itself

    output wire        ref_valid,     // REFRESH may be issued now
    output wire        ref_urgent,    // debt has reached URGENT_DEBT
    output wire        ref_need_pre,  // urgent and banks open: issue PRECHARGE ALL when legal
    output wire        ref_busy,      // tRFC gate closed: no access command now
    output wire [4:0]  debt,
    output reg         err_overdue,   // sticky: a refresh deadline was missed
    output reg         err_ack        // sticky: ref_ack without ref_valid
);

    reg [4:0]  r_debt;
    reg [15:0] c_timer;               // cycles until the next debt unit
    reg [15:0] c_rfc;                 // tRFC gate
    reg [15:0] c_rp;                  // tRP gate after PRECHARGE ALL

    assign debt = r_debt;

    wire gates_open = (c_rfc == 16'd0) && (c_rp == 16'd0);

    assign ref_valid    = (r_debt != 5'd0) && all_idle && gates_open;
    assign ref_urgent   = (r_debt >= URGENT_DEBT);
    assign ref_need_pre = ref_urgent && !all_idle;
    assign ref_busy     = (c_rfc != 16'd0);

    wire take = ref_ack && ref_valid;
    wire tick = (c_timer == 16'd0);

    wire [15:0] ld_rfc = (TRFC > 1) ? (TRFC - 1) : 16'd0;
    wire [15:0] ld_rp  = (TRP  > 1) ? (TRP  - 1) : 16'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            r_debt      <= 5'd0;
            c_timer     <= TREFI - 1;
            c_rfc       <= 16'd0;
            c_rp        <= 16'd0;
            err_overdue <= 1'b0;
            err_ack     <= 1'b0;
        end else begin
            // interval timer
            c_timer <= (tick || ref_sync) ? (TREFI - 1) : (c_timer - 16'd1);

            // gates
            if (ref_ack)                    c_rfc <= ld_rfc;
            else if (c_rfc != 16'd0)        c_rfc <= c_rfc - 16'd1;
            if (pre_ack)                    c_rp <= ld_rp;
            else if (c_rp != 16'd0)         c_rp <= c_rp - 16'd1;

            // debt
            if (ref_sync) begin
                r_debt <= 5'd0;
            end else if (tick && !take) begin
                if (r_debt >= MAX_DEBT) err_overdue <= 1'b1;
                else                    r_debt <= r_debt + 5'd1;
            end else if (!tick && take) begin
                r_debt <= r_debt - 5'd1;
            end

            if (ref_ack && !ref_valid) err_ack <= 1'b1;
        end
    end

endmodule
