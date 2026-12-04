`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_refresh - per-bank refresh (REFPB) scheduler
//
// Decides WHEN a REFPB is due and for WHICH bank. It does not issue the command
// itself: the parent issues it and answers with ref_ack.
//
// Rules from JESD212C.01, section 7.15 (paraphrased):
//   - a REFPB targets one bank, which must be precharged;
//   - the 16 banks are refreshed in sets, in any order, each bank once per set;
//     a bank may not be refreshed again before the set is complete;
//   - the next set may start only after tRFCPB since the last REFPB of a set;
//   - tRREFD separates any two REFPB commands;
//   - the average REFPB interval is tREFI / 16, and refreshes may be postponed
//     a limited number of times;
//   - a REF command or self-refresh entry resets the device's bank count
//     (ref_sync here).
// ACTIVE-to-REFPB and REFPB-to-ACTIVE spacing to other banks is a cross-bank
// matter for gddr5_timing; the parent passes it in as cmd_ok.
//
// Mechanism: a free-running interval timer adds one unit of "debt" every
// TREFIPB cycles. Each acknowledged REFPB pays one unit back. The module
// asks for a refresh whenever debt is above zero and some pending bank can be
// refreshed now; it raises ref_urgent when the debt reaches URGENT_DEBT, and
// err_overdue (sticky) if the interval timer fires while the debt is already
// MAX_DEBT, which means a refresh deadline was missed.
//
// MAX_DEBT counts REFPB units. The standard states the limit of eight posted
// refreshes for the all-bank REF command; applying the same number to REFPB is
// an assumption, so it is a parameter. Timing values are placeholders
// (vendor-defined). Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_refresh #(
    parameter TREFIPB   = 244,   // cycles between refresh obligations
    parameter MAX_DEBT  = 8,
    parameter URGENT_DEBT = 6,
    parameter TRFCPB    = 60,    // last REFPB of a set to the first of the next
    parameter TRREFD    = 6      // any REFPB to the next REFPB
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [15:0] bank_can_refpb,  // bank is precharged and idle (gddr5_bank_fsm.can_refpb)
    input  wire        cmd_ok,          // cross-bank spacing allows a REFPB now
    input  wire        ref_ack,         // the parent issued the REFPB for ref_bank this cycle
    input  wire        ref_sync,        // REF or self-refresh entry issued: restart the set

    output wire        ref_valid,       // a REFPB for ref_bank may be issued now
    output wire [3:0]  ref_bank,        // chosen bank (see below when ref_valid is low)
    output wire        ref_urgent,      // debt has reached URGENT_DEBT
    output wire        ref_need_pre,    // urgent, and no pending bank is ready: close ref_bank
    output wire [4:0]  debt,
    output wire [15:0] pending,         // banks still to refresh in this set
    output reg         err_overdue,     // sticky: a refresh deadline was missed
    output reg         err_ack          // sticky: ref_ack without ref_valid
);

    reg [15:0] r_pending;
    reg [4:0]  r_debt;
    reg [15:0] c_timer;                 // cycles until the next debt unit
    reg [15:0] c_set;                   // tRFCPB gate after a completed set
    reg [15:0] c_rrefd;                 // tRREFD gate after any REFPB

    assign pending = r_pending;
    assign debt    = r_debt;

    // ---- bank choice ------------------------------------------------------------
    wire [15:0] ready_mask = r_pending & bank_can_refpb;
    wire        any_ready  = (ready_mask != 16'd0);
    wire        any_pend   = (r_pending != 16'd0);

    reg [3:0] first_ready;
    reg [3:0] first_pend;
    integer   i;
    always @* begin
        first_ready = 4'd0;
        first_pend  = 4'd0;
        for (i = 15; i >= 0; i = i - 1) begin
            if (ready_mask[i]) first_ready = i[3:0];
            if (r_pending[i])  first_pend  = i[3:0];
        end
    end

    assign ref_bank = any_ready ? first_ready : first_pend;

    wire gates_open = (c_set == 16'd0) && (c_rrefd == 16'd0);
    assign ref_valid    = (r_debt != 5'd0) && any_ready && cmd_ok && gates_open;
    assign ref_urgent   = (r_debt >= URGENT_DEBT);
    assign ref_need_pre = ref_urgent && !any_ready && any_pend;

    // ---- state ------------------------------------------------------------------
    wire take  = ref_ack && ref_valid;
    wire tick  = (c_timer == 16'd0);
    wire [15:0] bank_bit = 16'd1 << ref_bank;
    wire [15:0] pend_after = r_pending & ~bank_bit;
    wire set_done = take && (pend_after == 16'd0);

    wire [15:0] ld_set   = (TRFCPB > 1) ? (TRFCPB - 1) : 16'd0;
    wire [15:0] ld_rrefd = (TRREFD > 1) ? (TRREFD - 1) : 16'd0;

    always @(posedge clk) begin
        if (!rst_n) begin
            r_pending   <= 16'hFFFF;
            r_debt      <= 5'd0;
            c_timer     <= TREFIPB - 1;
            c_set       <= 16'd0;
            c_rrefd     <= 16'd0;
            err_overdue <= 1'b0;
            err_ack     <= 1'b0;
        end else begin
            // interval timer
            c_timer <= tick ? (TREFIPB - 1) : (c_timer - 16'd1);

            // gates
            if (take)             c_rrefd <= ld_rrefd;
            else if (c_rrefd != 16'd0) c_rrefd <= c_rrefd - 16'd1;
            if (set_done)         c_set <= ld_set;
            else if (c_set != 16'd0)   c_set <= c_set - 16'd1;

            // bank set
            if (ref_sync || set_done) r_pending <= 16'hFFFF;
            else if (take)            r_pending <= pend_after;

            // debt
            if (tick && !take) begin
                if (r_debt >= MAX_DEBT) err_overdue <= 1'b1;
                else                    r_debt <= r_debt + 5'd1;
            end else if (!tick && take) begin
                r_debt <= r_debt - 5'd1;
            end

            if (ref_ack && !ref_valid) err_ack <= 1'b1;
        end
    end

endmodule
