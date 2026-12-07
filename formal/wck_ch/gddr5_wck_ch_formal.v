`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_wck_ch_formal - formal wrapper for one WCK2CK phase channel
//
// Drives gddr5_wck_ch with free go_chk, go_sweep, edc_early and, after the first
// cycle, rst_n. A go while a job runs, and both go inputs in the same cycle, are
// offered. The only assumption is a reset in the first cycle.
//
// The specification model follows the contract in the module header. It is a
// separate description of that contract, not a copy of the RTL:
//   - a wait is counted up by an age counter, not down;
//   - the sample budget, the run lengths still needed and the step budget are
//     counted down to zero, not up to a limit;
//   - a job is a trigger (go, or a step pulse), then SETTLE cycles of waiting,
//     then samples.
//
// Contract used (SETTLE below 2 gives one wait cycle):
//   Check job: after the wait, one sample per cycle. CONFIRM early samples in a
//     row give r_ok, CONFIRM late samples in a row give r_late, 4*CONFIRM samples
//     with neither end the job with both low. fin is high the cycle after the
//     last sample.
//   Sweep job: after the wait, a late sample counts towards CONFIRM and the next
//     sample follows at once; an early sample is followed by a step pulse with
//     inc high (unless MAX_STEPS steps were already taken, which ends the job
//     with r_ok low), then a new wait. CONFIRM late samples in a row end the
//     search; BACKOFF step pulses with inc low follow when BACKOFF is not zero.
//     r_ok is set on the cycle fin is high.
//   A go is taken only when idle or in the fin cycle; go_chk wins over go_sweep.
//   r_ok and r_late are cleared when a job starts and hold until the next job.
//
// Verilog-2005.   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_wck_ch_formal #(
    parameter SETTLE    = 4,
    parameter CONFIRM   = 3,
    parameter MAX_STEPS = 64,
    parameter BACKOFF   = 0
) (
    input wire clk,
    input wire rst_n,
    input wire go_chk,
    input wire go_sweep,
    input wire edc_early
);
    wire step, inc, fin, r_ok, r_late;

    gddr5_wck_ch #(.SETTLE(SETTLE), .CONFIRM(CONFIRM), .MAX_STEPS(MAX_STEPS),
                   .BACKOFF(BACKOFF)) dut (
        .clk(clk), .rst_n(rst_n), .go_chk(go_chk), .go_sweep(go_sweep),
        .edc_early(edc_early), .step(step), .inc(inc), .fin(fin),
        .r_ok(r_ok), .r_late(r_late));

    localparam W = (SETTLE > 1) ? SETTLE : 1;

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- specification model ---------------------------------------------------
    localparam [2:0] M_IDLE = 3'd0, M_WAITC = 3'd1, M_LOOKC = 3'd2, M_WAITS = 3'd3,
                     M_LOOKS = 3'd4, M_STEP = 3'd5, M_BACK = 3'd6, M_END = 3'd7;
    reg [2:0] m_ph;
    reg [8:0] m_age;      // cycles waited since the trigger
    reg [8:0] m_budget;   // check samples still allowed
    reg [8:0] m_er;       // early samples still needed in a row
    reg [8:0] m_lr;       // late samples still needed in a row
    reg [8:0] m_left;     // delay steps still allowed
    reg [8:0] m_back;     // backoff steps still to do
    reg       m_ok, m_late;

    wire m_free = (m_ph == M_IDLE) || (m_ph == M_END);

    always @(posedge clk) begin
        if (!rst_n) begin
            m_ph <= M_IDLE; m_age <= 9'd0; m_budget <= 9'd0; m_er <= 9'd0;
            m_lr <= 9'd0; m_left <= 9'd0; m_back <= 9'd0; m_ok <= 1'b0; m_late <= 1'b0;
        end else begin
            case (m_ph)
                M_IDLE, M_END: begin
                    m_ph <= M_IDLE;
                    if (go_chk) begin
                        m_ph <= M_WAITC; m_age <= 9'd1; m_budget <= 4 * CONFIRM;
                        m_er <= CONFIRM; m_lr <= CONFIRM; m_ok <= 1'b0; m_late <= 1'b0;
                    end else if (go_sweep) begin
                        m_ph <= M_WAITS; m_age <= 9'd1; m_lr <= CONFIRM;
                        m_left <= MAX_STEPS; m_back <= BACKOFF; m_ok <= 1'b0; m_late <= 1'b0;
                    end
                end
                M_WAITC, M_WAITS: begin
                    if (m_age >= W) m_ph <= (m_ph == M_WAITC) ? M_LOOKC : M_LOOKS;
                    else m_age <= m_age + 9'd1;
                end
                M_LOOKC: begin
                    m_budget <= m_budget - 9'd1;
                    if (edc_early) begin
                        m_er <= m_er - 9'd1; m_lr <= CONFIRM;
                        if (m_er == 9'd1) begin m_ok <= 1'b1; m_ph <= M_END; end
                        else if (m_budget == 9'd1) m_ph <= M_END;
                    end else begin
                        m_lr <= m_lr - 9'd1; m_er <= CONFIRM;
                        if (m_lr == 9'd1) begin m_late <= 1'b1; m_ph <= M_END; end
                        else if (m_budget == 9'd1) m_ph <= M_END;
                    end
                end
                M_LOOKS: begin
                    if (edc_early) begin
                        m_lr <= CONFIRM;
                        if (m_left == 9'd0) m_ph <= M_END;
                        else begin m_left <= m_left - 9'd1; m_ph <= M_STEP; end
                    end else begin
                        m_lr <= m_lr - 9'd1;
                        if (m_lr == 9'd1) begin
                            if (BACKOFF > 0) m_ph <= M_BACK;
                            else begin m_ok <= 1'b1; m_ph <= M_END; end
                        end
                    end
                end
                M_STEP: begin
                    m_age <= 9'd1; m_ph <= M_WAITS;
                end
                M_BACK: begin
                    m_back <= m_back - 9'd1;
                    if (m_back == 9'd1) begin m_ok <= 1'b1; m_ph <= M_END; end
                end
                default: m_ph <= M_IDLE;
            endcase
        end
    end

    wire m_step = (m_ph == M_STEP) || (m_ph == M_BACK);
    wire m_inc  = (m_ph == M_STEP);
    wire m_fin  = (m_ph == M_END);

    // ---- checks ------------------------------------------------------------------
    always @(posedge clk) if (f_valid) begin
        assert (step   == m_step);
        assert (inc    == m_inc);
        assert (fin    == m_fin);
        assert (r_ok   == m_ok);
        assert (r_late == m_late);

        // rules that do not depend on the model
        assert (!inc || step);
        assert (!(step && fin));
        assert (!(r_ok && r_late));
    end

    // a sweep never reports r_late, a check never moves the delay
    reg w_sweep;
    always @(posedge clk) begin
        if (!rst_n) w_sweep <= 1'b0;
        else if (m_free && !go_chk && go_sweep) w_sweep <= 1'b1;
        else if (m_free && go_chk) w_sweep <= 1'b0;
    end
    always @(posedge clk) if (f_valid && rst_n) begin
        if (w_sweep) assert (!r_late);
        if (!w_sweep) assert (!step);
    end

`ifdef COVER_ALL
    always @(posedge clk) if (f_valid) begin
        cover (fin && r_ok && !w_sweep);                 // check: early confirmed
        cover (fin && r_late);                           // check: late confirmed
        cover (fin && !r_ok && !r_late && !w_sweep);     // check: no result
        cover (fin && r_ok && w_sweep);                  // sweep: edge found
        cover (fin && !r_ok && w_sweep);                 // sweep: steps ran out
        cover (step && inc);
        cover (step && !inc);
        cover ((go_chk || go_sweep) && !m_free);         // go while busy
        cover (go_chk && go_sweep && m_free);            // both go inputs at once
    end
`endif
endmodule
