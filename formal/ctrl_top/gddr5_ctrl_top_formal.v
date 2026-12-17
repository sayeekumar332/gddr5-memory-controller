`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_ctrl_top_formal - formal wrapper for the host-facing controller
//
// gddr5_ctrl_top with every input free: the host request (valid, write, address),
// `hold`, the encoder controls, the init, power and training inputs and, after the
// first cycle, rst_n. The only assumption is a reset in the first cycle.
//
// The model is a queue of the requests the host has had accepted and the core has not
// yet completed. It is filled when the host's valid and ready are both high and emptied,
// oldest first, when `req_done` is high. The address of each request is mapped with a
// separate instance of gddr5_addr_map (proved in formal/addr_map), so what is checked
// here is the path through the top: nothing lost, nothing repeated, nothing reordered.
//   - when `req_done` is high, the command on the bus is the oldest request: bank,
//     column, READ or WRITE kind, and the row asked for is the one open in that bank
//     (tracked from the ACTIVE and PRECHARGE commands on the bus, for one bank chosen
//     freely and held constant, so every bank is covered)
//   - the queue never holds more than the FIFO and the core's one request can hold;
//     the host is ready exactly when the FIFO is not full; `busy` follows the queue
//     (when init, power-down and training are off)
//   - no host command while `hold` is high; refresh debt zero in self-refresh; (PDP = 1) a
//     held power-down request is served within WLIM cycles;
//   - no error output rises; no host command (ACTIVE, READ, WRITE, single-bank PRECHARGE)
//     before the init sequence is done, and none while the power manager has CKE# high
// Verilog-2005.   REACH = K: see the end of the file.
// -----------------------------------------------------------------------------
module gddr5_ctrl_top_formal #(
    parameter FIFO_DEPTH = 2,
    parameter MAP_MODE   = 1,
    parameter MAP_XOR    = 0,
    parameter AUTO_PRECHARGE = 0,
    parameter WMASK_EN = 0,
    parameter MASK_FORCE_WSM = 0,
    parameter REFRESH_EN = 0,
    parameter TREFI = 6, parameter MAX_DEBT = 8, parameter URGENT_DEBT = 2, parameter TRFC = 3,
    parameter INIT_EN = 0,
    parameter POWER_EN = 0,
    parameter WCK_TRAIN_EN = 0,
    parameter PDP = 0,         // 1: pd_req stays high once raised; power-down must be entered within WLIM cycles
    parameter WLIM = 10,
    parameter [47:0] ENT_OPS = 48'd0,  // trainer entry opcodes (nonzero so the trainer's address is observable)
    parameter TRP = 0,         // 1: a rising edge of train_req must lead to the training run within WLIM cycles
    parameter REACH = 0
) (
    input wire         clk,
    input wire         rst_n,
    input wire         h_valid,
    input wire         h_write,
    input wire [24:0]  h_addr,
    input wire [31:0]  h_wmask,
    input wire         hold,
    input wire         abi_enable,
    input wire         cke_n_in,
    input wire         init_start,
    input wire         pd_req,
    input wire         sr_req,
    input wire         train_done,
    input wire         train_req,
    input wire         edc01_early,
    input wire         edc23_early
);
    wire        mask_busy;
    wire        h_ready, init_done, reset_dev_n, in_pd, in_sr, need_train;
    wire        wck_zero, wck01_step, wck01_inc, wck23_step, wck23_inc, wck_ok, wck_fail;
    wire        cke_n, cs_n, ras_n, cas_n, we_n, abi_n_ph1, abi_n_ph2;
    wire [8:0]  addr_ph1, addr_ph2;
    wire        cmd_valid, busy, req_done, err_bank, err_timing, err_enc, err_refresh;
    wire [4:0]  cmd, ref_debt;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;
    wire [15:0] fifo_level, bank_idle;

    gddr5_ctrl_top #(
        .FIFO_DEPTH(FIFO_DEPTH), .MAP_MODE(MAP_MODE), .MAP_XOR(MAP_XOR),
        .AUTO_PRECHARGE(AUTO_PRECHARGE), .WMASK_EN(WMASK_EN), .MASK_FORCE_WSM(MASK_FORCE_WSM),
        .TRCDRD(2), .TRCDWR(1), .TRAS(3), .TRC(5), .TRP(2), .TRTP(1), .TW2PRE(2), .TRFCPB(3),
        .REFRESH_EN(REFRESH_EN), .TREFI(TREFI), .MAX_DEBT(MAX_DEBT),
        .URGENT_DEBT(URGENT_DEBT), .TRFC(TRFC),
        .TRRDS(1), .TRRDL(2), .TFAW(3), .T32AW(1), .TCCDS(1), .TCCDL(2),
        .TW2RS(2), .TW2RL(3), .TRTW(2), .TPPD(1),
        .INIT_EN(INIT_EN), .INIT_T_RESET(1), .INIT_T_ATS(1), .INIT_T_ATH(1), .INIT_T_PWR(1),
        .INIT_NOP_COUNT(2), .INIT_TMRD(1), .INIT_WCK_WAIT(1),
        .POWER_EN(POWER_EN), .PM_TCKE(2), .PM_TCKSRE(2), .PM_TCKSRX(2), .PM_TPD(2),
        .PM_TXPN(3), .PM_TXSNRW(4), .PM_TRDSRE(2), .PM_TWRSRE(2),
        .WCK_TRAIN_EN(WCK_TRAIN_EN), .WT_TMRD(2), .WT_TLK(2), .WT_SETTLE(2),
        .WT_CONFIRM(2), .WT_MAX_STEPS(4), .WT_ENTER_OPS(ENT_OPS)
    ) dut (
        .clk(clk), .rst_n(rst_n), .h_valid(h_valid), .h_ready(h_ready), .h_write(h_write),
        .h_addr(h_addr), .h_wmask(h_wmask), .hold(hold), .abi_enable(abi_enable), .cke_n_in(cke_n_in),
        .init_start(init_start), .init_done(init_done), .reset_dev_n(reset_dev_n),
        .pd_req(pd_req), .sr_req(sr_req), .train_done(train_done), .in_pd(in_pd),
        .in_sr(in_sr), .need_train(need_train), .train_req(train_req),
        .edc01_early(edc01_early), .edc23_early(edc23_early), .wck_zero(wck_zero),
        .wck01_step(wck01_step), .wck01_inc(wck01_inc), .wck23_step(wck23_step),
        .wck23_inc(wck23_inc), .wck_ok(wck_ok), .wck_fail(wck_fail),
        .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .addr_ph1(addr_ph1), .addr_ph2(addr_ph2), .abi_n_ph1(abi_n_ph1),
        .abi_n_ph2(abi_n_ph2), .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank),
        .cmd_addr(cmd_addr), .busy(busy), .req_done(req_done), .fifo_level(fifo_level),
        .bank_idle(bank_idle), .err_bank(err_bank), .err_timing(err_timing),
        .err_enc(err_enc), .ref_debt(ref_debt), .err_refresh(err_refresh), .mask_busy(mask_busy));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);
    reg p_pd;
    generate
        if (PDP != 0) begin : g_pdp
            always @(*) assume (!hold && !sr_req);
            always @(posedge clk) if (f_valid && p_pd) assume (pd_req);
        end
    endgenerate
    generate
        if (TRP != 0) begin : g_trp
            always @(*) assume (!hold);
        end
    endgenerate
    always @(posedge clk) p_pd <= pd_req;
    // cycles since the last read-type and write-type command on the bus (saturating)
    reg [5:0] sc_rd, sc_wr;
    wire b_rd = cmd_valid && (cmd == `GDDR5_CMD_RD || cmd == `GDDR5_CMD_RDA || cmd == `GDDR5_CMD_RDTR);
    wire b_wr = cmd_valid && (cmd == `GDDR5_CMD_WOM || cmd == `GDDR5_CMD_WOMA || cmd == `GDDR5_CMD_WSM ||
                              cmd == `GDDR5_CMD_WSMA || cmd == `GDDR5_CMD_WDM || cmd == `GDDR5_CMD_WDMA ||
                              cmd == `GDDR5_CMD_WRTR);
    always @(posedge clk) begin
        if (!rst_n) begin sc_rd <= 6'd63; sc_wr <= 6'd63; end
        else begin
            sc_rd <= b_rd ? 6'd1 : (sc_rd == 6'd63 ? sc_rd : sc_rd + 6'd1);
            sc_wr <= b_wr ? 6'd1 : (sc_wr == 6'd63 ? sc_wr : sc_wr + 6'd1);
        end
    end
    reg sre_seen;
    always @(posedge clk) if (!rst_n) sre_seen <= 1'b0; else if (cmd_valid && cmd == `GDDR5_CMD_SRE) sre_seen <= 1'b1;
    reg t_in;
    reg tq, tpend;
    reg [5:0] tcnt;
    always @(posedge clk) begin
        tq <= train_req;
        if (!rst_n || t_in) tpend <= 1'b0; else if (train_req && !tq) tpend <= 1'b1;
        if (!rst_n || !tpend) tcnt <= 6'd0; else if (tcnt != 6'd63) tcnt <= tcnt + 6'd1;
    end
    reg [5:0] pcnt;
    always @(posedge clk) begin
        if (!rst_n || !pd_req || in_pd) pcnt <= 6'd0; else if (pcnt != 6'd63) pcnt <= pcnt + 6'd1;
    end

    // ---- the address of a host request, mapped separately -----------------------------
    wire [3:0]  a_bank;
    wire [13:0] a_row;
    wire [6:0]  a_col;
    gddr5_addr_map #(.MODE(MAP_MODE), .XOR_BANK(MAP_XOR), .ROW_W(14), .COL_W(7)) ref_map (
        .addr(h_addr), .bank(a_bank), .row(a_row), .col(a_col));

    // ---- model: queue of accepted, not yet completed requests -----------------------------
    localparam CAPN = FIFO_DEPTH + 1;
    reg [25:0] q [0:CAPN-1];
    reg [31:0] qm [0:CAPN-1];       // the host mask of each queued request (zero when WMASK_EN = 0)
    reg [3:0]  cnt;
    wire       acc = h_valid && h_ready;
    wire [25:0] in_word = {h_write, a_bank, a_row, a_col};
    wire [31:0] in_mask = (WMASK_EN != 0) ? h_wmask : 32'd0;
    integer qi;
    always @(posedge clk) begin
        if (!rst_n) cnt <= 4'd0;
        else begin
            if (req_done) begin
                for (qi = 0; qi < CAPN - 1; qi = qi + 1) begin q[qi] <= q[qi + 1]; qm[qi] <= qm[qi + 1]; end
            end
            if (acc && req_done) begin q[cnt - 4'd1] <= in_word; qm[cnt - 4'd1] <= in_mask; end
            else if (acc)        begin q[cnt] <= in_word; qm[cnt] <= in_mask; cnt <= cnt + 4'd1; end
            else if (req_done)   begin cnt <= cnt - 4'd1; end
        end
    end
    wire        h_wr  = q[0][25];
    wire [3:0]  h_bk  = q[0][24:21];
    wire [13:0] h_rw  = q[0][20:7];
    wire [6:0]  h_cl  = q[0][6:0];
    wire [31:0] h_mk  = qm[0];
    wire h_pairs = (((h_mk ^ (h_mk >> 1)) & 32'h11111111) == 32'd0) &&
                   ((((h_mk >> 2) ^ (h_mk >> 3)) & 32'h11111111) == 32'd0);

    // ---- the row open in bank B, from the commands on the bus -------------------------------
    (* anyconst *) wire [3:0] B;
    reg        m_open;
    reg [13:0] m_row;
    wire c_act  = cmd_valid && cmd == `GDDR5_CMD_ACT;
    wire c_pre  = cmd_valid && cmd == `GDDR5_CMD_PRE;
    wire c_pall = cmd_valid && cmd == `GDDR5_CMD_PREALL;
    wire c_wsm  = cmd_valid && (cmd == `GDDR5_CMD_WSM || cmd == `GDDR5_CMD_WSMA);
    wire c_wdm  = cmd_valid && (cmd == `GDDR5_CMD_WDM || cmd == `GDDR5_CMD_WDMA);
    wire c_ap   = cmd_valid && (cmd == `GDDR5_CMD_RDA || cmd == `GDDR5_CMD_WOMA ||
                                cmd == `GDDR5_CMD_WSMA || cmd == `GDDR5_CMD_WDMA);
    wire c_rd   = cmd_valid && (cmd == `GDDR5_CMD_RD  || cmd == `GDDR5_CMD_RDA);
    wire c_wr   = cmd_valid && (cmd == `GDDR5_CMD_WOM || cmd == `GDDR5_CMD_WOMA) || c_wsm || c_wdm;
    always @(posedge clk) begin
        if (!rst_n) m_open <= 1'b0;
        else begin
            if (c_act && cmd_bank == B) begin m_open <= 1'b1; m_row <= cmd_addr; end
            if ((c_pre && cmd_bank == B) || c_pall || (c_ap && cmd_bank == B)) m_open <= 1'b0;
        end
    end

    // a training run, seen from the pins: from its first mode-register write (only the
    // trainer writes mode registers when init and power are off) to its result
    always @(posedge clk) begin
        if (!rst_n) t_in <= 1'b0;
        else if (wck_ok || wck_fail) t_in <= 1'b0;
        else if (WCK_TRAIN_EN != 0 && INIT_EN == 0 && cmd_valid && cmd == `GDDR5_CMD_MRS) t_in <= 1'b1;
    end

    always @(posedge clk) if (f_valid && rst_n) begin
        assert (!err_bank && !err_timing && !err_enc);
        if (REFRESH_EN == 0) assert (!err_refresh);

        // write-mask cycles: no command of any source (host, init, power, trainer, refresh) in them
        if (mask_busy) assert (!cmd_valid);
        if (WMASK_EN == 0) assert (!mask_busy);

        // the request path
        assert (cnt <= CAPN);
        assert (fifo_level <= FIFO_DEPTH);
        assert (h_ready == (fifo_level != FIFO_DEPTH));
        if (cnt == 0) assert (h_ready && !req_done);
        if (req_done) begin
            assert (cnt != 0);
            assert (cmd_valid && cmd_bank == h_bk && cmd_addr[6:0] == h_cl);
            assert (h_wr ? c_wr : c_rd);
            // the write command class follows the host mask
            if (h_wr) begin
                if (WMASK_EN == 0 || h_mk == 32'd0)       assert (cmd == `GDDR5_CMD_WOM || cmd == `GDDR5_CMD_WOMA);
                else if (h_pairs && MASK_FORCE_WSM == 0)  assert (c_wdm);
                else                                      assert (c_wsm);
            end
            assert ((AUTO_PRECHARGE != 0) == c_ap);
            if (h_bk == B) assert (m_open && m_row == h_rw);
        end
        if (c_rd || c_wr) assert (req_done);
        if (INIT_EN == 0 && POWER_EN == 0 && WCK_TRAIN_EN == 0) assert (busy == (cnt != 0));
        if (cnt != 0) assert (busy);

        // once RESET# is released and until the init sequence is done, `busy` is high
        if (INIT_EN != 0 && !init_done && reset_dev_n) assert (busy);
        // training run: no host command, no PRECHARGE ALL or REFRESH from its first mode-register
        // write to its result (the run holds refresh as well as the scheduler)
        if (t_in && !wck_ok && !wck_fail) assert (!c_act && !c_rd && !c_wr && !c_pre && !req_done && !c_pall && !(cmd_valid && cmd == `GDDR5_CMD_REF));
        // self-refresh is entered only with the monitored bank closed
        if (cmd_valid && cmd == `GDDR5_CMD_SRE) assert (!m_open);
        // self-refresh entry waits for the read and write recovery times
        if (cmd_valid && cmd == `GDDR5_CMD_SRE) assert (sc_rd >= 6'd2 && sc_wr >= 6'd2);
        // the training-mode entry MRS carries A4 = 1 (the trainer's address reaches the bus)
        if (WCK_TRAIN_EN != 0 && ENT_OPS != 0 && INIT_EN == 0 && !t_in && cmd_valid && cmd == `GDDR5_CMD_MRS) assert (cmd_addr[4]);
        // the training-mode entry MRS selects MR3
        if (WCK_TRAIN_EN != 0 && INIT_EN == 0 && !t_in && cmd_valid && cmd == `GDDR5_CMD_MRS) assert (cmd_bank == 4'd3);
        // training starts only with the monitored bank closed
        if (WCK_TRAIN_EN != 0 && INIT_EN == 0 && !t_in && cmd_valid && cmd == `GDDR5_CMD_MRS) assert (!m_open);
        // no power-down or self-refresh before the init sequence is done
        if (POWER_EN != 0 && INIT_EN != 0 && !init_done) assert (!in_pd && !in_sr);
        // no power-down or self-refresh entry while a training run is going
        if (POWER_EN != 0 && WCK_TRAIN_EN != 0 && t_in && !wck_ok && !wck_fail) assert (!in_pd && !in_sr && !(cmd_valid && cmd == `GDDR5_CMD_SRE));
        // the power manager's self-refresh entry command reaches the bus
        if (POWER_EN != 0 && in_sr) assert (sre_seen);
        // refresh is paused in self-refresh
        if (POWER_EN != 0 && REFRESH_EN != 0 && in_sr) assert (ref_debt == 5'd0);
        // CKE# is high (clock enable low) in power-down and self-refresh
        if (POWER_EN != 0 && in_pd) assert (cke_n);
        if (POWER_EN != 0 && in_sr) assert (cke_n);
        // a held power-down request is served within a bound
        if (PDP != 0) assert (pcnt < WLIM);
        if (TRP != 0) assert (tcnt < WLIM);
        // refresh is paused until the init sequence is done
        if (INIT_EN != 0 && !init_done) assert (ref_debt == 5'd0);
        // `hold`: another sequencer owns the bus; no host command while it is high
        if (hold) assert (!c_act && !c_rd && !c_wr && !c_pre && !req_done);
        // before the init sequence is done only its own commands are on the bus
        if (!init_done) assert (!c_act && !c_rd && !c_wr && !c_pre && !req_done);
        // CKE# high: the power manager has the bus
        if (cke_n && INIT_EN == 0) assert (!cmd_valid || cmd == `GDDR5_CMD_NOP || cmd == `GDDR5_CMD_DES ||
                                           cmd == `GDDR5_CMD_SRE || cmd == `GDDR5_CMD_PREALL ||
                                           cmd == `GDDR5_CMD_REF || cmd == `GDDR5_CMD_MRS || cmd == 5'd19 ||
                                           POWER_EN == 0);
    end

    // ---- reachability --------------------------------------------------------------------------
    //   8: power-down or self-refresh entered   9: the trainer issues a mode-register write
//   7: with the init sequence on, a request completes after it
//   1: a request completes   2: the FIFO is full   3: two requests queued, one completes
    //   4: a WRITE completes     5: ACTIVE   6: a request waits behind another bank's
    wire [11:0] reach_cond;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = req_done;
    assign reach_cond[2] = h_valid && !h_ready;
    assign reach_cond[3] = req_done && cnt >= 4'd2;
    assign reach_cond[4] = req_done && h_wr;
    assign reach_cond[5] = c_act;
    assign reach_cond[6] = req_done && cnt >= 4'd3;
    assign reach_cond[7] = init_done && INIT_EN != 0 && req_done;
    assign reach_cond[8] = POWER_EN != 0 && (in_pd || in_sr);
    assign reach_cond[9] = WCK_TRAIN_EN != 0 && cmd_valid && cmd == `GDDR5_CMD_MRS;
    assign reach_cond[10] = c_wdm;
    assign reach_cond[11] = c_wsm;
    always @(posedge clk) if (f_valid && REACH != 0 && REACH < 12) assert (!reach_cond[REACH]);
endmodule
