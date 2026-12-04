`timescale 1ns/1ps
// Self-checking testbench for gddr5_refresh_ab.
//
// "Cycle n" is the state seen after n clock edges since reset was released.
// dA (TREFI 20, TRFC 7, TRP 4, MAX_DEBT 4, URGENT_DEBT 3) is walked through one
// long scenario; the expected cycle numbers are worked out by hand:
//   debt ticks end of cycles 19, 39, 59 ...  (debt +1 in the next cycle)
//   a spacing N after a command in cycle t opens the gate in cycle t+N.
// dB (TREFI 3, TRFC 7, TRP 4, MAX_DEBT 8, URGENT_DEBT 6) checks that the tRFC
// gate holds REFRESH off although debt is already waiting.
module tb_gddr5_refresh_ab;

    reg clk, rst_n;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    reg  a_idle, a_ref, a_pre, a_sync;
    wire a_valid, a_urgent, a_needpre, a_busy, a_eo, a_ea;
    wire [4:0] a_debt;
    gddr5_refresh_ab #(.TREFI(20), .MAX_DEBT(4), .URGENT_DEBT(3), .TRFC(7), .TRP(4)) dA (
        .clk(clk), .rst_n(rst_n), .all_idle(a_idle), .ref_ack(a_ref), .pre_ack(a_pre),
        .ref_sync(a_sync), .ref_valid(a_valid), .ref_urgent(a_urgent), .ref_need_pre(a_needpre),
        .ref_busy(a_busy), .debt(a_debt), .err_overdue(a_eo), .err_ack(a_ea));

    reg  b_ref;
    wire b_valid, b_urgent, b_needpre, b_busy, b_eo, b_ea;
    wire [4:0] b_debt;
    gddr5_refresh_ab #(.TREFI(3), .MAX_DEBT(8), .URGENT_DEBT(6), .TRFC(7), .TRP(4)) dB (
        .clk(clk), .rst_n(rst_n), .all_idle(1'b1), .ref_ack(b_ref), .pre_ack(1'b0),
        .ref_sync(1'b0), .ref_valid(b_valid), .ref_urgent(b_urgent), .ref_need_pre(b_needpre),
        .ref_busy(b_busy), .debt(b_debt), .err_overdue(b_eo), .err_ack(b_ea));

    integer now, errors, checks;

    task step;
        begin
            @(posedge clk); #1;
            now = now + 1;
        end
    endtask

    task goto;
        input integer target;
        begin
            while (now < target) step;
        end
    endtask

    task chk;
        input [127:0] name;
        input integer got;
        input integer exp;
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL cycle %0d %0s: got %0d expected %0d", now, name, got, exp);
            end
        end
    endtask

    initial begin
        errors = 0; checks = 0; now = 0;
        rst_n = 1'b0; a_idle = 1'b1; a_ref = 1'b0; a_pre = 1'b0; a_sync = 1'b0; b_ref = 1'b0;
        repeat (3) @(posedge clk);
        #1 rst_n = 1'b1;
        now = 0;

        // ---- S1: first obligation appears after TREFI cycles --------------------
        chk("reset debt", a_debt, 0);
        chk("reset valid", a_valid, 0);
        chk("reset busy", a_busy, 0);
        goto(19);
        chk("c19 debt", a_debt, 0);
        chk("c19 valid", a_valid, 0);
        step;                                   // cycle 20
        chk("c20 debt", a_debt, 1);
        chk("c20 valid", a_valid, 1);
        chk("c20 urgent", a_urgent, 0);

        // ---- S2: REFRESH acknowledged in cycle 20 -------------------------------
        a_ref = 1'b1; step; a_ref = 1'b0;       // cycle 21
        chk("c21 debt", a_debt, 0);
        chk("c21 busy", a_busy, 1);
        goto(26);
        chk("c26 busy", a_busy, 1);
        step;                                   // cycle 27 = 20 + TRFC
        chk("c27 busy", a_busy, 0);

        // ---- S3: banks stay open: urgency, then a missed deadline ----------------
        a_idle = 1'b0;
        goto(59);
        chk("c59 debt", a_debt, 1);
        step;                                   // cycle 60
        chk("c60 debt", a_debt, 2);
        goto(79);
        chk("c79 urgent", a_urgent, 0);
        chk("c79 need_pre", a_needpre, 0);
        step;                                   // cycle 80: debt 3
        chk("c80 debt", a_debt, 3);
        chk("c80 urgent", a_urgent, 1);
        chk("c80 need_pre", a_needpre, 1);
        chk("c80 valid", a_valid, 0);
        goto(100);
        chk("c100 debt", a_debt, 4);
        goto(119);
        chk("c119 overdue", a_eo, 0);
        step;                                   // cycle 120: tick at debt == MAX
        chk("c120 overdue", a_eo, 1);
        chk("c120 debt", a_debt, 4);

        // ---- S4: PRECHARGE ALL, tRP gate, then REFRESH, then tRFC gate -----------
        a_pre = 1'b1; step; a_pre = 1'b0;       // PRECHARGE ALL in cycle 120
        a_idle = 1'b1; #1;                      // cycle 121: banks closed
        chk("c121 valid", a_valid, 0);
        chk("c121 need_pre", a_needpre, 0);
        goto(123);
        chk("c123 valid", a_valid, 0);
        step;                                   // cycle 124 = 120 + TRP
        chk("c124 valid", a_valid, 1);
        a_ref = 1'b1; step; a_ref = 1'b0;       // REFRESH in cycle 124
        chk("c125 debt", a_debt, 3);
        goto(130);
        chk("c130 valid", a_valid, 0);          // debt 3, but tRFC gate closed
        chk("c130 busy", a_busy, 1);
        step;                                   // cycle 131 = 124 + TRFC
        chk("c131 valid", a_valid, 1);
        chk("c131 busy", a_busy, 0);
        a_ref = 1'b1; step; a_ref = 1'b0;       // REFRESH in cycle 131
        chk("c132 debt", a_debt, 2);

        // ---- S5: REFRESH acknowledged in the same cycle as a tick keeps the debt --
        goto(138);
        chk("c138 valid", a_valid, 1);
        chk("c138 debt", a_debt, 2);
        goto(139);
        a_ref = 1'b1; step; a_ref = 1'b0;       // REFRESH in cycle 139, tick at its end
        chk("c140 debt", a_debt, 2);
        chk("c140 err_ack", a_ea, 0);

        // ---- S6: REFRESH acknowledged while not allowed --------------------------
        goto(141);
        chk("c141 valid", a_valid, 0);
        a_ref = 1'b1; step; a_ref = 1'b0;
        chk("c142 err_ack", a_ea, 1);

        // ---- S7: self-refresh exit clears debt and restarts the interval ---------
        goto(150);
        a_sync = 1'b1; step; a_sync = 1'b0;     // cycle 151
        chk("c151 debt", a_debt, 0);
        chk("c151 overdue kept", a_eo, 1);
        goto(170);
        chk("c170 debt", a_debt, 0);
        step;                                   // cycle 171 = 151 + TREFI - 1 + 1
        chk("c171 debt", a_debt, 1);

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end

    // dB: debt is already waiting when REFRESH issues, so tRFC alone holds it off.
    // Obligations arrive at cycles 3, 6, 9 ... (debt +1 in the next cycle after each tick).
    reg b_done;
    initial begin
        b_done = 1'b0;
        wait (now == 3);
        chk("dB c3 valid", b_valid, 1);
        chk("dB c3 debt", b_debt, 1);
        b_ref = 1'b1; @(posedge clk); #1; b_ref = 1'b0;   // REFRESH in cycle 3
        wait (now == 9);
        chk("dB c9 debt", b_debt, 2);
        chk("dB c9 valid", b_valid, 0);                    // gate closed until cycle 10
        chk("dB c9 busy", b_busy, 1);
        wait (now == 10);
        chk("dB c10 valid", b_valid, 1);
        chk("dB c10 busy", b_busy, 0);
    end

endmodule
