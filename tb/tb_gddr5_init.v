`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// Self-checking testbench for gddr5_init.
//
// "Cycle n" is the state seen after n clock edges since reset was released; start
// is high in cycle 2. Expected cycle numbers are worked out by hand.
//
// dA: T_RESET 10, T_ATS 3, T_ATH 2, T_PWR 20, NOP 2, TRP 4, TMRD 3, WCK_WAIT 5,
//     TRFC 6, three mode-register writes (one in group A), CKE# = 1 at RESET# rise.
//   RESET low 3..12, ATS 13..15 (CKE# high), RESET# high from 16, CKE# low from 18,
//   NOP 33, 34, PRECHARGE ALL 35, MRS 39 (reg 1, 0x123), 47 (reg 2, 0x456),
//   50 (reg 3, 0x789), REFRESH 53 and 59, done in cycle 65.
//   (47 = 39 + tMRD + WCK_WAIT: the WCK wait follows the last group A write.)
// dB: no mode-register writes, T_PWR shorter than tATS + tATH, TRP 4, WCK_WAIT 2.
//   RESET low 3..6, RESET# high from 9, NOP 12, 13, PRECHARGE ALL 14,
//   REFRESH 20 (= 14 + 4 + 2) and 23, done in cycle 26.
// dC: all spacings 1 (commands in consecutive cycles), two group A writes.
//   NOP 7, PRECHARGE ALL 8, MRS 9 and 10, REFRESH 11 and 12, done in cycle 13.
module tb_gddr5_init;

    reg clk, rst_n;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    reg start;

    wire rA, kA, vA, bA, dA_;  wire [4:0] cA; wire [3:0] bkA; wire [13:0] adA;
    gddr5_init #(.T_RESET(10), .T_ATS(3), .T_ATH(2), .T_PWR(20), .CKE_AT_RESET(1),
                 .NOP_COUNT(2), .TRP(4), .TMRD(3), .WCK_WAIT(5), .TRFC(6),
                 .N_MRS(3), .N_MRS_A(1),
                 .MRS_BANKS({52'd0, 4'd3, 4'd2, 4'd1}),
                 .MRS_OPS({156'd0, 12'h789, 12'h456, 12'h123})) uA (
        .clk(clk), .rst_n(rst_n), .start(start), .reset_dev_n(rA), .cke_n(kA),
        .cmd_valid(vA), .cmd(cA), .cmd_bank(bkA), .cmd_addr(adA), .busy(bA), .done(dA_));

    wire rB, kB, vB, bB, dB_;  wire [4:0] cB; wire [3:0] bkB; wire [13:0] adB;
    gddr5_init #(.T_RESET(4), .T_ATS(2), .T_ATH(2), .T_PWR(3), .CKE_AT_RESET(0),
                 .NOP_COUNT(2), .TRP(4), .TMRD(3), .WCK_WAIT(2), .TRFC(3),
                 .N_MRS(0), .N_MRS_A(0)) uB (
        .clk(clk), .rst_n(rst_n), .start(start), .reset_dev_n(rB), .cke_n(kB),
        .cmd_valid(vB), .cmd(cB), .cmd_bank(bkB), .cmd_addr(adB), .busy(bB), .done(dB_));

    wire rC, kC, vC, bC, dC_;  wire [4:0] cC; wire [3:0] bkC; wire [13:0] adC;
    gddr5_init #(.T_RESET(1), .T_ATS(1), .T_ATH(1), .T_PWR(3), .CKE_AT_RESET(1),
                 .NOP_COUNT(1), .TRP(1), .TMRD(1), .WCK_WAIT(0), .TRFC(1),
                 .N_MRS(2), .N_MRS_A(2),
                 .MRS_BANKS({56'd0, 4'd5, 4'd4}),
                 .MRS_OPS({168'd0, 12'hABC, 12'h0F0})) uC (
        .clk(clk), .rst_n(rst_n), .start(start), .reset_dev_n(rC), .cke_n(kC),
        .cmd_valid(vC), .cmd(cC), .cmd_bank(bkC), .cmd_addr(adC), .busy(bC), .done(dC_));

    integer now, errors, checks;

    // Event log: every cycle in which the command is not a NOP.
    integer nA, nB, nC;
    integer evA_c [0:15]; integer evA_cmd [0:15]; integer evA_b [0:15]; integer evA_a [0:15];
    integer evB_c [0:15]; integer evB_cmd [0:15];
    integer evC_c [0:15]; integer evC_cmd [0:15]; integer evC_b [0:15]; integer evC_a [0:15];
    integer nopA, nopB, nopC, firstDoneA, firstDoneB, firstDoneC;
    integer riseA, riseB, riseC, fallA;

    task chk;
        input [127:0] name;
        input integer got;
        input integer exp;
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %0s: got %0d expected %0d", name, got, exp);
            end
        end
    endtask

    // Sample just after each rising edge: the outputs show the state of cycle `now`.
    always @(posedge clk) begin
        #1;
        if (rst_n) begin
            if (vA && cA != `GDDR5_CMD_NOP) begin
                evA_c[nA] = now; evA_cmd[nA] = cA; evA_b[nA] = bkA; evA_a[nA] = adA; nA = nA + 1;
            end
            if (vA && cA == `GDDR5_CMD_NOP) nopA = nopA + 1;
            if (vB && cB != `GDDR5_CMD_NOP) begin
                evB_c[nB] = now; evB_cmd[nB] = cB; nB = nB + 1;
            end
            if (vB && cB == `GDDR5_CMD_NOP) nopB = nopB + 1;
            if (vC && cC != `GDDR5_CMD_NOP) begin
                evC_c[nC] = now; evC_cmd[nC] = cC; evC_b[nC] = bkC; evC_a[nC] = adC; nC = nC + 1;
            end
            if (vC && cC == `GDDR5_CMD_NOP) nopC = nopC + 1;
            if (dA_ && firstDoneA < 0) firstDoneA = now;
            if (dB_ && firstDoneB < 0) firstDoneB = now;
            if (dC_ && firstDoneC < 0) firstDoneC = now;
            if (rA && riseA < 0) riseA = now;
            if (rB && riseB < 0) riseB = now;
            if (rC && riseC < 0) riseC = now;
            if (!kA && fallA < 0 && now > 0 && rA) fallA = now;
            // the bus is released once done
            if (dA_ && vA) begin errors = errors + 1; $display("FAIL dA bus not released"); end
            now = now + 1;
        end
    end

    initial begin
        errors = 0; checks = 0; now = 1; start = 1'b0; rst_n = 1'b0;
        nA = 0; nB = 0; nC = 0; nopA = 0; nopB = 0; nopC = 0;
        firstDoneA = -1; firstDoneB = -1; firstDoneC = -1;
        riseA = -1; riseB = -1; riseC = -1; fallA = -1;
        repeat (3) @(posedge clk);
        #2 rst_n = 1'b1;                     // cycle 0 begins at the next edge
        // start is high in cycle 2: set it after the second edge, clear after the third
        @(posedge clk); @(posedge clk); #2 start = 1'b1;
        @(posedge clk); #2 start = 1'b0;
        repeat (80) @(posedge clk);
        #5;

        // ---- dA ------------------------------------------------------------------
        chk("A events", nA, 6);
        chk("A pre cycle", evA_c[0], 35);   chk("A pre cmd", evA_cmd[0], `GDDR5_CMD_PREALL);
        chk("A mrs0 cycle", evA_c[1], 39);  chk("A mrs0 cmd", evA_cmd[1], `GDDR5_CMD_MRS);
        chk("A mrs0 reg", evA_b[1], 1);     chk("A mrs0 op", evA_a[1], 12'h123);
        chk("A mrs1 cycle", evA_c[2], 47);  chk("A mrs1 reg", evA_b[2], 2);
        chk("A mrs1 op", evA_a[2], 12'h456);
        chk("A mrs2 cycle", evA_c[3], 50);  chk("A mrs2 reg", evA_b[3], 3);
        chk("A mrs2 op", evA_a[3], 12'h789);
        chk("A ref1 cycle", evA_c[4], 53);  chk("A ref1 cmd", evA_cmd[4], `GDDR5_CMD_REF);
        chk("A ref2 cycle", evA_c[5], 59);  chk("A ref2 cmd", evA_cmd[5], `GDDR5_CMD_REF);
        chk("A done", firstDoneA, 65);
        chk("A reset# rise", riseA, 16);
        chk("A cke# fall", fallA, 18);
        chk("A nop cycles", nopA, 64 - 6);  // sampled cycles 1..64, except the six commands

        // ---- dB ------------------------------------------------------------------
        chk("B events", nB, 3);
        chk("B pre cycle", evB_c[0], 14);   chk("B pre cmd", evB_cmd[0], `GDDR5_CMD_PREALL);
        chk("B ref1 cycle", evB_c[1], 20);  chk("B ref1 cmd", evB_cmd[1], `GDDR5_CMD_REF);
        chk("B ref2 cycle", evB_c[2], 23);  chk("B ref2 cmd", evB_cmd[2], `GDDR5_CMD_REF);
        chk("B done", firstDoneB, 26);
        chk("B reset# rise", riseB, 9);

        // ---- dC ------------------------------------------------------------------
        chk("C events", nC, 5);
        chk("C pre cycle", evC_c[0], 8);
        chk("C mrs0 cycle", evC_c[1], 9);   chk("C mrs0 reg", evC_b[1], 4);
        chk("C mrs0 op", evC_a[1], 12'h0F0);
        chk("C mrs1 cycle", evC_c[2], 10);  chk("C mrs1 reg", evC_b[2], 5);
        chk("C mrs1 op", evC_a[2], 12'hABC);
        chk("C ref1 cycle", evC_c[3], 11);
        chk("C ref2 cycle", evC_c[4], 12);
        chk("C done", firstDoneC, 13);

        // after done: bus released, not busy
        chk("A busy after done", bA, 0);
        chk("A valid after done", vA, 0);

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end

endmodule
