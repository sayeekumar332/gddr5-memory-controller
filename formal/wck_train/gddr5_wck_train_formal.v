`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_wck_train_formal - formal wrapper for the WCK2CK training sequencer
//
// Drives gddr5_wck_train with free start, all_idle and, after the first cycle,
// rst_n. The two real channel modules (gddr5_wck_ch) are inside the DUT. The
// mode-register values are distinct constants so that a wrong table index shows.
// The only assumption is a reset in the first cycle.
//
// Two modes:
//   PLANT = 0: edc01_early and edc23_early are free inputs. Only rules on the
//              interface are checked (command order, spacing, the one-pulse
//              done, entry conditions, ok/fail/inversion bookkeeping, step
//              windows, step counts bounded).
//   PLANT = 1: the phase detectors come from a small model of the WCK delay
//              lines, driven by the step pulses. Each channel has a constant
//              threshold for each inversion state, free (anyconst) in 0..MAX_STEPS+2:
//              the reading is "early" while the delay position is below the
//              threshold, and position 0 is set by wck_zero. With that the whole
//              outcome of a run is known in advance, and is compared at `done`:
//              the number of inversion changes, which channels were inverted, ok
//              and fail, the PLL command, the step and back-off pulse counts of
//              each channel and the final delay position.
//
// Interface rules (both modes):
//   - cmd is MRS whenever cmd_valid; bank 3 except the PLL reset (bank 1);
//     the address field comes from ENTER_OPS / EXIT_OPS at the index
//     {inv23, inv01} or from PLLRST_OP;
//   - the first command of a run (enter) has wck_zero, comes two cycles after a
//     pending request met all_idle, with all_idle still high in between, and ok
//     and fail are low then; other commands have no wck_zero;
//   - a command follows the previous one by at least max(TMRD,1) cycles; the PLL
//     reset is followed by the exit command after exactly max(TLK,TMRD,1) cycles;
//     `done` comes exactly max(TMRD,1) cycles after the exit command and lasts
//     one cycle; active falls the cycle after;
//   - an inversion command comes only straight after the enter command, at most
//     once per run, only with INV_FIX, and the inversion bits change only then;
//   - the PLL command only with PLL_ON, after ok, once; the exit command only
//     after ok or fail (not both), and after a PLL command when PLL_ON and ok;
//   - ok and fail change only at the commands above; at done exactly one is set;
//   - delay steps only between the enter command and the PLL or exit command, not
//     in a command cycle, and at least max(TMRD,1) cycles after the last command;
//   - busy is a pending request or an active run, and requests while one is
//     pending count as one.
// Verilog-2005.   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_wck_train_formal #(
    parameter PLANT     = 1,
    parameter TMRD      = 2,
    parameter TLK       = 3,
    parameter SETTLE    = 1,
    parameter CONFIRM   = 1,
    parameter MAX_STEPS = 2,
    parameter BACKOFF   = 0,
    parameter PLL_ON    = 0,
    parameter INV_FIX   = 1,
    parameter REACH     = 0
) (
    input wire clk,
    input wire rst_n,
    input wire start,
    input wire all_idle,
    input wire edc01_in,
    input wire edc23_in
);
    localparam [47:0] ENTER_OPS = {12'h4A4, 12'h3A3, 12'h2A2, 12'h1A1};
    localparam [47:0] EXIT_OPS  = {12'h4B4, 12'h3B3, 12'h2B2, 12'h1B1};
    localparam [11:0] PLLRST_OP = 12'h5C5;

    wire        cmd_valid, wck_zero, wck01_step, wck01_inc, wck23_step, wck23_inc;
    wire        busy, active, done, ok, fail, inv01, inv23;
    wire [4:0]  cmd;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;

    reg  [5:0]  pos01, pos23;          // plant: delay positions (two's complement)
    wire edc01_early, edc23_early;
    wire [2:0]  ta01, tb01, ta23, tb23;
    (* anyconst *) wire [2:0] k_ta01;
    (* anyconst *) wire [2:0] k_tb01;
    (* anyconst *) wire [2:0] k_ta23;
    (* anyconst *) wire [2:0] k_tb23;
    assign ta01 = k_ta01; assign tb01 = k_tb01; assign ta23 = k_ta23; assign tb23 = k_tb23;
    always @(*) if (PLANT != 0) begin
        assume (ta01 <= MAX_STEPS + 2); assume (tb01 <= MAX_STEPS + 2);
        assume (ta23 <= MAX_STEPS + 2); assume (tb23 <= MAX_STEPS + 2);
    end
    wire [2:0] th01 = inv01 ? tb01 : ta01;
    wire [2:0] th23 = inv23 ? tb23 : ta23;
    assign edc01_early = (PLANT != 0) ? ($signed(pos01) < $signed({3'b000, th01})) : edc01_in;
    assign edc23_early = (PLANT != 0) ? ($signed(pos23) < $signed({3'b000, th23})) : edc23_in;

    gddr5_wck_train #(.TMRD(TMRD), .TLK(TLK), .SETTLE(SETTLE), .CONFIRM(CONFIRM),
                      .MAX_STEPS(MAX_STEPS), .BACKOFF(BACKOFF), .PLL_ON(PLL_ON),
                      .INV_FIX(INV_FIX), .ENTER_OPS(ENTER_OPS), .EXIT_OPS(EXIT_OPS),
                      .PLLRST_OP(PLLRST_OP)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .all_idle(all_idle),
        .edc01_early(edc01_early), .edc23_early(edc23_early),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr),
        .wck_zero(wck_zero), .wck01_step(wck01_step), .wck01_inc(wck01_inc),
        .wck23_step(wck23_step), .wck23_inc(wck23_inc),
        .busy(busy), .active(active), .done(done), .ok(ok), .fail(fail),
        .inv01(inv01), .inv23(inv23));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // plant: the delay position follows the step pulses; wck_zero sets it to zero
    always @(posedge clk) begin
        if (wck_zero) begin pos01 <= 6'd0; pos23 <= 6'd0; end
        else begin
            if (wck01_step) pos01 <= wck01_inc ? pos01 + 6'd1 : pos01 - 6'd1;
            if (wck23_step) pos23 <= wck23_inc ? pos23 + 6'd1 : pos23 - 6'd1;
        end
    end

    // ---- constants ---------------------------------------------------------------
    localparam GM  = (TMRD > 1) ? TMRD : 1;                              // after a mode command
    localparam GLK = (TLK > TMRD) ? TLK : TMRD;
    localparam GL  = (GLK > 1) ? GLK : 1;                                // PLL reset to exit

    // ---- the command on the bus -----------------------------------------------------
    reg w_run, w_exited, w_pll, w_ent_last, w_req;
    reg [1:0] w_ninv;
    reg [4:0] w_gap, w_gx;
    wire c_ent = cmd_valid && !w_run;
    wire c_pll = cmd_valid && w_run && (cmd_bank == 4'd1);
    wire c_ext = cmd_valid && w_run && (cmd_bank == 4'd3) && (ok || fail);
    wire c_inv = cmd_valid && w_run && (cmd_bank == 4'd3) && !ok && !fail;

    wire [1:0]  idx   = {inv23, inv01};
    wire [11:0] e_ent = ENTER_OPS[12*idx +: 12];
    wire [11:0] e_ext = EXIT_OPS[12*idx +: 12];

    // ---- history and run monitor -------------------------------------------------------
    reg        p_rst_n, p_all_idle, p_all_idle2, p_active, p_active2, p_start;
    reg        p_ok, p_fail, p_inv01, p_inv23, p_done, p_busy;
    reg [3:0]  n_inc01, n_dec01, n_inc23, n_dec23;
    reg        r_inv01, r_inv23;                  // inversion bits at the enter command
    wire       rise = start && !p_start;
    always @(posedge clk) begin
        p_rst_n <= rst_n; p_all_idle <= all_idle; p_all_idle2 <= p_all_idle;
        p_active <= active; p_active2 <= p_active; p_start <= rst_n ? start : 1'b0;
        p_busy <= busy; p_ok <= ok; p_fail <= fail; p_inv01 <= inv01; p_inv23 <= inv23; p_done <= done;
        if (!rst_n) begin
            w_run <= 1'b0; w_exited <= 1'b0; w_pll <= 1'b0; w_ent_last <= 1'b0; w_req <= 1'b0;
            w_ninv <= 2'd0; w_gap <= 5'h1F; w_gx <= 5'h1F;
            n_inc01 <= 4'd0; n_dec01 <= 4'd0; n_inc23 <= 4'd0; n_dec23 <= 4'd0;
            r_inv01 <= 1'b0; r_inv23 <= 1'b0;
        end else begin
            w_gap <= cmd_valid ? 5'd1 : ((w_gap == 5'h1F) ? 5'h1F : w_gap + 5'd1);
            w_gx  <= c_ext ? 5'd1 : ((w_gx == 5'h1F) ? 5'h1F : w_gx + 5'd1);
            // a request is a rising edge of start; the run start takes it
            w_req <= rise ? 1'b1 : (c_ent ? 1'b0 : w_req);
            if (c_ent) begin
                w_run <= 1'b1; w_exited <= 1'b0; w_pll <= 1'b0; w_ninv <= 2'd0;
                n_inc01 <= 4'd0; n_dec01 <= 4'd0; n_inc23 <= 4'd0; n_dec23 <= 4'd0;
                r_inv01 <= inv01; r_inv23 <= inv23;
            end
            if (cmd_valid) w_ent_last <= c_ent;
            if (c_pll) w_pll <= 1'b1;
            if (c_inv && w_ninv != 2'd3) w_ninv <= w_ninv + 2'd1;
            if (c_ext) w_exited <= 1'b1;
            if (done) w_run <= 1'b0;
            if (wck01_step &&  wck01_inc && n_inc01 != 4'hF) n_inc01 <= n_inc01 + 4'd1;
            if (wck01_step && !wck01_inc && n_dec01 != 4'hF) n_dec01 <= n_dec01 + 4'd1;
            if (wck23_step &&  wck23_inc && n_inc23 != 4'hF) n_inc23 <= n_inc23 + 4'd1;
            if (wck23_step && !wck23_inc && n_dec23 != 4'hF) n_dec23 <= n_dec23 + 4'd1;
        end
    end

    wire okx   = f_valid && p_rst_n;
    wire stepx = wck01_step || wck23_step;

    wire inc_without_step = (wck01_inc && !wck01_step) || (wck23_inc && !wck23_step);
    always @(posedge clk) if (f_valid) begin
        assert (!(ok && fail));
        assert (!(done && p_done && p_rst_n));
        assert (!inc_without_step);
    end

    // the cycle after a reset cycle: idle, not inverted, nothing reported
    always @(posedge clk) if (f_valid && !p_rst_n) begin
        assert (!active && !busy && !cmd_valid && !done && !ok && !fail);
        assert (!inv01 && !inv23);
        assert (!wck_zero && !wck01_step && !wck23_step);
    end

    always @(posedge clk) if (okx) begin
        // ---- the commands ----------------------------------------------------------------
        if (cmd_valid) assert (cmd == `GDDR5_CMD_MRS);
        if (cmd_valid && !c_pll) assert (cmd_bank == 4'd3);
        if (c_ent || c_inv) assert (cmd_addr == {2'b00, e_ent});
        if (c_ext)          assert (cmd_addr == {2'b00, e_ext});
        if (c_pll)          assert (cmd_addr == {2'b00, PLLRST_OP});
        assert (wck_zero == c_ent);

        // the enter command: a request met all_idle, which still held a cycle later
        if (c_ent) begin
            assert (p_all_idle && p_all_idle2);
            assert (!ok && !fail);
            assert (inv01 == p_inv01 && inv23 == p_inv23);
        end
        // the cycle after a request is accepted: either the enter command or back to idle
        if (p_active && !p_active2) begin
            assert (cmd_valid == p_all_idle);
            assert (active == p_all_idle);
        end
        if (!p_active) assert (active == (p_busy && p_all_idle));

        // inversion command
        if (c_inv) begin
            assert (INV_FIX != 0);
            assert (w_ent_last && w_ninv == 2'd0);
            assert (inv01 != p_inv01 || inv23 != p_inv23);
        end
        if (inv01 != p_inv01 || inv23 != p_inv23) assert (c_inv);

        // PLL reset command
        if (c_pll) begin
            assert (PLL_ON != 0);
            assert (ok && !fail && !w_pll);
        end

        // exit command
        if (c_ext) begin
            assert (ok != fail);
            assert (PLL_ON == 0 || !ok || w_pll);
            assert (PLL_ON != 0 || !w_pll);
            assert (!w_exited);
        end

        // spacing
        if (cmd_valid && !c_ent) assert (w_gap >= GM);
        if (c_ext && w_pll)      assert (w_gap == GL);
        if (done) begin
            assert (w_exited && w_gx == GM);
            assert (ok != fail);
        end
        if (p_done) assert (!active);

        // ok and fail change only at the commands above
        if (ok && !p_ok)     assert (c_pll || c_ext);
        if (fail && !p_fail) assert (c_ext);
        if (!ok && p_ok)     assert (c_ent);
        if (!fail && p_fail) assert (c_ent);

        // delay steps
        if (stepx) begin
            assert (w_run && !w_exited && !w_pll && !cmd_valid);
            assert (w_gap >= GM);
        end

        // busy
        assert (busy == (active || (w_req && !c_ent)));
        assert (!active || busy);
    end

    // ---- the outcome of a run, known in advance (PLANT = 1) ----------------------------------
    wire [2:0] t01_0 = r_inv01 ? tb01 : ta01;
    wire [2:0] t23_0 = r_inv23 ? tb23 : ta23;
    wire       e0_1  = (t01_0 != 3'd0);
    wire       e1_1  = (t23_0 != 3'd0);
    wire       pass1 = e0_1 && e1_1;
    wire       tried = !pass1 && (INV_FIX != 0);
    wire       i01n  = r_inv01 ^ (tried && !e0_1);
    wire       i23n  = r_inv23 ^ (tried && !e1_1);
    wire [2:0] tf01  = i01n ? tb01 : ta01;
    wire [2:0] tf23  = i23n ? tb23 : ta23;
    wire       pchk  = pass1 || (tried && tf01 != 3'd0 && tf23 != 3'd0);
    wire       okc0  = pchk && (tf01 <= MAX_STEPS);
    wire       okc1  = pchk && (tf23 <= MAX_STEPS);
    wire       ok_e  = okc0 && okc1;
    wire [3:0] inc01_e = !pchk ? 4'd0 : okc0 ? {1'b0, tf01} : MAX_STEPS;
    wire [3:0] inc23_e = !pchk ? 4'd0 : okc1 ? {1'b0, tf23} : MAX_STEPS;
    wire [3:0] dec01_e = (pchk && okc0) ? BACKOFF : 4'd0;
    wire [3:0] dec23_e = (pchk && okc1) ? BACKOFF : 4'd0;

    always @(posedge clk) if (okx && PLANT != 0 && done) begin
        assert (ok == ok_e);
        assert (fail == !ok_e);
        assert (w_ninv == (tried ? 2'd1 : 2'd0));
        assert (w_pll == (ok_e && PLL_ON != 0));
        assert (inv01 == (tried ? i01n : r_inv01));
        assert (inv23 == (tried ? i23n : r_inv23));
        assert (n_inc01 == inc01_e && n_dec01 == dec01_e);
        assert (n_inc23 == inc23_e && n_dec23 == dec23_e);
        assert (pos01 == {2'b00, inc01_e} - {2'b00, dec01_e});
        assert (pos23 == {2'b00, inc23_e} - {2'b00, dec23_e});
    end

    // ---- reachability ------------------------------------------------------------------------
    // REACH = K asserts that condition K never happens; the task is expected to
    // FAIL, and the failure shows the condition can be reached (see wck_train.sby).
    //   1: a run ends aligned        2: a run ends not aligned
    //   3: an inversion command      4: an aligned run after an inversion command
    //   5: the PLL reset command     6: back-off steps taken in an aligned run
    //   7: a request accepted a cycle after another run ended (second run)
    wire [7:0] reach_cond;
    reg        w_seen_done;
    always @(posedge clk) begin
        if (!rst_n) w_seen_done <= 1'b0; else if (done) w_seen_done <= 1'b1;
    end
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = done && ok;
    assign reach_cond[2] = done && fail;
    assign reach_cond[3] = c_inv;
    assign reach_cond[4] = done && ok && w_ninv == 2'd1;
    assign reach_cond[5] = c_pll;
    assign reach_cond[6] = done && ok && n_dec01 != 4'd0;
    assign reach_cond[7] = c_ent && w_seen_done;
    always @(posedge clk) if (f_valid && REACH != 0) assert (!reach_cond[REACH]);
endmodule
