`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_h5gq2h24afr - controller configured for the SK hynix H5GQ2H24AFR
//                     (2 Gb, 64M x 32 GDDR5 SGRAM), datasheet Rev. 1.2, Nov. 2011
//
// A thin wrapper over gddr5_ctrl_top. It supplies:
//   * the device geometry: 16 banks, 13 row bits (A0-A12), 6 column bits in x32
//     mode or 7 in x16 mode (Table 6);
//   * every timing of the AC tables as a number of CK cycles, computed from the
//     clock period TCK_PS (in picoseconds) and the supply (1.5 V or 1.35 V);
//   * Address Bus Inversion limited to four address pins low (section 2.2).
//
// Timings in nanoseconds in the datasheet are rounded UP to whole cycles. The
// row-access values are the same for the 6.0, 5.0 and 4.0 Gbps grades (Tables 44),
// so the speed grade enters only through TCK_PS: 667 ps for 6.0 Gbps (CK 1.5 GHz),
// 800 ps for 5.0 Gbps, 1000 ps for 4.0 Gbps.
//
// WL and CL are the write and CAS latencies programmed in MR0 (WLmrs, CLmrs).
// The allowed values depend on the speed grade and on RDBI (datasheet page 43);
// the caller must choose a legal pair. They set tW2R, tW2PRE and tRTW.
//
// The device has no per-bank refresh: refresh is all-bank REFRESH only. With
// REFRESH_EN = 1 (the default) the core issues PRECHARGE ALL and REFRESH itself,
// using C_TREFI as the obligation interval and C_TRFC as the refresh time, and
// allows eight postponed refreshes. REFRESH_EN = 0 turns refresh off, for tests
// that check only the request traffic.
//
// With INIT_EN = 1 the power-up sequence of datasheet section 1.1 runs after
// init_start: RESET# low for 200 us, the 10 ns CKE# setup and hold, the 200 us wait,
// PRECHARGE ALL, the mode-register writes, and two REFRESH commands. The controller
// is held and refresh is paused until init_done. The mode-register table is passed in
// from the mode-register parameters below: MR3 (WCK termination) first, then MR0, MR2,
// MR4, MR5, MR6, MR7 and MR1 (which carries the PLL reset), see gddr5_h5gq2h24afr_mr.vh.
// INIT_CKE_AT_RESET selects the ADR/CMD termination.
// -----------------------------------------------------------------------------
module gddr5_h5gq2h24afr #(
    parameter TCK_PS         = 667,   // CK period in ps
    parameter VDD_135        = 0,     // 0: 1.5 V timings, 1: 1.35 V timings
    parameter X16            = 0,     // 0: x32 mode (6 column bits), 1: x16 mode (7)
    parameter WL             = 5,     // WLmrs
    parameter CL             = 17,    // CLmrs
    parameter BANK_GROUPS    = 4,     // 4 or 8 (MR3 A10/A11); ignored if BG_ENABLE = 0
    parameter BG_ENABLE      = 1,
    parameter FIFO_DEPTH     = 8,
    parameter MAP_MODE       = 1,
    parameter MAP_XOR        = 0,
    parameter AUTO_PRECHARGE = 0,
    parameter WMASK_EN       = 0,     // 1: h_wmask masks write bytes (WDM / WSM commands)
    parameter MASK_FORCE_WSM = 0,     // 1: every masked write is a WSM
    parameter ABI_MAX_LOW    = 4,
    parameter REFRESH_EN     = 1,     // all-bank refresh; the device requires it
    parameter INIT_EN        = 0,     // 1: run the power-up sequence after init_start
    parameter INIT_CKE_AT_RESET = 0,  // 0: ZQ/2 termination, 1: ZQ (Table 1)
    parameter INIT_WCK_WAIT  = 64,    // wait for stable WCK (not given in the datasheet)

    // Power-down and self-refresh (gddr5_power)
    parameter POWER_EN       = 0,     // 1: pd_req and sr_req drive CKE# (cke_n_in is then ignored)
    parameter PM_DUE_DEBT    = 2,     // refresh debt at which power-down ends
    parameter PM_TRAIN_EN    = 0,     // 1: wait for train_done after exit from self-refresh
    parameter PM_TRAIN_PD    = 0,     // 1: also after exit from power-down

    // WCK2CK training (gddr5_wck_train)
    parameter WCK_TRAIN_EN   = 0,     // 1: train on need_train and on a rising edge of train_req
    parameter WT_SETTLE      = 4,     // cycles after a delay step before sampling the phase
    parameter WT_CONFIRM     = 3,     // consecutive samples that must agree
    parameter WT_MAX_STEPS   = 64,
    parameter WT_BACKOFF     = 0,
    parameter WT_INV_FIX     = 1,
    parameter WT_TLK         = 60000, // PLL lock time in cycles: a placeholder, not from the datasheet

    // Mode-register settings written by the power-up sequence (see gddr5_h5gq2h24afr_mr.vh)
    parameter WR             = 0,     // write recovery in CK; 0: RU(tWR / tCK), at least 4
    parameter CRCWL          = 8,     // CRC write latency, 7 to 14 (grade dependent)
    parameter CRCRL          = 3,     // CRC read latency, 0 to 3 (grade and RDBI dependent)
    parameter CRC_EN         = 0,     // 1: WRITE and READ CRC on
    parameter PLL_ON         = 1,     // 1: PLL on (with PLL reset)
    parameter PLL_BW         = 0,     // MR5 PLL bandwidth code
    parameter WCK_PIN        = 0,     // MR6 A0: 0 phase detector inside the DRAM, 1 at the pins
    parameter RDBI           = 0,     // 1: read data bus inversion on
    parameter WDBI           = 0,     // 1: write data bus inversion on
    parameter ABI_ON         = 1,     // 1: address bus inversion on (the encoder's abi_enable must agree)
    parameter DATA_TERM      = 1,     // 0 off, 1 ZQ/2, 2 ZQ
    parameter WCK_TERM       = 1,     // 0 off, 1 ZQ/2, 2 ZQ
    parameter SR_INT         = 0,     // self-refresh interval: 0 32 ms, 1 16 ms, 2 8 ms
    parameter LOW_FREQ       = 0,     // MR7 low-frequency mode
    parameter AUTO_SYNC      = 0,     // MR7 WCK2CK auto synchronization
    parameter DATA_PREAMBLE  = 0      // MR7 data preamble
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        h_valid,
    output wire        h_ready,
    input  wire        h_write,
    input  wire [(X16 ? 24 : 23)-1:0] h_addr,
    input  wire [31:0] h_wmask,       // write mask, bit beat*4 + byte, 1 = inhibit (WMASK_EN = 1)

    input  wire        hold,
    input  wire        abi_enable,
    input  wire        cke_n_in,

    input  wire        init_start,
    output wire        init_done,
    output wire        reset_dev_n,

    input  wire        pd_req,
    input  wire        sr_req,
    input  wire        train_done,
    output wire        in_pd,
    output wire        in_sr,
    output wire        need_train,

    input  wire        train_req,
    input  wire        edc01_early,
    input  wire        edc23_early,
    output wire        wck_zero,
    output wire        wck01_step,
    output wire        wck01_inc,
    output wire        wck23_step,
    output wire        wck23_inc,
    output wire        wck_ok,
    output wire        wck_fail,

    output wire        cke_n,
    output wire        cs_n,
    output wire        ras_n,
    output wire        cas_n,
    output wire        we_n,
    output wire [8:0]  addr_ph1,
    output wire [8:0]  addr_ph2,
    output wire        abi_n_ph1,
    output wire        abi_n_ph2,

    output wire        cmd_valid,
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    output wire        busy,
    output wire        req_done,
    output wire [15:0] fifo_level,
    output wire [15:0] bank_idle,
    output wire        err_bank,
    output wire        err_timing,
    output wire        err_enc,
    output wire [4:0]  ref_debt,
    output wire        err_refresh,
    output wire        mask_busy      // a write-mask cycle is on the address bus this cycle
);

    // ---- AC values in picoseconds -------------------------------------------------
    localparam PS_TRC    = VDD_135 ? 48000  : 40000;
    localparam PS_TRAS   = VDD_135 ? 32000  : 28000;
    localparam PS_TRCDRD = VDD_135 ? 18000  : 14000;
    localparam PS_TRCDWR = VDD_135 ? 14000  : 10000;
    localparam PS_TRRD   = VDD_135 ? 7000   : 5500;    // tRRDS and tRRDL are equal
    localparam PS_TFAW   = VDD_135 ? 30000  : 23000;
    localparam PS_T32AW  = VDD_135 ? 245000 : 184000;
    localparam PS_TRP    = VDD_135 ? 16000  : 12000;
    localparam PS_TWR    = VDD_135 ? 16000  : 12000;
    localparam PS_TRFC   = VDD_135 ? 120000 : 65000;
    localparam PS_TWTR   = 5000;                         // tWTR = 1 tCK + 5 ns
    localparam PS_TPPD   = 1000;
    localparam PS_TREFI  = 1900000;                      // 16k rows: 1.9 us
    localparam PS_TRESET = 200000000;                    // RESET# low, and the wait after CKE# setup
    localparam PS_TATS   = 10000;                        // tATS = tATH
    localparam PS_TMRD   = 4000;

    // Round a time up to whole CK cycles.
    function integer cyc;
        input integer ps;
        begin
            cyc = (ps + TCK_PS - 1) / TCK_PS;
        end
    endfunction

    // ---- cycles ------------------------------------------------------------------------
    localparam C_TRC    = cyc(PS_TRC);
    localparam C_TRAS   = cyc(PS_TRAS);
    localparam C_TRCDRD = cyc(PS_TRCDRD);
    localparam C_TRCDWR = cyc(PS_TRCDWR);
    localparam C_TRP    = cyc(PS_TRP);
    localparam C_TRTP   = 2;                             // tRTPL = tRTPS = 2 tCK
    localparam C_TWR    = cyc(PS_TWR);
    localparam C_TRRD   = cyc(PS_TRRD);
    localparam C_TFAW   = cyc(PS_TFAW);
    localparam C_T32AW  = cyc(PS_T32AW);
    localparam C_TCCDS  = 2;
    localparam C_TCCDL  = 3;                             // as programmed in MR3
    localparam C_TPPD   = (cyc(PS_TPPD) < 1) ? 1 : cyc(PS_TPPD);
    localparam C_TWTR   = 1 + cyc(PS_TWTR);              // tWTRS = tWTRL
    localparam C_TW2R   = WL + 2 + C_TWTR;               // WRITE to READ: WL + BL/4 + tWTR
    localparam C_TW2PRE = WL + 2 + C_TWR;                // WRITE to PRECHARGE: WL + BL/4 + tWR
    localparam C_TRTW   = CL + 4 - WL;                   // CL + BL/4 + 2 - WL
    localparam C_TRFC   = cyc(PS_TRFC);
    localparam C_TREFI  = PS_TREFI / TCK_PS;             // average interval, rounded down
    localparam C_TRESET = cyc(PS_TRESET);
    localparam C_TATS   = cyc(PS_TATS);
    localparam C_TMRD   = cyc(PS_TMRD);

    // ---- mode registers written by the power-up sequence -----------------------------
    /* verilator lint_off UNUSEDSIGNAL */
    `include "gddr5_h5gq2h24afr_mr.vh"
    /* verilator lint_on UNUSEDSIGNAL */

    localparam MR_WR     = (WR != 0) ? WR : ((C_TWR < 4) ? 4 : C_TWR);
    localparam MR_ADR    = 0;                            // ADR/CMD termination: CKE# value at reset
    localparam [11:0] OP_MR0 = mr0(WL, CL, MR_WR);
    localparam [11:0] OP_MR1 = mr1(PLL_ON, ABI_ON, WDBI, RDBI, DATA_TERM, MR_ADR);
    localparam [11:0] OP_MR2 = mr2(0);
    localparam [11:0] OP_MR3 = mr3(BG_ENABLE, WCK_TERM, SR_INT);
    localparam [11:0] OP_MR4 = mr4(CRC_EN, CRCRL, CRCWL);
    localparam [11:0] OP_MR5 = mr5(PLL_BW);
    localparam [11:0] OP_MR6 = mr6(WCK_PIN);
    localparam [11:0] OP_MR7 = mr7(LOW_FREQ, AUTO_SYNC, DATA_PREAMBLE);

    // Group A (before the wait for stable WCK): the WCK termination, in MR3. Group B, in
    // any order: the rest, with MR1 last because it carries the PLL reset. Entry i is
    // bits [4i+3:4i] of the bank vector and [12i+11:12i] of the opcode vector.
    localparam N_MRS = 8;
    localparam [63:0]  MRS_BANKS = {32'd0, 4'd1, 4'd7, 4'd6, 4'd5, 4'd4, 4'd2, 4'd0, 4'd3};
    localparam [191:0] MRS_OPS   = {96'd0, OP_MR1, OP_MR7, OP_MR6, OP_MR5, OP_MR4, OP_MR2,
                                    OP_MR0, OP_MR3};

    // ---- power-down and self-refresh times (AC table, in cycles at the grade's clock) ----
    // 6.0 Gbps (tCK up to 700 ps): 16 for tCKE, tCKSRE, tCKSRX, tPD and 17 for tXPN.
    // 5.0 Gbps (up to 900 ps): 12 (13 at 1.35 V) and tXPN 13. 4.0 Gbps: 10, tPD 11 at 1.35 V.
    localparam GRADE6   = (TCK_PS <= 700);
    localparam GRADE5   = (TCK_PS > 700) && (TCK_PS <= 900);
    localparam C_TCKE   = GRADE6 ? 16 : GRADE5 ? (VDD_135 ? 13 : 12) : 10;
    localparam C_TPD    = GRADE6 ? 16 : GRADE5 ? 12 : (VDD_135 ? 11 : 10);
    localparam C_TXPN   = GRADE6 ? 17 : GRADE5 ? 13 : 10;
    localparam C_TDAL   = MR_WR + C_TRP;
    localparam C_TRDSRE = CL + 2;
    localparam C_TWRSRE = WL + 2 + 1 + ((C_TDAL > CRCWL + 2) ? C_TDAL : CRCWL + 2);

    // MR3 values for WCK2CK training, indexed by {WCK23 inverted, WCK01 inverted}.
    localparam [47:0] WT_ENTER = {mr3t(OP_MR3, 1, 1, 1), mr3t(OP_MR3, 1, 0, 1),
                                  mr3t(OP_MR3, 1, 1, 0), mr3t(OP_MR3, 1, 0, 0)};
    localparam [47:0] WT_EXIT  = {mr3t(OP_MR3, 0, 1, 1), mr3t(OP_MR3, 0, 0, 1),
                                  mr3t(OP_MR3, 0, 1, 0), mr3t(OP_MR3, 0, 0, 0)};

    localparam ROW_W = 13;
    localparam COL_W = X16 ? 7 : 6;

    gddr5_ctrl_top #(
        .FIFO_DEPTH(FIFO_DEPTH), .DEV_ROW_W(ROW_W), .DEV_COL_W(COL_W),
        .MAP_MODE(MAP_MODE), .MAP_XOR(MAP_XOR), .AUTO_PRECHARGE(AUTO_PRECHARGE),
        .WMASK_EN(WMASK_EN), .MASK_FORCE_WSM(MASK_FORCE_WSM),
        .TRCDRD(C_TRCDRD), .TRCDWR(C_TRCDWR), .TRAS(C_TRAS), .TRC(C_TRC),
        .TRP(C_TRP), .TRTP(C_TRTP), .TW2PRE(C_TW2PRE),
        .TRFCPB(C_TRFC),                       // bank refresh time (the core uses TRFC when REFRESH_EN = 1)
        .REFRESH_EN(REFRESH_EN), .TREFI(C_TREFI), .MAX_DEBT(8), .URGENT_DEBT(6), .TRFC(C_TRFC),
        .BG_ENABLE(BG_ENABLE), .GROUP_LSB((BANK_GROUPS == 8) ? 1 : 2),
        .TRRDS(C_TRRD), .TRRDL(C_TRRD), .TFAW(C_TFAW), .T32AW(C_T32AW),
        .TCCDS(C_TCCDS), .TCCDL(C_TCCDL), .TW2RS(C_TW2R), .TW2RL(C_TW2R),
        .TRTW(C_TRTW), .TPPD(C_TPPD),
        .HAS_A12A13(1), .ABI_MAX_LOW(ABI_MAX_LOW),
        .INIT_EN(INIT_EN), .INIT_T_RESET(C_TRESET), .INIT_T_ATS(C_TATS), .INIT_T_ATH(C_TATS),
        .INIT_T_PWR(C_TRESET), .INIT_CKE_AT_RESET(INIT_CKE_AT_RESET),
        .INIT_NOP_COUNT(2), .INIT_TMRD(C_TMRD), .INIT_WCK_WAIT(INIT_WCK_WAIT),
        .INIT_N_MRS(N_MRS), .INIT_N_MRS_A(1),
        .INIT_MRS_BANKS(MRS_BANKS), .INIT_MRS_OPS(MRS_OPS),
        .POWER_EN(POWER_EN), .PM_DUE_DEBT(PM_DUE_DEBT),
        .PM_TCKE(C_TCKE), .PM_TCKSRE(C_TCKE), .PM_TCKSRX(C_TCKE), .PM_TPD(C_TPD),
        .PM_TXPN(C_TXPN), .PM_TXSNRW(C_TRFC), .PM_TRDSRE(C_TRDSRE), .PM_TWRSRE(C_TWRSRE),
        .PM_TRAIN_EN(PM_TRAIN_EN), .PM_TRAIN_PD(PM_TRAIN_PD),
        .WCK_TRAIN_EN(WCK_TRAIN_EN), .WT_TMRD(C_TMRD), .WT_TLK(WT_TLK),
        .WT_SETTLE(WT_SETTLE), .WT_CONFIRM(WT_CONFIRM), .WT_MAX_STEPS(WT_MAX_STEPS),
        .WT_BACKOFF(WT_BACKOFF), .WT_PLL_ON(PLL_ON), .WT_INV_FIX(WT_INV_FIX),
        .WT_ENTER_OPS(WT_ENTER), .WT_EXIT_OPS(WT_EXIT), .WT_PLLRST_OP(OP_MR1)
    ) u_top (
        .clk(clk), .rst_n(rst_n),
        .h_valid(h_valid), .h_ready(h_ready), .h_write(h_write), .h_addr(h_addr), .h_wmask(h_wmask),
        .hold(hold), .abi_enable(abi_enable), .cke_n_in(cke_n_in),
        .init_start(init_start), .init_done(init_done), .reset_dev_n(reset_dev_n),
        .pd_req(pd_req), .sr_req(sr_req), .train_done(train_done),
        .in_pd(in_pd), .in_sr(in_sr), .need_train(need_train),
        .train_req(train_req), .edc01_early(edc01_early), .edc23_early(edc23_early),
        .wck_zero(wck_zero), .wck01_step(wck01_step), .wck01_inc(wck01_inc),
        .wck23_step(wck23_step), .wck23_inc(wck23_inc), .wck_ok(wck_ok), .wck_fail(wck_fail),
        .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .addr_ph1(addr_ph1), .addr_ph2(addr_ph2),
        .abi_n_ph1(abi_n_ph1), .abi_n_ph2(abi_n_ph2),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr),
        .busy(busy), .req_done(req_done), .fifo_level(fifo_level),
        .bank_idle(bank_idle),
        .err_bank(err_bank), .err_timing(err_timing), .err_enc(err_enc),
        .ref_debt(ref_debt), .err_refresh(err_refresh), .mask_busy(mask_busy));

endmodule
