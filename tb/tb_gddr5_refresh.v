`timescale 1ns/1ps
// Self-checking testbench for gddr5_refresh.
// Small values: one debt unit per 20 cycles, MAX_DEBT 4, URGENT_DEBT 3,
// tRFCPB 5, tRREFD 2.
module tb_gddr5_refresh;

    reg         clk;
    reg         rst_n;
    reg  [15:0] can;
    reg         cmd_ok;
    reg         ack;
    reg         sync;
    wire        valid;
    wire [3:0]  bank;
    wire        urgent;
    wire        need_pre;
    wire [4:0]  debt;
    wire [15:0] pending;
    wire        err_overdue;
    wire        err_ack;

    gddr5_refresh #(.TREFIPB(20), .MAX_DEBT(4), .URGENT_DEBT(3), .TRFCPB(5), .TRREFD(2)) dut (
        .clk(clk), .rst_n(rst_n),
        .bank_can_refpb(can), .cmd_ok(cmd_ok), .ref_ack(ack), .ref_sync(sync),
        .ref_valid(valid), .ref_bank(bank), .ref_urgent(urgent), .ref_need_pre(need_pre),
        .debt(debt), .pending(pending), .err_overdue(err_overdue), .err_ack(err_ack));

    // Second instance with a short interval and a deep debt limit, so that debt
    // never runs out while a whole set is refreshed.
    reg         ack2;
    reg         sync2;
    wire        valid2;
    wire [3:0]  bank2;
    wire        urgent2, need_pre2, err_overdue2, err_ack2;
    wire [4:0]  debt2;
    wire [15:0] pending2;

    gddr5_refresh #(.TREFIPB(3), .MAX_DEBT(16), .URGENT_DEBT(12), .TRFCPB(5), .TRREFD(2)) dut2 (
        .clk(clk), .rst_n(rst_n),
        .bank_can_refpb(16'hFFFF), .cmd_ok(1'b1), .ref_ack(ack2), .ref_sync(sync2),
        .ref_valid(valid2), .ref_bank(bank2), .ref_urgent(urgent2), .ref_need_pre(need_pre2),
        .debt(debt2), .pending(pending2), .err_overdue(err_overdue2), .err_ack(err_ack2));

    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer errors;
    integer checks;
    integer i;
    integer t0;
    integer cyc;

    task step;
        begin @(posedge clk); #1; cyc = cyc + 1; end
    endtask

    task check;
        input [255:0] name;
        input integer got;
        input integer exp;
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL %0s: got %0d expected %0d (cycle %0d)", name, got, exp, cyc);
            end
        end
    endtask

    task do_reset;
        begin
            rst_n = 1'b0; ack = 1'b0; sync = 1'b0; can = 16'hFFFF; cmd_ok = 1'b1;
            step; step; rst_n = 1'b1; #1;
        end
    endtask

    task do_ack;
        begin ack = 1'b1; step; ack = 1'b0; end
    endtask

    // advance until ref_valid, at most n cycles
    task wait_valid;
        input integer n;
        integer k;
        begin
            k = 0;
            while (!valid && k < n) begin step; k = k + 1; end
        end
    endtask

    initial begin
        errors = 0; checks = 0; cyc = 0; ack = 0; sync = 0; can = 16'hFFFF; cmd_ok = 1;
        rst_n = 0;

        // ---- a: nothing is due before the first interval -------------------------
        do_reset;
        check("a: debt 0", debt, 0);
        check("a: not valid", valid, 0);
        check("a: pending all", pending, 16'hFFFF);
        for (i = 0; i < 15; i = i + 1) step;
        check("a: still debt 0 at 15", debt, 0);

        // ---- b: debt grows by one per 20 cycles ----------------------------------
        wait_valid(40);
        check("b: valid at first debt", valid, 1);
        check("b: debt 1", debt, 1);
        check("b: bank 0 first", bank, 0);
        check("b: not urgent", urgent, 0);
        t0 = cyc;
        i = 0;
        while (debt < 2 && i < 40) begin step; i = i + 1; end
        check("b: interval 20", cyc - t0, 20);
        i = 0;
        while (debt < 3 && i < 40) begin step; i = i + 1; end
        check("b: urgent at 3", urgent, 1);

        // ---- c: ack pays back one and marks the bank done ------------------------
        do_ack;
        check("c: debt 2", debt, 2);
        check("c: bank 0 done", pending[0], 0);
        check("c: tRREFD gate", valid, 0);          // 1 cycle after ack
        step;
        check("c: gate over, next bank", valid, 1);
        check("c: bank 1 next", bank, 1);

        // ---- d: choice follows bank readiness ------------------------------------
        can = 16'h0000; #1;
        check("d: none ready, not valid", valid, 0);
        can = (16'd1 << 9) | (16'd1 << 5); #1;
        check("d: lowest ready is 5", bank, 5);
        check("d: valid", valid, 1);
        do_ack;
        check("d: bank 5 done", pending[5], 0);
        step;
        check("d: then 9", bank, 9);
        can = 16'h0000; #1;
        check("d: nothing ready", valid, 0);
        check("d: not urgent, so no precharge request", need_pre, 0);

        // ---- e: urgent and nothing ready asks for a precharge --------------------
        i = 0;
        while (!urgent && i < 80) begin step; i = i + 1; end
        check("e: urgent", urgent, 1);
        check("e: need_pre", need_pre, 1);
        check("e: bank to close is lowest pending", bank, 1);
        can = 16'hFFFF; #1;
        check("e: need_pre clears", need_pre, 0);

        // ---- f: cmd_ok blocks ------------------------------------------------------
        cmd_ok = 1'b0; #1;
        check("f: cmd_ok low blocks", valid, 0);
        cmd_ok = 1'b1; #1;
        check("f: cmd_ok high allows", valid, 1);

        // ---- g: ack without valid is flagged -------------------------------------
        do_reset;
        check("g: no err yet", err_ack, 0);
        do_ack;
        check("g: err_ack", err_ack, 1);
        check("g: stray ack leaves pending alone", pending, 16'hFFFF);
        check("g: stray ack leaves debt alone", debt, 0);

        // ---- h: a full set of 16, then tRFCPB before the next set (dut2) ------------
        ack2 = 0; sync2 = 0;
        do_reset;
        for (i = 0; i < 60; i = i + 1) step;         // build up debt
        for (i = 0; i < 16; i = i + 1) begin
            while (!valid2) step;
            check("h: order", bank2, i);
            ack2 = 1'b1; step; ack2 = 1'b0;
        end
        check("h: set complete, pending refilled", pending2, 16'hFFFF);
        check("h: debt left", debt2 > 0, 1);
        // the last ack was one cycle ago; the gate opens tRFCPB cycles after it
        check("h: gate closed at +1", valid2, 0);
        step; step; step;
        check("h: gate closed at +4", valid2, 0);
        step;
        check("h: gate open at +5", valid2, 1);
        check("h: new set starts at bank 0", bank2, 0);

        // ---- i: sync restarts the set ----------------------------------------------
        do_reset;
        for (i = 0; i < 30; i = i + 1) step;
        wait_valid(5);
        do_ack;
        check("i: bank 0 done", pending[0], 0);
        sync = 1'b1; step; sync = 1'b0;
        check("i: sync refills pending", pending, 16'hFFFF);

        // ---- j: a missed deadline is flagged and debt saturates --------------------
        do_reset;
        for (i = 0; i < 120; i = i + 1) step;        // never acked
        check("j: debt saturates", debt, 4);
        check("j: err_overdue", err_overdue, 1);

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

    initial begin
        #2000000;
        $display("TIMEOUT");
        $display("FAIL");
        $finish;
    end

endmodule
