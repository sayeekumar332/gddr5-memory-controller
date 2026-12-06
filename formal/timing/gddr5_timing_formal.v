`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_timing_formal - formal wrapper for the cross-bank timing tracker
//
// Drives gddr5_timing with free command strobes and a free bank number and
// compares act_ok, rd_ok, wr_ok, pre_ok and cmd_err, every cycle, with a model
// written separately from the RTL. The model keeps, for each command type, one
// "cycles since the last accepted command" counter for all banks and one per
// bank group, plus shift registers of accepted ACTIVEs for tFAW and t32AW.
//
//   ACT : tRRDS since any ACT, tRRDL since an ACT in the same group, fewer than
//         four ACTs in the previous TFAW-1 cycles, fewer than 32 in the previous
//         T32AW-1 cycles
//   RD  : tCCDS since any RD, tCCDL since an RD in the same group,
//         tW2RS since any WR, tW2RL since a WR in the same group
//   WR  : tCCDS since any WR, tCCDL since a WR in the same group,
//         tRTW since any RD
//   PRE : tPPD since any PRE
// With BG_ENABLE = 0 only the "S" spacings apply.
//
// Assumptions: the first cycle is a reset; at most one command strobe per cycle
// (the RTL's contract). Strobes may be illegal; the RTL must ignore them and
// raise cmd_err. TFAW must be at least 2 and T32AW at least 1; every spacing
// must be below 255 (the model's counters saturate there).
// Verilog-2005. Run with formal/timing/timing.sby.
//   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_timing_formal #(
    parameter BG_ENABLE = 1,
    parameter GROUP_LSB = 2,
    parameter TRRDS     = 2,
    parameter TRRDL     = 3,
    parameter TFAW      = 11,
    parameter T32AW     = 1,
    parameter TCCDS     = 2,
    parameter TCCDL     = 3,
    parameter TW2RS     = 4,
    parameter TW2RL     = 5,
    parameter TRTW      = 3,
    parameter TPPD      = 2,
    parameter REACH     = 0     // see the reachability block below
) (
    input wire       clk,
    input wire       rst_n,
    input wire       issue_act,
    input wire       issue_rd,
    input wire       issue_wr,
    input wire       issue_pre,
    input wire [3:0] bank
);

    wire [15:0] act_ok, rd_ok, wr_ok;
    wire        pre_ok, cmd_err;

    gddr5_timing #(
        .BG_ENABLE(BG_ENABLE), .GROUP_LSB(GROUP_LSB), .TRRDS(TRRDS),
        .TRRDL(TRRDL), .TFAW(TFAW), .T32AW(T32AW), .TCCDS(TCCDS),
        .TCCDL(TCCDL), .TW2RS(TW2RS), .TW2RL(TW2RL), .TRTW(TRTW), .TPPD(TPPD)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .issue_act(issue_act), .issue_rd(issue_rd), .issue_wr(issue_wr),
        .issue_pre(issue_pre), .bank(bank),
        .act_ok(act_ok), .rd_ok(rd_ok), .wr_ok(wr_ok), .pre_ok(pre_ok),
        .cmd_err(cmd_err)
    );

    // A spacing of N cycles (0 counts as 1) opens the gate in cycle t+N.
    localparam [7:0] M_RRDS = (TRRDS > 1) ? TRRDS : 1;
    localparam [7:0] M_RRDL = (TRRDL > 1) ? TRRDL : 1;
    localparam [7:0] M_CCDS = (TCCDS > 1) ? TCCDS : 1;
    localparam [7:0] M_CCDL = (TCCDL > 1) ? TCCDL : 1;
    localparam [7:0] M_W2RS = (TW2RS > 1) ? TW2RS : 1;
    localparam [7:0] M_W2RL = (TW2RL > 1) ? TW2RL : 1;
    localparam [7:0] M_RTW  = (TRTW  > 1) ? TRTW  : 1;
    localparam [7:0] M_PPD  = (TPPD  > 1) ? TPPD  : 1;

    // ---- specification model -------------------------------------------------
    reg [7:0]  s_act = 8'd255, s_rd = 8'd255, s_wr = 8'd255, s_ppd = 8'd255;
    reg [31:0] sg_act = {4{8'd255}}, sg_rd = {4{8'd255}}, sg_wr = {4{8'd255}};
    localparam W32 = (T32AW > 1) ? T32AW : 2;
    reg [TFAW-1:0] h_faw = {TFAW{1'b0}};
    reg [W32-1:0]  h_32  = {W32{1'b0}};

    integer i;
    reg [6:0] n_faw, n_32;      // counts of accepted ACTIVEs in the history
    always @(*) begin
        n_faw = 7'd0;
        for (i = 0; i < TFAW - 1; i = i + 1) n_faw = n_faw + {6'd0, h_faw[i]};
        n_32 = 7'd0;
        for (i = 0; i < T32AW - 1; i = i + 1) n_32 = n_32 + {6'd0, h_32[i]};
    end
    wire faw_m  = (n_faw >= 7'd4);
    wire aw32_m = (n_32  >= 7'd32);

    // group of the strobed bank
    wire [1:0] sgrp = (GROUP_LSB == 2) ? bank[3:2] : bank[2:1];

    wire [15:0] m_act_ok, m_rd_ok, m_wr_ok;
    genvar gi;
    generate
        for (gi = 0; gi < 16; gi = gi + 1) begin : g_m
            localparam integer G = (gi >> GROUP_LSB) % 4;
            assign m_act_ok[gi] = (s_act >= M_RRDS) && !faw_m && !aw32_m &&
                                  ((BG_ENABLE == 0) || (sg_act[8*G +: 8] >= M_RRDL));
            assign m_rd_ok[gi]  = (s_rd >= M_CCDS) && (s_wr >= M_W2RS) &&
                                  ((BG_ENABLE == 0) ||
                                   (sg_rd[8*G +: 8] >= M_CCDL && sg_wr[8*G +: 8] >= M_W2RL));
            assign m_wr_ok[gi]  = (s_wr >= M_CCDS) && (s_rd >= M_RTW) &&
                                  ((BG_ENABLE == 0) || (sg_wr[8*G +: 8] >= M_CCDL));
        end
    endgenerate
    wire m_pre_ok = (s_ppd >= M_PPD);

    wire acc_act = issue_act && m_act_ok[bank];
    wire acc_rd  = issue_rd  && m_rd_ok[bank];
    wire acc_wr  = issue_wr  && m_wr_ok[bank];
    wire acc_pre = issue_pre && m_pre_ok;

    wire m_bad = (issue_act && !m_act_ok[bank]) || (issue_rd && !m_rd_ok[bank])
              || (issue_wr  && !m_wr_ok[bank])  || (issue_pre && !m_pre_ok);

    integer g;
    always @(posedge clk) begin
        if (!rst_n) begin
            s_act <= 8'd255; s_rd <= 8'd255; s_wr <= 8'd255; s_ppd <= 8'd255;
            sg_act <= {4{8'd255}}; sg_rd <= {4{8'd255}}; sg_wr <= {4{8'd255}};
            h_faw <= {TFAW{1'b0}}; h_32 <= {W32{1'b0}};
        end else begin
            if (s_act != 8'd255) s_act <= s_act + 8'd1;
            if (s_rd  != 8'd255) s_rd  <= s_rd  + 8'd1;
            if (s_wr  != 8'd255) s_wr  <= s_wr  + 8'd1;
            if (s_ppd != 8'd255) s_ppd <= s_ppd + 8'd1;
            for (g = 0; g < 4; g = g + 1) begin
                if (sg_act[8*g +: 8] != 8'd255) sg_act[8*g +: 8] <= sg_act[8*g +: 8] + 8'd1;
                if (sg_rd[8*g +: 8]  != 8'd255) sg_rd[8*g +: 8]  <= sg_rd[8*g +: 8]  + 8'd1;
                if (sg_wr[8*g +: 8]  != 8'd255) sg_wr[8*g +: 8]  <= sg_wr[8*g +: 8]  + 8'd1;
            end
            h_faw <= {h_faw[TFAW-2:0], acc_act};
            h_32  <= {h_32[W32-2:0], acc_act};

            if (acc_act) begin s_act <= 8'd1; sg_act[8*sgrp +: 8] <= 8'd1; end
            if (acc_rd)  begin s_rd  <= 8'd1; sg_rd[8*sgrp +: 8]  <= 8'd1; end
            if (acc_wr)  begin s_wr  <= 8'd1; sg_wr[8*sgrp +: 8]  <= 8'd1; end
            if (acc_pre) s_ppd <= 8'd1;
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
    always @(*) assume (({2'b00, issue_act} + {2'b00, issue_rd} +
                         {2'b00, issue_wr} + {2'b00, issue_pre}) <= 4'd1);

    // ---- the outputs agree with the model, every cycle ----------------------
    always @(posedge clk) if (f_valid) begin
        assert (act_ok == m_act_ok);
        assert (rd_ok  == m_rd_ok);
        assert (wr_ok  == m_wr_ok);
        assert (pre_ok == m_pre_ok);
        if (p_rst_n) assert (cmd_err == p_bad);
        else         assert (!cmd_err);
    end

    // ---- tFAW as a rule, observed on the RTL's own accepted ACTIVEs ---------
    // (independent of the model's acceptance): at most four in any TFAW cycles
    reg [TFAW-1:0] d_hist = {TFAW{1'b0}};
    wire acc_act_d = issue_act && act_ok[bank];
    integer j;
    reg [6:0] n_d;
    always @(*) begin
        n_d = 7'd0;
        for (j = 0; j < TFAW - 1; j = j + 1) n_d = n_d + {6'd0, d_hist[j]};
    end
    always @(posedge clk) begin
        if (!rst_n) d_hist <= {TFAW{1'b0}};
        else        d_hist <= {d_hist[TFAW-2:0], acc_act_d};
    end
    always @(posedge clk) if (f_valid) assert (n_d + {6'd0, acc_act_d} <= 7'd4);

`ifdef COVER_ALL
    // ---- reachability: each condition below can occur -----------------------
    // Task reach_K asks the checker to prove condition K can NOT happen; the
    // proof is expected to fail, and the failure is the evidence that K is
    // reachable (see timing.sby). REACH = 0 disables all of them.
    wire [11:1] reach_cond = {
        aw32_m,                                                     // 11: t32AW window full (config f)
        !rd_ok[bank] && s_wr < M_W2RS && s_rd >= M_CCDS,            // 10: write-to-read blocks a read
        !wr_ok[bank] && s_rd < M_RTW && s_wr >= M_CCDS,             //  9: read-to-write blocks a write
        acc_rd && sg_rd[8*sgrp +: 8] < 8'd255 && s_wr < 8'd255,     //  8: a read after earlier reads and writes
        !act_ok[bank] && (s_act >= M_RRDS) && !faw_m,               //  7: group spacing alone blocks an ACTIVE
        faw_m,                                                      //  6: tFAW window full
        cmd_err,                                                    //  5
        acc_pre,                                                    //  4
        acc_wr,                                                     //  3
        acc_rd,                                                     //  2
        acc_act                                                     //  1
    };
    always @(posedge clk) if (f_valid && REACH != 0) assert (!reach_cond[REACH]);
`endif

endmodule
