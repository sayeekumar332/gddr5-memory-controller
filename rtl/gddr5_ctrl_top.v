`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_ctrl_top - host request interface in front of gddr5_ctrl_core
//
//   host (valid/ready, write, flat address)
//        -> gddr5_addr_map -> gddr5_req_fifo -> gddr5_ctrl_core -> pins
//
// The address is mapped to (bank, row, column) before it enters the FIFO, so
// the FIFO holds decoded requests of {write, bank, row, col}. The core takes
// them in order. Same-address ordering is therefore preserved.
//
// Not included yet (later steps): refresh, initialization and mode registers,
// training, data paths, PHY. All timing parameters are forwarded to the core.
// -----------------------------------------------------------------------------
module gddr5_ctrl_top #(
    parameter FIFO_DEPTH = 8,
    // Device geometry. The core's request port is 14 row and 7 column bits wide;
    // a device with fewer bits has its row and column zero-extended.
    parameter DEV_ROW_W  = 14,
    parameter DEV_COL_W  = 7,
    parameter MAP_MODE   = 1,
    parameter MAP_XOR    = 0,
    parameter AUTO_PRECHARGE = 0,
    // write masks (see gddr5_sched): 1 adds the h_wmask port to the request FIFO and lets the
    // scheduler issue WDM and WSM; 0 leaves every write a WOM and h_wmask is ignored
    parameter WMASK_EN       = 0,
    parameter MASK_FORCE_WSM = 0,
    // gddr5_bank_fsm
    parameter TRCDRD = 12,
    parameter TRCDWR = 8,
    parameter TRAS   = 28,
    parameter TRC    = 40,
    parameter TRP    = 12,
    parameter TRTP   = 2,
    parameter TW2PRE = 16,
    parameter TRFCPB = 60,
    // all-bank refresh (see gddr5_ctrl_core)
    parameter REFRESH_EN  = 0,
    parameter TREFI       = 2848,
    parameter MAX_DEBT    = 8,
    parameter URGENT_DEBT = 6,
    parameter TRFC        = 98,
    // gddr5_timing
    parameter BG_ENABLE = 1,
    parameter GROUP_LSB = 2,
    parameter TRRDS  = 5,
    parameter TRRDL  = 7,
    parameter TFAW   = 23,
    parameter T32AW  = 184,
    parameter TCCDS  = 2,
    parameter TCCDL  = 4,
    parameter TW2RS  = 12,
    parameter TW2RL  = 14,
    parameter TRTW   = 14,
    parameter TPPD   = 2,
    // gddr5_cmd_enc
    parameter HAS_A12A13 = 1,
    parameter ABI_MAX_LOW = 5,

    // power-up sequencer (gddr5_init); TRP and TRFC above are reused
    parameter INIT_EN           = 0,
    parameter INIT_T_RESET      = 300000,
    parameter INIT_T_ATS        = 15,
    parameter INIT_T_ATH        = 15,
    parameter INIT_T_PWR        = 300000,
    parameter INIT_CKE_AT_RESET = 0,
    parameter INIT_NOP_COUNT    = 2,
    parameter INIT_TMRD         = 6,
    parameter INIT_WCK_WAIT     = 64,
    parameter INIT_N_MRS        = 0,
    parameter INIT_N_MRS_A      = 0,
    parameter [63:0]  INIT_MRS_BANKS = 64'd0,
    parameter [191:0] INIT_MRS_OPS   = 192'd0,

    // power-down and self-refresh manager (gddr5_power); TRFC is reused
    parameter POWER_EN    = 0,
    parameter PM_DUE_DEBT = 2,      // refresh debt at which power-down ends
    parameter PM_TCKE     = 16,
    parameter PM_TCKSRE   = 16,
    parameter PM_TCKSRX   = 16,
    parameter PM_TPD      = 16,
    parameter PM_TXPN     = 17,
    parameter PM_TXSNRW   = 98,
    parameter PM_TRDSRE   = 19,
    parameter PM_TWRSRE   = 44,
    parameter PM_TRAIN_EN = 0,
    parameter PM_TRAIN_PD = 0,

    // WCK2CK training sequencer (gddr5_wck_train)
    parameter WCK_TRAIN_EN  = 0,
    parameter WT_TMRD       = 6,
    parameter WT_TLK        = 60000,
    parameter WT_SETTLE     = 4,
    parameter WT_CONFIRM    = 3,
    parameter WT_MAX_STEPS  = 64,
    parameter WT_BACKOFF    = 0,
    parameter WT_PLL_ON     = 0,
    parameter WT_INV_FIX    = 1,
    parameter [47:0] WT_ENTER_OPS = 48'd0,
    parameter [47:0] WT_EXIT_OPS  = 48'd0,
    parameter [11:0] WT_PLLRST_OP = 12'd0
) (
    input  wire        clk,
    input  wire        rst_n,

    // Host request (valid/ready). h_addr is one burst per address unit.
    input  wire        h_valid,
    output wire        h_ready,
    input  wire        h_write,
    input  wire [DEV_ROW_W+DEV_COL_W+3:0] h_addr,
    input  wire [31:0] h_wmask,     // write mask, bit beat*4 + byte, 1 = inhibit; with h_valid (WMASK_EN = 1)

    // Another sequencer owns the command bus.
    input  wire        hold,

    // Encoder controls.
    input  wire        abi_enable,
    input  wire        cke_n_in,

    // power-up sequence (used when INIT_EN = 1)
    input  wire        init_start,
    output wire        init_done,
    output wire        reset_dev_n,

    // low-power requests (used when POWER_EN = 1; cke_n_in is then ignored)
    input  wire        pd_req,
    input  wire        sr_req,
    input  wire        train_done,
    output wire        in_pd,
    output wire        in_sr,
    output wire        need_train,

    // WCK2CK training (used when WCK_TRAIN_EN = 1; train_done is then ignored)
    input  wire        train_req,       // rising edge: train now
    input  wire        edc01_early,     // decoded phase detectors: 1 early, 0 late
    input  wire        edc23_early,
    output wire        wck_zero,
    output wire        wck01_step,
    output wire        wck01_inc,
    output wire        wck23_step,
    output wire        wck23_inc,
    output wire        wck_ok,
    output wire        wck_fail,

    // Device pins.
    output wire        cke_n,
    output wire        cs_n,
    output wire        ras_n,
    output wire        cas_n,
    output wire        we_n,
    output wire [8:0]  addr_ph1,
    output wire [8:0]  addr_ph2,
    output wire        abi_n_ph1,
    output wire        abi_n_ph2,

    // Observation of the issued command, before encoding.
    output wire        cmd_valid,
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    // Status.
    output wire        busy,          // a request is queued or being worked on
    output wire        req_done,      // a column command issues this cycle
    output wire [15:0] fifo_level,
    output wire [15:0] bank_idle,
    output wire        err_bank,
    output wire        err_timing,
    output wire        err_enc,
    output wire [4:0]  ref_debt,
    output wire        err_refresh,
    output wire        mask_busy      // a write-mask cycle is on the address bus this cycle
);

    // ---- address map ----------------------------------------------------------
    wire [3:0]           m_bank;
    wire [DEV_ROW_W-1:0] m_row;
    wire [DEV_COL_W-1:0] m_col;

    gddr5_addr_map #(.MODE(MAP_MODE), .XOR_BANK(MAP_XOR),
                     .ROW_W(DEV_ROW_W), .COL_W(DEV_COL_W)) u_map (
        .addr(h_addr), .bank(m_bank), .row(m_row), .col(m_col));

    wire [13:0] m_row14 = {{(14-DEV_ROW_W){1'b0}}, m_row};
    wire [6:0]  m_col7  = {{(7-DEV_COL_W){1'b0}}, m_col};

    // ---- request FIFO: {mask (WMASK_EN), write, bank, row, col} ----------------------
    localparam FW = (WMASK_EN != 0) ? 58 : 26;
    wire        f_valid;
    wire        f_ready;
    wire [FW-1:0] f_data;
    wire        f_in_ready;
    wire [FW-1:0] f_in;
    generate
        if (WMASK_EN != 0) begin : g_fin
            assign f_in = {h_wmask, h_write, m_bank, m_row14, m_col7};
        end else begin : g_fin0
            assign f_in = {h_write, m_bank, m_row14, m_col7};
            wire unused_wmask = |h_wmask;
        end
    endgenerate

    gddr5_req_fifo #(.WIDTH(FW), .DEPTH(FIFO_DEPTH)) u_fifo (
        .clk(clk), .rst_n(rst_n),
        .in_valid(h_valid), .in_ready(f_in_ready),
        .in_data(f_in),
        .out_valid(f_valid), .out_ready(f_ready), .out_data(f_data),
        .level(fifo_level));

    assign h_ready = f_in_ready;

    // ---- core -----------------------------------------------------------------
    wire c_busy;
    wire c_all_idle;

    // ---- power-up sequencer ----------------------------------------------------
    wire        i_valid, i_cke_n, i_busy, i_done;
    wire [4:0]  i_cmd;
    wire [3:0]  i_bank;
    wire [13:0] i_addr;
    wire        i_rst_n;

    generate
        if (INIT_EN != 0) begin : g_init
            gddr5_init #(
                .T_RESET(INIT_T_RESET), .T_ATS(INIT_T_ATS), .T_ATH(INIT_T_ATH),
                .T_PWR(INIT_T_PWR), .CKE_AT_RESET(INIT_CKE_AT_RESET),
                .NOP_COUNT(INIT_NOP_COUNT), .TRP(TRP), .TMRD(INIT_TMRD),
                .WCK_WAIT(INIT_WCK_WAIT), .TRFC(TRFC),
                .N_MRS(INIT_N_MRS), .N_MRS_A(INIT_N_MRS_A),
                .MRS_BANKS(INIT_MRS_BANKS), .MRS_OPS(INIT_MRS_OPS)
            ) u_init (
                .clk(clk), .rst_n(rst_n), .start(init_start),
                .reset_dev_n(i_rst_n), .cke_n(i_cke_n),
                .cmd_valid(i_valid), .cmd(i_cmd), .cmd_bank(i_bank), .cmd_addr(i_addr),
                .busy(i_busy), .done(i_done));
        end else begin : g_noinit
            wire start_unused = init_start;
            assign i_valid = 1'b0;
            assign i_cke_n = 1'b0;
            assign i_cmd   = 5'd0;
            assign i_bank  = 4'd0;
            assign i_addr  = 14'd0;
            assign i_busy  = 1'b0;
            assign i_done  = 1'b1;
            assign i_rst_n = 1'b1;
        end
    endgenerate

    assign init_done   = i_done;
    assign reset_dev_n = i_rst_n;

    // Until the sequence is done refresh is paused and the sequencer's commands go out
    // through the external command port. The sequencer drives a command (NOP while it
    // waits) in every cycle until it is done, which already silences the scheduler, so
    // no extra hold is needed.
    // ---- power-down / self-refresh manager -------------------------------------
    wire        p_cke_n, p_valid, p_drain, p_hold, p_sync, p_busy;
    wire [4:0]  p_cmd;
    wire        t_valid, t_busy, t_active, t_done, t_inv01, t_inv23;
    wire [4:0]  t_cmd;
    wire [3:0]  t_bank;
    wire [13:0] t_addr;
    wire        w_done = (WCK_TRAIN_EN != 0) ? t_done : train_done;
    wire        ref_due = (ref_debt >= PM_DUE_DEBT[4:0]);

    generate
        if (POWER_EN != 0) begin : g_power
            gddr5_power #(
                .TCKE(PM_TCKE), .TCKSRE(PM_TCKSRE), .TCKSRX(PM_TCKSRX), .TPD(PM_TPD),
                .TXPN(PM_TXPN), .TXSNRW(PM_TXSNRW), .TRFC(TRFC),
                .TRDSRE(PM_TRDSRE), .TWRSRE(PM_TWRSRE),
                .TRAIN_EN(PM_TRAIN_EN), .TRAIN_PD(PM_TRAIN_PD)
            ) u_power (
                .clk(clk), .rst_n(rst_n), .en(i_done),
                .req_pd(pd_req && !t_busy), .req_sr(sr_req && !t_busy), .ref_due(ref_due),
                .train_done(w_done),
                .all_idle(c_all_idle), .obs_valid(cmd_valid), .obs_cmd(cmd),
                .cke_n(p_cke_n), .pm_valid(p_valid), .pm_cmd(p_cmd),
                .drain(p_drain), .hold(p_hold), .ref_sync(p_sync),
                .in_pd(in_pd), .in_sr(in_sr), .need_train(need_train), .busy(p_busy));
        end else begin : g_nopower
            wire unused_req = pd_req | sr_req | train_done | ref_due | c_all_idle | w_done;
            assign p_cke_n    = 1'b0;
            assign p_valid    = 1'b0;
            assign p_cmd      = 5'd0;
            assign p_drain    = 1'b0;
            assign p_hold     = 1'b0;
            assign p_sync     = 1'b0;
            assign p_busy     = 1'b0;
            assign in_pd      = 1'b0;
            assign in_sr      = 1'b0;
            assign need_train = 1'b0;
        end
    endgenerate

    // ---- WCK2CK training ---------------------------------------------------------
    // Starts on need_train (power manager, after a self-refresh exit) or a rising edge of
    // train_req, once init is done. While it waits the scheduler is drained (PREALL, refresh
    // continue); once the banks are idle it holds scheduler and refresh for the whole run, and
    // the power manager gets no requests.
    generate
        if (WCK_TRAIN_EN != 0) begin : g_train
            gddr5_wck_train #(
                .TMRD(WT_TMRD), .TLK(WT_TLK), .SETTLE(WT_SETTLE), .CONFIRM(WT_CONFIRM),
                .MAX_STEPS(WT_MAX_STEPS), .BACKOFF(WT_BACKOFF), .PLL_ON(WT_PLL_ON),
                .INV_FIX(WT_INV_FIX), .ENTER_OPS(WT_ENTER_OPS), .EXIT_OPS(WT_EXIT_OPS),
                .PLLRST_OP(WT_PLLRST_OP)
            ) u_train (
                .clk(clk), .rst_n(rst_n),
                .start((need_train || train_req) && i_done),
                .all_idle(c_all_idle && (!p_busy || need_train)),
                .edc01_early(edc01_early), .edc23_early(edc23_early),
                .cmd_valid(t_valid), .cmd(t_cmd), .cmd_bank(t_bank), .cmd_addr(t_addr),
                .wck_zero(wck_zero), .wck01_step(wck01_step), .wck01_inc(wck01_inc),
                .wck23_step(wck23_step), .wck23_inc(wck23_inc),
                .busy(t_busy), .active(t_active), .done(t_done), .ok(wck_ok), .fail(wck_fail),
                .inv01(t_inv01), .inv23(t_inv23));
        end else begin : g_notrain
            wire unused_t = train_req | edc01_early | edc23_early | t_inv01 | t_inv23;
            assign t_valid    = 1'b0;
            assign t_cmd      = 5'd0;
            assign t_bank     = 4'd0;
            assign t_addr     = 14'd0;
            assign t_busy     = 1'b0;
            assign t_active   = 1'b0;
            assign t_done     = 1'b0;
            assign t_inv01    = 1'b0;
            assign t_inv23    = 1'b0;
            assign wck_zero   = 1'b0;
            assign wck01_step = 1'b0;
            assign wck01_inc  = 1'b0;
            assign wck23_step = 1'b0;
            assign wck23_inc  = 1'b0;
            assign wck_ok     = 1'b0;
            assign wck_fail   = 1'b0;
        end
    endgenerate

    // CKE#: the sequencer's until it is done, then the power manager's (POWER_EN) or the host's.
    wire c_cke_n = !i_done ? i_cke_n : ((POWER_EN != 0) ? p_cke_n : cke_n_in);

    // External commands: the init sequencer's, the power manager's, the trainer's (never
    // two at once: training waits for the power manager and holds back its requests).
    wire        x_valid = i_valid || p_valid || t_valid;
    wire [4:0]  x_cmd   = i_valid ? i_cmd : (p_valid ? p_cmd : t_cmd);
    wire [3:0]  x_bank  = t_valid ? t_bank : i_bank;
    wire [13:0] x_addr  = t_valid ? t_addr : i_addr;

    // The mask sits above the 26 request bits; a wider vector keeps the select legal when the
    // FIFO is only 26 bits wide (WMASK_EN = 0).
    wire [57:0] f_wide  = {{(58-FW){1'b0}}, f_data};
    wire [31:0] f_wmask = (WMASK_EN != 0) ? f_wide[57:26] : 32'd0;
    wire        unused_wide = |f_wide[25:0];

    gddr5_ctrl_core #(
        .AUTO_PRECHARGE(AUTO_PRECHARGE), .WMASK_EN(WMASK_EN), .MASK_FORCE_WSM(MASK_FORCE_WSM),
        .TRCDRD(TRCDRD), .TRCDWR(TRCDWR), .TRAS(TRAS), .TRC(TRC), .TRP(TRP),
        .TRTP(TRTP), .TW2PRE(TW2PRE), .TRFCPB(TRFCPB),
        .REFRESH_EN(REFRESH_EN), .TREFI(TREFI), .MAX_DEBT(MAX_DEBT),
        .URGENT_DEBT(URGENT_DEBT), .TRFC(TRFC),
        .BG_ENABLE(BG_ENABLE), .GROUP_LSB(GROUP_LSB),
        .TRRDS(TRRDS), .TRRDL(TRRDL), .TFAW(TFAW), .T32AW(T32AW),
        .TCCDS(TCCDS), .TCCDL(TCCDL), .TW2RS(TW2RS), .TW2RL(TW2RL),
        .TRTW(TRTW), .TPPD(TPPD),
        .HAS_A12A13(HAS_A12A13), .ABI_MAX_LOW(ABI_MAX_LOW)
    ) u_core (
        .clk(clk), .rst_n(rst_n),
        .req_valid(f_valid), .req_ready(f_ready),
        .req_write(f_data[25]), .req_bank(f_data[24:21]),
        .req_row(f_data[20:7]), .req_col(f_data[6:0]), .req_wmask(f_wmask),
        .hold(hold || p_hold || t_active), .abi_enable(abi_enable), .cke_n_in(c_cke_n),
        .ext_valid(x_valid), .ext_cmd(x_cmd), .ext_bank(x_bank), .ext_addr(x_addr),
        .ref_sync(!i_done || p_sync), .drain(p_drain || t_busy),
        .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .addr_ph1(addr_ph1), .addr_ph2(addr_ph2),
        .abi_n_ph1(abi_n_ph1), .abi_n_ph2(abi_n_ph2),
        .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank), .cmd_addr(cmd_addr),
        .busy(c_busy), .req_done(req_done), .bank_idle(bank_idle), .all_idle(c_all_idle),
        .err_bank(err_bank), .err_timing(err_timing), .err_enc(err_enc),
        .ref_debt(ref_debt), .err_refresh(err_refresh), .mask_busy(mask_busy));

    assign busy = c_busy || f_valid || i_busy || p_busy || t_busy;

endmodule
