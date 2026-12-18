`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_addr_train_formal - formal wrapper for the address training sequencer
//
// Drives gddr5_addr_train with free start and all_idle and, after the first cycle,
// rst_n. The only assumption is a reset in the first cycle.
//
// Two modes:
//   PLANT = 0: dq and dbi_n are free inputs. Only rules on the interface are checked.
//   PLANT = 1: a model of the device. It keeps the address delay tap (zero on adt_zero,
//              +1 on adt_step) and registers the pattern of every special READ. The echo
//              on dq / dbi_n (JESD212C.01 Table 11, written out again here) is that
//              pattern while the tap is inside a window [LO, HI] and its complement outside,
//              and only in the cycle in which the sequencer samples (SAMPLE_DLY + 1 cycles
//              after the READ); in every other cycle the echo is the complement.
//              LO and HI are free constants, so every window, empty ones included,
//              is covered, and so is one tap G inside the window that fails anyway (it
//              splits the window in two runs). With that the outcome of a run is known in advance and is
//              compared at `done`: ok / fail, win_start, win_len, the final tap, the
//              number of READs (NPAT per passing tap, one per failing tap), of steps
//              (NTAP-1 plus the final tap) and of zero pulses (two).
//
// Interface rules (both modes):
//   - the first command of a run is the MRS to MR15 with ENTER_OP (bank 15), with
//     adt_zero, two cycles after a pending request met all_idle (all_idle high in the accepting
//     cycle and in the one after), with ok and fail low; the next MRS is the one with EXIT_OP and comes only
//     after ok or fail was set;
//   - between them only special READs (command ADTRD), the first at least max(TMRD,1)
//     cycles after the enter command and each at least two cycles after the previous one;
//   - adt_step only inside the mode, never in a command cycle, and the tap stays below NTAP;
//   - a READ comes at least max(SETTLE,1) cycles after the last tap change (adt_zero or
//     adt_step);
//   - `done` comes exactly max(TMRD,1) + TADZ + 1 cycles after the exit command and lasts
//     one cycle; active falls the cycle after; at done exactly one of ok and fail is set;
//   - busy is a pending request or an active run.
// Verilog-2005.   -DCOVER_ALL : not used; REACH selects a reachability goal.
// -----------------------------------------------------------------------------
module gddr5_addr_train_formal #(
    parameter PLANT      = 1,
    parameter TMRD       = 1,
    parameter TADZ       = 1,
    parameter SAMPLE_DLY = 1,
    parameter SETTLE     = 1,
    parameter NTAP       = 4,
    parameter NPAT       = 2,
    parameter PAT_FIRST  = 0,
    parameter MIN_WIDTH  = 2,
    parameter HAS_A12A13 = 1,
    parameter REACH      = 0
) (
    input wire        clk,
    input wire        rst_n,
    input wire        start,
    input wire        all_idle,
    input wire [31:0] dq_in,
    input wire [3:0]  dbi_in
);
    localparam [11:0] ENTER_OP = 12'h4A5;
    localparam [11:0] EXIT_OP  = 12'h0B6;

    wire        cmd_valid, adt_zero, adt_step, busy, active, done, ok, fail;
    wire [4:0]  cmd;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;
    wire [7:0]  tap, win_start, win_len;
    wire [31:0] dq;
    wire [3:0]  dbi_n;

    gddr5_addr_train #(.TMRD(TMRD), .TADZ(TADZ), .SAMPLE_DLY(SAMPLE_DLY), .SETTLE(SETTLE),
                       .NTAP(NTAP), .NPAT(NPAT), .PAT_FIRST(PAT_FIRST), .MIN_WIDTH(MIN_WIDTH), .HAS_A12A13(HAS_A12A13),
                       .ENTER_OP(ENTER_OP), .EXIT_OP(EXIT_OP)) dut (
        .clk(clk), .rst_n(rst_n), .start(start), .all_idle(all_idle), .dq(dq), .dbi_n(dbi_n),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr),
        .adt_zero(adt_zero), .adt_step(adt_step), .busy(busy), .active(active),
        .done(done), .ok(ok), .fail(fail), .tap(tap), .win_start(win_start), .win_len(win_len));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- plant ---------------------------------------------------------------------
    (* anyconst *) wire [7:0] k_lo;
    (* anyconst *) wire [7:0] k_hi;
    (* anyconst *) wire [7:0] k_g;      // one tap inside the window that fails anyway (NTAP: none)
    always @(*) if (PLANT != 0) assume (k_lo <= NTAP + 1 && k_hi <= NTAP + 1 && k_g <= NTAP);

    reg [7:0]  p_tap;
    reg [17:0] cap;
    reg [7:0]  p_age;                 // cycles since the last special READ, saturating
    localparam GS = (SAMPLE_DLY > 1) ? SAMPLE_DLY : 1;
    always @(posedge clk) begin
        if (adt_zero) p_tap <= 8'd0;
        else if (adt_step) p_tap <= p_tap + 8'd1;
        if (cmd_valid && cmd == `GDDR5_CMD_ADTRD) cap <= {cmd_bank, cmd_addr};
        if (cmd_valid && cmd == `GDDR5_CMD_ADTRD) p_age <= 8'd1;
        else if (p_age != 8'hFF) p_age <= p_age + 8'd1;
    end
    wire        in_win = (p_tap >= k_lo) && (p_tap <= k_hi) && (p_tap != k_g);
    // the echo is right only in the sampling cycle, SAMPLE_DLY + 1 cycles after the READ
    wire        valid  = (p_age == GS + 1);
    wire [17:0] ech    = (in_win && valid) ? cap : ~cap;
    // pattern bit k: k < 14 is A<k>, 14..17 are BA0..BA3
    reg [31:0] plant_dq;
    reg [3:0]  plant_dbi;
    always @(*) begin
        plant_dq = 32'd0;
        plant_dq[0]  = ech[10]; plant_dq[2]  = ech[9];  plant_dq[4]  = ech[14];
        plant_dq[6]  = ech[17]; plant_dq[16] = ech[16]; plant_dq[18] = ech[15];
        plant_dq[20] = ech[11]; plant_dq[22] = ech[8];
        plant_dq[1]  = ech[0];  plant_dq[3]  = ech[1];  plant_dq[5]  = ech[2];
        plant_dq[7]  = ech[3];  plant_dq[17] = ech[4];  plant_dq[19] = ech[5];
        plant_dq[21] = ech[6];  plant_dq[23] = ech[7];
        plant_dbi = 4'hF;
        if (HAS_A12A13 != 0) begin plant_dbi[0] = ech[12]; plant_dbi[2] = ech[13]; end
    end
    assign dq    = (PLANT != 0) ? plant_dq  : dq_in;
    assign dbi_n = (PLANT != 0) ? plant_dbi : dbi_in;

    // ---- the run on the bus ---------------------------------------------------------
    localparam GM = (TMRD > 1) ? TMRD : 1;
    localparam GSET = (SETTLE > 1) ? SETTLE : 1;
    reg        w_in, w_prev_idle, w_prev2_idle;
    reg [7:0]  w_since_cmd, w_since_rd, w_since_exit, w_since_tap;
    reg        w_have_rd, w_exit;
    reg [15:0] n_rd, n_st, n_zr;

    wire c_mrs  = cmd_valid && cmd == `GDDR5_CMD_MRS;
    wire c_rd   = cmd_valid && cmd == `GDDR5_CMD_ADTRD;
    wire c_ent  = c_mrs && !w_in;
    wire c_ext  = c_mrs && w_in;

    always @(posedge clk) begin
        w_prev_idle <= all_idle;
        w_prev2_idle <= w_prev_idle;
        if (!rst_n) begin
            w_in <= 1'b0; w_since_cmd <= 8'd0; w_since_rd <= 8'd0; w_since_exit <= 8'd0;
            w_have_rd <= 1'b0; w_exit <= 1'b0; n_rd <= 16'd0; n_st <= 16'd0; n_zr <= 16'd0;
            w_since_tap <= 8'hFF;
        end else begin
            if (w_since_tap != 8'hFF) w_since_tap <= w_since_tap + 8'd1;
            if (adt_step || adt_zero) w_since_tap <= 8'd0;
            if (w_since_cmd != 8'hFF) w_since_cmd <= w_since_cmd + 8'd1;
            if (w_since_rd != 8'hFF) w_since_rd <= w_since_rd + 8'd1;
            if (w_exit && w_since_exit != 8'hFF) w_since_exit <= w_since_exit + 8'd1;
            if (c_rd) begin w_since_rd <= 8'd0; w_have_rd <= 1'b1; n_rd <= n_rd + 16'd1; end
            if (adt_step) n_st <= n_st + 16'd1;
            if (adt_zero) n_zr <= n_zr + 16'd1;
            if (c_ent) begin                    // the enter command has its own zero pulse
                w_in <= 1'b1; w_since_cmd <= 8'd0; w_have_rd <= 1'b0;
                n_rd <= 16'd0; n_st <= 16'd0; n_zr <= 16'd1;
            end
            if (c_ext) begin w_in <= 1'b0; w_exit <= 1'b1; w_since_exit <= 8'd0; end
            if (done) w_exit <= 1'b0;
        end
    end

    // expected outcome of a run in PLANT mode: the passing taps are those in [LO, HI] except G;
    // the longest run of them, the first one on a tie
    function [23:0] calc;       // {number of passing taps, start of the longest run, its length}
        input [7:0] lo, hi, g;
        integer t, cur, cs, best, bs, tot;
        begin
            cur = 0; cs = 0; best = 0; bs = 0; tot = 0;
            for (t = 0; t < NTAP; t = t + 1) begin
                if (t >= lo && t <= hi && t != g) begin
                    tot = tot + 1;
                    if (cur == 0) cs = t;
                    cur = cur + 1;
                    if (cur > best) begin best = cur; bs = cs; end
                end else cur = 0;
            end
            calc = {tot[7:0], bs[7:0], best[7:0]};
        end
    endfunction
    wire [23:0] ex     = calc(k_lo, k_hi, k_g);
    wire [7:0]  e_tot  = ex[23:16];
    wire [7:0]  e_st   = (ex[7:0] != 8'd0) ? ex[15:8] : 8'd0;
    wire [7:0]  e_len  = ex[7:0];
    wire        e_good = (e_len >= MIN_WIDTH);
    wire [7:0]  e_tgt  = e_good ? (e_st + ((e_len - 8'd1) >> 1)) : 8'd0;
    wire [15:0] e_rd   = e_tot * NPAT + (NTAP - e_tot);
    wire [15:0] e_stp = (NTAP - 1) + e_tgt;

    always @(posedge clk) if (f_valid && rst_n) begin
        // commands
        if (cmd_valid) begin
            assert (c_mrs || c_rd);
            if (c_ent) begin
                assert (cmd_bank == 4'hF && cmd_addr == {2'b00, ENTER_OP});
                assert (adt_zero && w_prev_idle && w_prev2_idle && !ok && !fail);
            end
            if (c_ext) begin
                assert (cmd_bank == 4'hF && cmd_addr == {2'b00, EXIT_OP});
                assert (ok != fail);
                assert (!adt_step && !adt_zero);
            end
            if (c_rd) begin
                assert (w_in && !ok && !fail);
                assert (w_since_cmd >= GM || w_have_rd);
                assert (!w_have_rd || w_since_rd >= 8'd2);
                assert (w_since_tap >= GSET);              // settled after a tap change
                assert (!adt_step && !adt_zero);
            end
        end
        assert (!(adt_step && !w_in));
        assert (!(adt_step && cmd_valid));
        assert (tap < NTAP);
        if (w_exit && done) assert (w_since_exit == GM + TADZ);
        if (done) begin
            assert (w_exit && !w_in && (ok != fail) && !cmd_valid);
        end
        if (w_exit && !done) assert (active);
        if (active) assert (busy);
        // plant: the result of the run
        if (PLANT != 0) begin
            if (w_in) assert (tap == p_tap);
            if (done) begin
                assert (ok == e_good && fail == !e_good);
                assert (win_len == e_len && win_start == e_st);
                assert (tap == e_tgt && p_tap == e_tgt);
                assert (n_rd == e_rd);
                assert (n_st == e_stp);
                assert (n_zr == 16'd2);
            end
        end
        // reachability goals (each is expected to fail: the event is reachable)
        if (REACH == 1) assert (!(done && ok));
        if (REACH == 2) assert (!(done && fail));
        if (REACH == 3) assert (!(done && ok && tap != 8'd0));
        if (REACH == 4) assert (!(done && ok && win_len != NTAP[7:0] && win_len >= MIN_WIDTH && win_start != 8'd0));
    end
endmodule
