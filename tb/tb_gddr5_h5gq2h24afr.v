`timescale 1ns/1ps
// Self-checking testbench for gddr5_h5gq2h24afr.
//
// The expected cycle counts were worked out by hand from the datasheet AC tables
// (Rev. 1.2, Tables 44, rounded up to whole CK cycles) and are written here as
// plain numbers. For four configurations the testbench checks (a) the values
// the wrapper computes and (b) that each reaches the module that uses it.
//   cfg0: 6.0 Gbps, tCK 667 ps, 1.5 V, WL 5, CL 17, x32, 4 bank groups
//   cfg1: 5.0 Gbps, tCK 800 ps, 1.5 V, WL 5, CL 16, x32, bank groups off
//   cfg2: 4.0 Gbps, tCK 1000 ps, 1.35 V, WL 4, CL 15, x32, 4 bank groups
//   cfg3: 5.0 Gbps, tCK 800 ps, 1.35 V, WL 5, CL 16, x16, 8 bank groups
module tb_gddr5_h5gq2h24afr;

    reg clk;
    reg rst_n;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // d0
    wire [22:0] a_d0 = 23'd0;
    wire        cke_d0, cs_d0, ras_d0, cas_d0, we_d0, ab1_d0, ab2_d0;
    wire        cv_d0, bz_d0, rd_d0, e1_d0, e2_d0, e3_d0, hr_d0;
    wire [8:0]  p1_d0, p2_d0;
    wire [4:0]  c_d0;
    wire [3:0]  cb_d0;
    wire [13:0] ca_d0;
    wire [15:0] fl_d0, bi_d0;
    wire [4:0]  rdbt_d0;
    wire        erf_d0;
    gddr5_h5gq2h24afr #(.TCK_PS(667), .VDD_135(0), .WL(5), .CL(17), .X16(0),
                        .BG_ENABLE(1), .BANK_GROUPS(4)) d0 (
        .clk(clk), .rst_n(rst_n), .h_valid(1'b0), .h_ready(hr_d0), .h_write(1'b0),
        .h_addr(a_d0), .hold(1'b0), .abi_enable(1'b0), .cke_n_in(1'b0), .init_start(1'b0), .init_done(), .reset_dev_n(), .pd_req(1'b0), .sr_req(1'b0), .train_done(1'b0), .in_pd(), .in_sr(), .need_train(), .train_req(1'b0), .edc01_early(1'b1), .edc23_early(1'b1), .wck_zero(), .wck01_step(), .wck01_inc(), .wck23_step(), .wck23_inc(), .wck_ok(), .wck_fail(),
        .cke_n(cke_d0), .cs_n(cs_d0), .ras_n(ras_d0), .cas_n(cas_d0), .we_n(we_d0),
        .addr_ph1(p1_d0), .addr_ph2(p2_d0), .abi_n_ph1(ab1_d0), .abi_n_ph2(ab2_d0),
        .cmd_valid(cv_d0), .cmd(c_d0), .cmd_bank(cb_d0), .cmd_addr(ca_d0),
        .busy(bz_d0), .req_done(rd_d0), .fifo_level(fl_d0), .bank_idle(bi_d0),
        .err_bank(e1_d0), .err_timing(e2_d0), .err_enc(e3_d0),
        .ref_debt(rdbt_d0), .err_refresh(erf_d0));

    // d1
    wire [22:0] a_d1 = 23'd0;
    wire        cke_d1, cs_d1, ras_d1, cas_d1, we_d1, ab1_d1, ab2_d1;
    wire        cv_d1, bz_d1, rd_d1, e1_d1, e2_d1, e3_d1, hr_d1;
    wire [8:0]  p1_d1, p2_d1;
    wire [4:0]  c_d1;
    wire [3:0]  cb_d1;
    wire [13:0] ca_d1;
    wire [15:0] fl_d1, bi_d1;
    wire [4:0]  rdbt_d1;
    wire        erf_d1;
    gddr5_h5gq2h24afr #(.TCK_PS(800), .VDD_135(0), .WL(5), .CL(16), .X16(0),
                        .BG_ENABLE(0), .BANK_GROUPS(4)) d1 (
        .clk(clk), .rst_n(rst_n), .h_valid(1'b0), .h_ready(hr_d1), .h_write(1'b0),
        .h_addr(a_d1), .hold(1'b0), .abi_enable(1'b0), .cke_n_in(1'b0), .init_start(1'b0), .init_done(), .reset_dev_n(), .pd_req(1'b0), .sr_req(1'b0), .train_done(1'b0), .in_pd(), .in_sr(), .need_train(), .train_req(1'b0), .edc01_early(1'b1), .edc23_early(1'b1), .wck_zero(), .wck01_step(), .wck01_inc(), .wck23_step(), .wck23_inc(), .wck_ok(), .wck_fail(),
        .cke_n(cke_d1), .cs_n(cs_d1), .ras_n(ras_d1), .cas_n(cas_d1), .we_n(we_d1),
        .addr_ph1(p1_d1), .addr_ph2(p2_d1), .abi_n_ph1(ab1_d1), .abi_n_ph2(ab2_d1),
        .cmd_valid(cv_d1), .cmd(c_d1), .cmd_bank(cb_d1), .cmd_addr(ca_d1),
        .busy(bz_d1), .req_done(rd_d1), .fifo_level(fl_d1), .bank_idle(bi_d1),
        .err_bank(e1_d1), .err_timing(e2_d1), .err_enc(e3_d1),
        .ref_debt(rdbt_d1), .err_refresh(erf_d1));

    // d2
    wire [22:0] a_d2 = 23'd0;
    wire        cke_d2, cs_d2, ras_d2, cas_d2, we_d2, ab1_d2, ab2_d2;
    wire        cv_d2, bz_d2, rd_d2, e1_d2, e2_d2, e3_d2, hr_d2;
    wire [8:0]  p1_d2, p2_d2;
    wire [4:0]  c_d2;
    wire [3:0]  cb_d2;
    wire [13:0] ca_d2;
    wire [15:0] fl_d2, bi_d2;
    wire [4:0]  rdbt_d2;
    wire        erf_d2;
    gddr5_h5gq2h24afr #(.TCK_PS(1000), .VDD_135(1), .WL(4), .CL(15), .X16(0),
                        .BG_ENABLE(1), .BANK_GROUPS(4)) d2 (
        .clk(clk), .rst_n(rst_n), .h_valid(1'b0), .h_ready(hr_d2), .h_write(1'b0),
        .h_addr(a_d2), .hold(1'b0), .abi_enable(1'b0), .cke_n_in(1'b0), .init_start(1'b0), .init_done(), .reset_dev_n(), .pd_req(1'b0), .sr_req(1'b0), .train_done(1'b0), .in_pd(), .in_sr(), .need_train(), .train_req(1'b0), .edc01_early(1'b1), .edc23_early(1'b1), .wck_zero(), .wck01_step(), .wck01_inc(), .wck23_step(), .wck23_inc(), .wck_ok(), .wck_fail(),
        .cke_n(cke_d2), .cs_n(cs_d2), .ras_n(ras_d2), .cas_n(cas_d2), .we_n(we_d2),
        .addr_ph1(p1_d2), .addr_ph2(p2_d2), .abi_n_ph1(ab1_d2), .abi_n_ph2(ab2_d2),
        .cmd_valid(cv_d2), .cmd(c_d2), .cmd_bank(cb_d2), .cmd_addr(ca_d2),
        .busy(bz_d2), .req_done(rd_d2), .fifo_level(fl_d2), .bank_idle(bi_d2),
        .err_bank(e1_d2), .err_timing(e2_d2), .err_enc(e3_d2),
        .ref_debt(rdbt_d2), .err_refresh(erf_d2));

    // d3
    wire [23:0] a_d3 = 24'd0;
    wire        cke_d3, cs_d3, ras_d3, cas_d3, we_d3, ab1_d3, ab2_d3;
    wire        cv_d3, bz_d3, rd_d3, e1_d3, e2_d3, e3_d3, hr_d3;
    wire [8:0]  p1_d3, p2_d3;
    wire [4:0]  c_d3;
    wire [3:0]  cb_d3;
    wire [13:0] ca_d3;
    wire [15:0] fl_d3, bi_d3;
    wire [4:0]  rdbt_d3;
    wire        erf_d3;
    gddr5_h5gq2h24afr #(.TCK_PS(800), .VDD_135(1), .WL(5), .CL(16), .X16(1),
                        .BG_ENABLE(1), .BANK_GROUPS(8)) d3 (
        .clk(clk), .rst_n(rst_n), .h_valid(1'b0), .h_ready(hr_d3), .h_write(1'b0),
        .h_addr(a_d3), .hold(1'b0), .abi_enable(1'b0), .cke_n_in(1'b0), .init_start(1'b0), .init_done(), .reset_dev_n(), .pd_req(1'b0), .sr_req(1'b0), .train_done(1'b0), .in_pd(), .in_sr(), .need_train(), .train_req(1'b0), .edc01_early(1'b1), .edc23_early(1'b1), .wck_zero(), .wck01_step(), .wck01_inc(), .wck23_step(), .wck23_inc(), .wck_ok(), .wck_fail(),
        .cke_n(cke_d3), .cs_n(cs_d3), .ras_n(ras_d3), .cas_n(cas_d3), .we_n(we_d3),
        .addr_ph1(p1_d3), .addr_ph2(p2_d3), .abi_n_ph1(ab1_d3), .abi_n_ph2(ab2_d3),
        .cmd_valid(cv_d3), .cmd(c_d3), .cmd_bank(cb_d3), .cmd_addr(ca_d3),
        .busy(bz_d3), .req_done(rd_d3), .fifo_level(fl_d3), .bank_idle(bi_d3),
        .err_bank(e1_d3), .err_timing(e2_d3), .err_enc(e3_d3),
        .ref_debt(rdbt_d3), .err_refresh(erf_d3));

    integer errors;
    integer checks;

    task check;
        input [255:0] name;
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

    // Expected values, in order:
    // trc tras trcdrd trcdwr trp trtp trrd tfaw t32aw tccds tccdl tppd tw2r tw2pre trtw trfc trefi
    `define CHECK_ALL(I, E_TRC, E_TRAS, E_TRCDRD, E_TRCDWR, E_TRP, E_TRTP, E_TRRD, E_TFAW, E_T32AW, E_TCCDS, E_TCCDL, E_TPPD, E_TW2R, E_TW2PRE, E_TRTW, E_TRFC, E_TREFI) \
        check("C_TRC", I.C_TRC, E_TRC);         check("C_TRAS", I.C_TRAS, E_TRAS); \
        check("C_TRCDRD", I.C_TRCDRD, E_TRCDRD); check("C_TRCDWR", I.C_TRCDWR, E_TRCDWR); \
        check("C_TRP", I.C_TRP, E_TRP);         check("C_TRTP", I.C_TRTP, E_TRTP); \
        check("C_TRRD", I.C_TRRD, E_TRRD);      check("C_TFAW", I.C_TFAW, E_TFAW); \
        check("C_T32AW", I.C_T32AW, E_T32AW);   check("C_TCCDS", I.C_TCCDS, E_TCCDS); \
        check("C_TCCDL", I.C_TCCDL, E_TCCDL);   check("C_TPPD", I.C_TPPD, E_TPPD); \
        check("C_TW2R", I.C_TW2R, E_TW2R);      check("C_TW2PRE", I.C_TW2PRE, E_TW2PRE); \
        check("C_TRTW", I.C_TRTW, E_TRTW);      check("C_TRFC", I.C_TRFC, E_TRFC); \
        check("C_TREFI", I.C_TREFI, E_TREFI); \
        check("bank TRC", I.u_top.u_core.g_bank[0].u_bank.TRC, E_TRC); \
        check("bank TRAS", I.u_top.u_core.g_bank[0].u_bank.TRAS, E_TRAS); \
        check("bank TRCDRD", I.u_top.u_core.g_bank[15].u_bank.TRCDRD, E_TRCDRD); \
        check("bank TRCDWR", I.u_top.u_core.g_bank[15].u_bank.TRCDWR, E_TRCDWR); \
        check("bank TRP", I.u_top.u_core.g_bank[7].u_bank.TRP, E_TRP); \
        check("bank TRTP", I.u_top.u_core.g_bank[7].u_bank.TRTP, E_TRTP); \
        check("bank TW2PRE", I.u_top.u_core.g_bank[3].u_bank.TW2PRE, E_TW2PRE); \
        check("tim TRRDS", I.u_top.u_core.u_timing.TRRDS, E_TRRD); \
        check("tim TRRDL", I.u_top.u_core.u_timing.TRRDL, E_TRRD); \
        check("tim TFAW", I.u_top.u_core.u_timing.TFAW, E_TFAW); \
        check("tim T32AW", I.u_top.u_core.u_timing.T32AW, E_T32AW); \
        check("tim TCCDS", I.u_top.u_core.u_timing.TCCDS, E_TCCDS); \
        check("tim TCCDL", I.u_top.u_core.u_timing.TCCDL, E_TCCDL); \
        check("tim TW2RS", I.u_top.u_core.u_timing.TW2RS, E_TW2R); \
        check("tim TW2RL", I.u_top.u_core.u_timing.TW2RL, E_TW2R); \
        check("tim TRTW", I.u_top.u_core.u_timing.TRTW, E_TRTW); \
        check("tim TPPD", I.u_top.u_core.u_timing.TPPD, E_TPPD); \
        check("ref TREFI", I.u_top.u_core.g_ref.u_ref.TREFI, E_TREFI); \
        check("ref TRFC", I.u_top.u_core.g_ref.u_ref.TRFC, E_TRFC); \
        check("ref TRP", I.u_top.u_core.g_ref.u_ref.TRP, E_TRP); \
        check("ref MAX_DEBT", I.u_top.u_core.g_ref.u_ref.MAX_DEBT, 8); \
        check("ref URGENT_DEBT", I.u_top.u_core.g_ref.u_ref.URGENT_DEBT, 6); \
        check("bank TRFCPB", I.u_top.u_core.g_bank[5].u_bank.TRFCPB, E_TRFC);

    initial begin
        errors = 0; checks = 0; rst_n = 1'b0;
        repeat (3) @(posedge clk);
        rst_n = 1'b1; #1;

        `CHECK_ALL(d0, 60, 42, 21, 15, 18, 2, 9, 35, 276, 2, 3, 2, 16, 25, 16,  98, 2848)
        `CHECK_ALL(d1, 50, 35, 18, 13, 15, 2, 7, 29, 230, 2, 3, 2, 15, 22, 15,  82, 2375)
        `CHECK_ALL(d2, 48, 32, 18, 14, 16, 2, 7, 30, 245, 2, 3, 1, 12, 22, 15, 120, 1900)
        `CHECK_ALL(d3, 60, 40, 23, 18, 20, 2, 9, 38, 307, 2, 3, 2, 15, 27, 15, 150, 2375)

        check("d0 debt at reset", rdbt_d0, 0);
        check("d3 debt at reset", rdbt_d3, 0);
        check("d3 no refresh error", erf_d3, 0);

        // Geometry, bank groups, ABI limit.
        check("d0 row bits", d0.u_top.u_map.ROW_W, 13);
        check("d0 col bits", d0.u_top.u_map.COL_W, 6);
        check("d3 col bits (x16)", d3.u_top.u_map.COL_W, 7);
        check("d0 group lsb", d0.u_top.u_core.u_timing.GROUP_LSB, 2);
        check("d3 group lsb (8 groups)", d3.u_top.u_core.u_timing.GROUP_LSB, 1);
        check("d0 bank groups on", d0.u_top.u_core.u_timing.BG_ENABLE, 1);
        check("d1 bank groups off", d1.u_top.u_core.u_timing.BG_ENABLE, 0);
        check("d0 abi limit", d0.u_top.u_core.u_enc.ABI_MAX_LOW, 4);

        // Reset state: all banks idle, no flags.
        check("d0 banks idle", bi_d0, 16'hFFFF);
        check("d0 no errors", e1_d0 | e2_d0 | e3_d0 | erf_d0, 0);

        $display("%0d checks, %0d errors", checks, errors);
        if (errors == 0) $display("PASS");
        else             $display("FAIL");
        $finish;
    end

endmodule
