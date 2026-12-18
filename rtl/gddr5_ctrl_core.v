`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_ctrl_core - request-to-pins command path
//
// Wires the command-path modules together:
//
//   request -> gddr5_sched -> (16 x gddr5_bank_fsm, gddr5_timing) -> gddr5_cmd_enc -> pins
//
// The scheduler reads every bank's state and legality and the cross-bank
// legality, chooses one command per cycle, and strobes it into the bank state
// machines and the timing tracker. The same command goes to gddr5_cmd_enc,
// which produces the device pin values one cycle later.
//
// All-bank refresh (REFRESH_EN = 1): gddr5_refresh_ab decides when a REFRESH is
// due. The core then takes the command bus from the scheduler to issue
//   - PRECHARGE ALL, when refresh is urgent (or the scheduler is idle) and the
//     banks are open: every open bank must meet its precharge timing first;
//   - REFRESH, when every bank is idle: all 16 banks enter their refreshing
//     state for TRFC cycles, which blocks every access command that long.
// While refresh is urgent the scheduler is held, so no new row is opened.
// With REFRESH_EN = 0 the core behaves as before and no refresh is issued.
//
// Not included yet (later steps): address mapping, request queue, initialization
// and mode registers, training, data paths, PHY. The per-bank refresh strobe is
// not used (all-bank refresh only).
//
// Timing parameters are in clock cycles; see the module specifications of
// gddr5_bank_fsm and gddr5_timing. Defaults are illustrative placeholders.
// -----------------------------------------------------------------------------
module gddr5_ctrl_core #(
    parameter AUTO_PRECHARGE = 0,
    // write masks (see gddr5_sched); the mask cycles after a WSM/WDM are driven here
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
    // all-bank refresh (gddr5_refresh_ab); the bank refresh time is TRFC when enabled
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
    parameter ABI_MAX_LOW = 5
) (
    input  wire        clk,
    input  wire        rst_n,

    // Request (valid/ready), address already decoded.
    input  wire        req_valid,
    output wire        req_ready,
    input  wire        req_write,
    input  wire [3:0]  req_bank,
    input  wire [13:0] req_row,
    input  wire [6:0]  req_col,
    input  wire [31:0] req_wmask,     // write mask, bit beat*4 + byte, 1 = inhibit (WMASK_EN = 1)

    // Another sequencer owns the command bus.
    input  wire        hold,

    // A command from that sequencer (initialization), issued as is while ext_valid is
    // high. It bypasses the bank state machines and the timing tracker, so it is meant
    // for times when every bank is idle and the sequencer keeps `hold` high. It takes
    // priority over refresh and the scheduler.
    input  wire        ext_valid,
    input  wire [4:0]  ext_cmd,
    input  wire [3:0]  ext_bank,
    input  wire [13:0] ext_addr,

    // Drain: the scheduler starts nothing new, and PRECHARGE ALL is issued as soon as
    // it is legal while any bank is open. Refresh keeps running. Used before power-down
    // and self-refresh entry; all_idle says when every bank is precharged.
    input  wire        drain,

    // Refresh pause: while high the refresh timer reloads and the debt stays zero (used
    // during initialization, when the device is not yet refreshed by the controller).
    input  wire        ref_sync,

    // Encoder controls.
    input  wire        abi_enable,
    input  wire        cke_n_in,

    // Device pins (one cycle after the command is issued).
    output wire        cke_n,
    output wire        cs_n,
    output wire        ras_n,
    output wire        cas_n,
    output wire        we_n,
    output wire [8:0]  addr_ph1,
    output wire [8:0]  addr_ph2,
    output wire        abi_n_ph1,
    output wire        abi_n_ph2,

    // The command issued this cycle, before encoding (for observation).
    output wire        cmd_valid,
    output wire [4:0]  cmd,
    output wire [3:0]  cmd_bank,
    output wire [13:0] cmd_addr,

    // Status.
    output wire        busy,          // a request is being worked on
    output wire        req_done,      // its column command issues this cycle
    output wire [15:0] bank_idle,
    output wire        all_idle,
    output wire        err_bank,      // some bank state machine saw an illegal strobe
    output wire        err_timing,    // the timing tracker saw an illegal strobe
    output wire        err_enc,       // the encoder saw an undefined command code
    output wire [4:0]  ref_debt,      // refreshes owed (0 when REFRESH_EN = 0)
    output wire        err_refresh,   // a refresh deadline was missed, or a refresh ack was illegal
    output wire        mask_busy      // this cycle carries a write-mask cycle: no command may issue
);

    // ---- scheduler <-> banks and timing -------------------------------------
    wire [15:0]  b_row_valid;
    wire [223:0] b_open_row;
    wire [15:0]  b_can_act, b_can_rd, b_can_wr, b_can_pre, b_idle;
    wire [15:0]  b_err;

    wire [15:0]  s_act, s_rd, s_wr, s_pre;
    wire         s_ap;
    wire         s_cmd_valid;
    wire [4:0]   s_cmd;
    wire [3:0]   s_cmd_bank;
    wire [13:0]  s_cmd_addr;
    wire         s_t_issue_pre;
    wire         t_issue_act, t_issue_rd, t_issue_wr, t_issue_pre;
    wire [15:0]  t_act_ok, t_rd_ok, t_wr_ok;
    wire         t_pre_ok;

    // ---- all-bank refresh ------------------------------------------------------
    wire ref_valid, ref_urgent, ref_need_pre, ref_busy_unused;
    wire ref_issue, pre_issue;
    wire err_overdue, err_ack;
    assign all_idle = &b_can_act;              // every bank idle and tRC elapsed

    generate
        if (REFRESH_EN != 0) begin : g_ref
            gddr5_refresh_ab #(
                .TREFI(TREFI), .MAX_DEBT(MAX_DEBT), .URGENT_DEBT(URGENT_DEBT),
                .TRFC(TRFC), .TRP(TRP)
            ) u_ref (
                .clk(clk), .rst_n(rst_n), .all_idle(all_idle),
                .ref_ack(ref_issue), .pre_ack(pre_issue), .ref_sync(ref_sync),
                .ref_valid(ref_valid), .ref_urgent(ref_urgent),
                .ref_need_pre(ref_need_pre), .ref_busy(ref_busy_unused),
                .debt(ref_debt), .err_overdue(err_overdue), .err_ack(err_ack)
            );
        end else begin : g_noref
            assign ref_valid        = 1'b0;
            assign ref_urgent       = 1'b0;
            assign ref_need_pre     = 1'b0;
            assign ref_busy_unused  = 1'b0;
            assign ref_debt         = 5'd0;
            assign err_overdue      = 1'b0;
            assign err_ack          = 1'b0;
            wire ref_sync_unused    = ref_sync;
        end
    endgenerate

    assign err_refresh = err_overdue | err_ack;

    // PRECHARGE ALL is legal when some bank is open and every open bank may be
    // precharged now. It is wanted when refresh is urgent and banks are open, or
    // when nothing is waiting and a refresh is owed (open-page rows would
    // otherwise stay open until urgency).
    wire pre_legal = (|b_row_valid) && ((b_row_valid & ~b_can_pre) == 16'd0) && t_pre_ok;
    wire pre_want  = ref_need_pre || ((ref_debt != 5'd0) && !busy && !all_idle) || (drain && !all_idle);

    // The cycle(s) after a WDM / WSM carry the mask on the address pins (JESD212C.01 7.8), so no
    // command of any source may issue then. External commands (ext_valid) are not blocked: their
    // sequencers run only with every bank idle, which cannot be so right after a write; if one
    // did collide, the encoder would flag err_enc.
    assign ref_issue = ref_valid && !hold && !ext_valid && !mask_busy;
    assign pre_issue = pre_want && pre_legal && !hold && !ref_issue && !ext_valid && !mask_busy;
    wire ref_cmd   = ref_issue || pre_issue;
    wire sched_hold = hold || drain || ext_valid || ref_cmd || ref_urgent || mask_busy;

    wire [31:0] s_wmask;

    gddr5_sched #(.AUTO_PRECHARGE(AUTO_PRECHARGE), .WMASK_EN(WMASK_EN),
                  .MASK_FORCE_WSM(MASK_FORCE_WSM)) u_sched (
        .clk(clk), .rst_n(rst_n),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write),
        .req_bank(req_bank), .req_row(req_row), .req_col(req_col), .req_wmask(req_wmask),
        .hold(sched_hold),
        .bank_row_valid(b_row_valid), .bank_open_row(b_open_row),
        .bank_can_act(b_can_act), .bank_can_rd(b_can_rd),
        .bank_can_wr(b_can_wr), .bank_can_pre(b_can_pre),
        .t_act_ok(t_act_ok), .t_rd_ok(t_rd_ok), .t_wr_ok(t_wr_ok),
        .t_pre_ok(t_pre_ok),
        .cmd_valid(s_cmd_valid), .cmd(s_cmd), .cmd_bank(s_cmd_bank), .cmd_addr(s_cmd_addr),
        .cmd_wmask(s_wmask),
        .bank_act(s_act), .bank_rd(s_rd), .bank_wr(s_wr), .bank_pre(s_pre),
        .bank_ap(s_ap),
        .t_issue_act(t_issue_act), .t_issue_rd(t_issue_rd),
        .t_issue_wr(t_issue_wr), .t_issue_pre(s_t_issue_pre),
        .busy(busy), .done(req_done)
    );

    // Command bus: refresh commands take it from the scheduler (which is held).
    assign cmd_valid = ext_valid || s_cmd_valid || ref_cmd;
    assign cmd       = ext_valid ? ext_cmd : ref_issue ? `GDDR5_CMD_REF :
                       pre_issue ? `GDDR5_CMD_PREALL : s_cmd;
    assign cmd_bank  = ext_valid ? ext_bank : ref_cmd ? 4'd0  : s_cmd_bank;
    assign cmd_addr  = ext_valid ? ext_addr : ref_cmd ? 14'd0 : s_cmd_addr;
    assign t_issue_pre = s_t_issue_pre || pre_issue;

    wire [15:0] bank_pre_strobe   = pre_issue ? b_row_valid : s_pre;
    wire [15:0] bank_refpb_strobe = ref_issue ? 16'hFFFF : 16'd0;

    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : g_bank
            wire [2:0] unused_state;
            wire       unused_row_hit;
            wire       unused_can_refpb;
            gddr5_bank_fsm #(
                .ROW_W(14), .TRCDRD(TRCDRD), .TRCDWR(TRCDWR), .TRAS(TRAS),
                .TRC(TRC), .TRP(TRP), .TRTP(TRTP), .TW2PRE(TW2PRE),
                .TRFCPB((REFRESH_EN != 0) ? TRFC : TRFCPB)
            ) u_bank (
                .clk(clk), .rst_n(rst_n),
                .act(s_act[i]), .rd(s_rd[i]), .wr(s_wr[i]), .ap(s_ap),
                .pre(bank_pre_strobe[i]), .refpb(bank_refpb_strobe[i]), .row(cmd_addr),
                .state(unused_state), .open_row(b_open_row[14*i +: 14]),
                .row_valid(b_row_valid[i]), .row_hit(unused_row_hit),
                .can_act(b_can_act[i]), .can_rd(b_can_rd[i]), .can_wr(b_can_wr[i]),
                .can_pre(b_can_pre[i]), .can_refpb(unused_can_refpb),
                .idle(b_idle[i]), .cmd_err(b_err[i])
            );
        end
    endgenerate

    assign bank_idle = b_idle;
    assign err_bank  = |b_err;

    gddr5_timing #(
        .BG_ENABLE(BG_ENABLE), .GROUP_LSB(GROUP_LSB), .TRRDS(TRRDS), .TRRDL(TRRDL),
        .TFAW(TFAW), .T32AW(T32AW), .TCCDS(TCCDS), .TCCDL(TCCDL), .TW2RS(TW2RS),
        .TW2RL(TW2RL), .TRTW(TRTW), .TPPD(TPPD)
    ) u_timing (
        .clk(clk), .rst_n(rst_n),
        .issue_act(t_issue_act), .issue_rd(t_issue_rd),
        .issue_wr(t_issue_wr), .issue_pre(t_issue_pre), .bank(cmd_bank),
        .act_ok(t_act_ok), .rd_ok(t_rd_ok), .wr_ok(t_wr_ok), .pre_ok(t_pre_ok),
        .cmd_err(err_timing)
    );

    // ---- write-mask cycles ------------------------------------------------------------
    // WDM is followed by one mask cycle, WSM by two. The cycle after the command (the cycle
    // in which the encoder takes mask_valid) is the first one; nothing else issues meanwhile
    // (sched_hold, ref_issue, pre_issue). Mask bit b*4 + n is beat b of byte n. WDM: group 0 =
    // bytes 0/1 (equal), group 1 = bytes 2/3 (equal). WSM: first cycle bytes 0 and 2, second
    // cycle bytes 1 and 3 (JESD212C.01 Tables 19 and 22).
    wire        mask_valid_w;
    wire [15:0] mask_w;
    generate
        if (WMASK_EN != 0) begin : g_mask
            wire s_wsm = s_cmd_valid && (s_cmd == `GDDR5_CMD_WSM || s_cmd == `GDDR5_CMD_WSMA);
            wire s_wdm = s_cmd_valid && (s_cmd == `GDDR5_CMD_WDM || s_cmd == `GDDR5_CMD_WDMA);
            reg  [1:0]  left;      // mask cycles still to drive
            reg         wsm;       // the pending mask is a WSM's
            reg  [31:0] data;
            function [7:0] byte_mask;
                input [31:0] m;
                input integer n;
                integer b;
                begin
                    for (b = 0; b < 8; b = b + 1) byte_mask[b] = m[b*4 + n];
                end
            endfunction
            always @(posedge clk) begin
                if (!rst_n) begin
                    left <= 2'd0;
                    wsm  <= 1'b0;
                    data <= 32'd0;
                end else if (s_wsm) begin
                    left <= 2'd2;
                    wsm  <= 1'b1;
                    data <= s_wmask;
                end else if (s_wdm) begin
                    left <= 2'd1;
                    wsm  <= 1'b0;
                    data <= s_wmask;
                end else if (left != 2'd0) begin
                    left <= left - 2'd1;
                end
            end
            assign mask_valid_w = (left != 2'd0);
            assign mask_w = !wsm        ? {byte_mask(data, 2), byte_mask(data, 0)} :
                            (left == 2'd2) ? {byte_mask(data, 2), byte_mask(data, 0)} :
                                             {byte_mask(data, 3), byte_mask(data, 1)};
        end else begin : g_nomask
            wire unused_wmask = (|s_wmask) | (|req_wmask);
            assign mask_valid_w = 1'b0;
            assign mask_w       = 16'd0;
        end
    endgenerate
    assign mask_busy = mask_valid_w;

    gddr5_cmd_enc #(.HAS_A12A13(HAS_A12A13), .ABI_MAX_LOW(ABI_MAX_LOW)) u_enc (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd(cmd), .bank(cmd_bank), .addr(cmd_addr),
        .mask_valid(mask_valid_w), .mask(mask_w),
        .abi_enable(abi_enable), .cke_n_in(cke_n_in),
        .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .addr_ph1(addr_ph1), .addr_ph2(addr_ph2),
        .abi_n_ph1(abi_n_ph1), .abi_n_ph2(abi_n_ph2),
        .cmd_err(err_enc)
    );

endmodule
