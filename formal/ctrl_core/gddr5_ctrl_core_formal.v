`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_ctrl_core_formal - formal wrapper for the whole command path
//
// The full gddr5_ctrl_core (scheduler, 16 bank state machines, timing tracker,
// all-bank refresh, command encoder) with every input free: the request, `hold`,
// `drain`, `ref_sync`, the encoder controls and, after the first cycle, rst_n.
// Assumptions: a reset in the first cycle; with EXT = 0 the external command port is
// idle; with EXT = 1 it is free but only while `hold` is high, every bank is idle and
// the code is a defined one (that is how initialization uses it).
//
// Nothing here compares against another copy of the RTL. A monitor watches only the
// observation ports (cmd_valid, cmd, cmd_bank, cmd_addr) and keeps its own "cycles
// since" counters, written from the timing rules of the header of each module, then
// checks every command the core issues:
//   same bank (one bank B, chosen freely and held constant, so every bank is covered):
//     tRCD (read, write), tRAS, tRC, tRP, tRTP, write-to-precharge, no column command or
//     PRECHARGE to a closed bank, no ACTIVE to an open bank, auto-precharge starts no
//     earlier than tRAS and tRTP / write-to-precharge allow
//   across banks:
//     tRRDS / tRRDL, tFAW, tCCDS / tCCDL, write-to-read, read-to-write, tPPD
//   refresh: REFRESH only when bank B is closed and past tRP and tRC; no command for
//     tRFC after REFRESH
//   bus ownership: no command while `hold` is high (except the external one); no ACTIVE,
//     READ, WRITE or single-bank PRECHARGE while `drain` is high
//     (with DRP = 1) once `drain` is raised and stays high, every bank is idle within WLIM cycles
//   requests: when `req_done`, the command is the right kind, bank and column, and the
//     row that was asked for is the one open in that bank
//   the refresh pause (`ref_sync`) keeps the debt at zero
//   the three error outputs (bank, timing, encoder) never rise; `all_idle` implies the
//     monitor's idle conditions; the pins one cycle later match the command.
// Verilog-2005.   REACH = K: see the end of the file.
// -----------------------------------------------------------------------------
module gddr5_ctrl_core_formal #(
    parameter AUTO_PRECHARGE = 0,
    parameter TRCDRD = 3, parameter TRCDWR = 2, parameter TRAS = 5, parameter TRC = 8,
    parameter TRP = 3, parameter TRTP = 2, parameter TW2PRE = 4, parameter TRFCPB = 4,
    parameter REFRESH_EN = 0, parameter TREFI = 20, parameter MAX_DEBT = 4,
    parameter URGENT_DEBT = 3, parameter TRFC = 5,
    parameter BG_ENABLE = 1, parameter GROUP_LSB = 2,
    parameter TRRDS = 2, parameter TRRDL = 3, parameter TFAW = 8, parameter T32AW = 1,
    parameter TCCDS = 2, parameter TCCDL = 3, parameter TW2RS = 4, parameter TW2RL = 5,
    parameter TRTW = 3, parameter TPPD = 2,
    parameter EXT = 0,
    parameter REFOK = 0,       // 1: also assume no hold / drain / ref_sync and assert no refresh error
    parameter PROG  = 0,       // 1: also assert that a request is served within WLIM cycles
    parameter WLIM  = 14,
    parameter DRP   = 0,       // 1: drain stays high once raised; all banks must be idle within WLIM cycles
    parameter REACH = 0
) (
    input wire         clk,
    input wire         rst_n,
    input wire         req_valid,
    input wire         req_write,
    input wire [3:0]   req_bank,
    input wire [13:0]  req_row,
    input wire [6:0]   req_col,
    input wire         hold,
    input wire         ext_valid,
    input wire [4:0]   ext_cmd,
    input wire [3:0]   ext_bank,
    input wire [13:0]  ext_addr,
    input wire         drain,
    input wire         ref_sync,
    input wire         abi_enable,
    input wire         cke_n_in
);
    wire        req_ready, cke_n, cs_n, ras_n, cas_n, we_n, abi_n_ph1, abi_n_ph2;
    wire [8:0]  addr_ph1, addr_ph2;
    wire        cmd_valid, busy, req_done, all_idle, err_bank, err_timing, err_enc, err_refresh;
    wire [4:0]  cmd, ref_debt;
    wire [3:0]  cmd_bank;
    wire [13:0] cmd_addr;
    wire [15:0] bank_idle;

    gddr5_ctrl_core #(
        .AUTO_PRECHARGE(AUTO_PRECHARGE), .TRCDRD(TRCDRD), .TRCDWR(TRCDWR), .TRAS(TRAS),
        .TRC(TRC), .TRP(TRP), .TRTP(TRTP), .TW2PRE(TW2PRE), .TRFCPB(TRFCPB),
        .REFRESH_EN(REFRESH_EN), .TREFI(TREFI), .MAX_DEBT(MAX_DEBT),
        .URGENT_DEBT(URGENT_DEBT), .TRFC(TRFC), .BG_ENABLE(BG_ENABLE),
        .GROUP_LSB(GROUP_LSB), .TRRDS(TRRDS), .TRRDL(TRRDL), .TFAW(TFAW), .T32AW(T32AW),
        .TCCDS(TCCDS), .TCCDL(TCCDL), .TW2RS(TW2RS), .TW2RL(TW2RL), .TRTW(TRTW),
        .TPPD(TPPD)
    ) dut (
        .clk(clk), .rst_n(rst_n), .req_valid(req_valid), .req_ready(req_ready),
        .req_write(req_write), .req_bank(req_bank), .req_row(req_row), .req_col(req_col),
        .hold(hold), .ext_valid(ext_valid), .ext_cmd(ext_cmd), .ext_bank(ext_bank),
        .ext_addr(ext_addr), .drain(drain), .ref_sync(ref_sync), .abi_enable(abi_enable),
        .cke_n_in(cke_n_in), .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n),
        .we_n(we_n), .addr_ph1(addr_ph1), .addr_ph2(addr_ph2), .abi_n_ph1(abi_n_ph1),
        .abi_n_ph2(abi_n_ph2), .cmd_valid(cmd_valid), .cmd(cmd), .cmd_bank(cmd_bank),
        .cmd_addr(cmd_addr), .busy(busy), .req_done(req_done), .bank_idle(bank_idle),
        .all_idle(all_idle), .err_bank(err_bank), .err_timing(err_timing),
        .err_enc(err_enc), .ref_debt(ref_debt), .err_refresh(err_refresh));

    reg p_drain, p_sync;
    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    generate
        if (EXT == 0) begin : g_noext
            always @(*) assume (!ext_valid);
        end else begin : g_ext
            always @(*) if (ext_valid) assume (hold && all_idle && ext_cmd <= 5'd18);
        end
        if (DRP != 0) begin : g_drp
            always @(*) assume (!hold);
            always @(posedge clk) if (f_valid && p_drain) assume (drain);
        end
        if (REFOK != 0) begin : g_refok
            always @(*) assume (!hold && !drain && !ref_sync);
        end
    endgenerate

    // ---- encoder wiring: a second encoder fed from the observation ports ---------------
    // The encoder itself is proved in formal/cmd_enc; this only shows that the core
    // gives it the command that is on the bus, and its two controls, unchanged.
    wire        x_cke_n, x_cs_n, x_ras_n, x_cas_n, x_we_n, x_abi1, x_abi2, x_err;
    wire [8:0]  x_a1, x_a2;
    gddr5_cmd_enc #(.HAS_A12A13(1), .ABI_MAX_LOW(5)) ref_enc (
        .clk(clk), .rst_n(rst_n), .cmd_valid(cmd_valid), .cmd(cmd), .bank(cmd_bank),
        .addr(cmd_addr), .mask_valid(1'b0), .mask(16'd0), .abi_enable(abi_enable), .cke_n_in(cke_n_in),
        .cke_n(x_cke_n), .cs_n(x_cs_n), .ras_n(x_ras_n), .cas_n(x_cas_n), .we_n(x_we_n),
        .addr_ph1(x_a1), .addr_ph2(x_a2), .abi_n_ph1(x_abi1), .abi_n_ph2(x_abi2), .cmd_err(x_err));
    always @(posedge clk) if (f_valid) begin
        assert (cke_n == x_cke_n && cs_n == x_cs_n && ras_n == x_ras_n && cas_n == x_cas_n &&
                we_n == x_we_n && addr_ph1 == x_a1 && addr_ph2 == x_a2 &&
                abi_n_ph1 == x_abi1 && abi_n_ph2 == x_abi2 && err_enc == x_err);
    end

    // ---- monitor ---------------------------------------------------------------
    (* anyconst *) wire [3:0] B;
    localparam [4:0] CAP = 5'd31;
    function [4:0] inc; input [4:0] x; begin inc = (x == CAP) ? CAP : x + 5'd1; end endfunction

    wire c_act  = cmd_valid && !ext_valid && cmd == `GDDR5_CMD_ACT;
    wire c_rd   = cmd_valid && !ext_valid && (cmd == `GDDR5_CMD_RD  || cmd == `GDDR5_CMD_RDA);
    wire c_wr   = cmd_valid && !ext_valid && (cmd == `GDDR5_CMD_WOM || cmd == `GDDR5_CMD_WOMA);
    wire c_ap   = cmd_valid && !ext_valid && (cmd == `GDDR5_CMD_RDA || cmd == `GDDR5_CMD_WOMA);
    wire c_pre  = cmd_valid && !ext_valid && cmd == `GDDR5_CMD_PRE;
    wire c_pall = cmd_valid && !ext_valid && cmd == `GDDR5_CMD_PREALL;
    wire c_ref  = cmd_valid && !ext_valid && cmd == `GDDR5_CMD_REF;
    wire c_any  = cmd_valid && !ext_valid;
    wire on_b   = (cmd_bank == B);
    wire [1:0] g = cmd_bank[3:2];

    reg        m_open, m_ap;
    reg [13:0] m_row;
    reg [4:0]  sa, sp, sr, sw, s_ref, s_ppd, ap_cd;
    reg [4:0]  s_rd_any_dummy;
    reg [19:0] age_act, age_rd, age_wr;       // per bank group, 5 bits each
    reg [4:0]  f0, f1, f2, f3;                // ages of the last four ACTIVEs
    integer k;

    // cycles from the column command to the cycle the auto-precharge starts, less one:
    // the later of tRTP / write-to-precharge and what is left of tRAS
    function [4:0] ap_wait; input [4:0] since_act; input [4:0] col_gap; reg [4:0] a;
        begin
            a = (TRAS > since_act) ? (TRAS - since_act) : 5'd0;
            ap_wait = (col_gap > a) ? col_gap : a;
            if (ap_wait != 5'd0) ap_wait = ap_wait - 5'd1;   // the precharge starts that cycle
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            m_open <= 1'b0; m_ap <= 1'b0; m_row <= 14'd0;
            sa <= CAP; sp <= CAP; sr <= CAP; sw <= CAP; s_ref <= CAP; s_ppd <= CAP; ap_cd <= 5'd0;
            age_act <= {4{CAP}}; age_rd <= {4{CAP}}; age_wr <= {4{CAP}};
            f0 <= CAP; f1 <= CAP; f2 <= CAP; f3 <= CAP;
        end else begin
            sa <= inc(sa); sp <= inc(sp); sr <= inc(sr); sw <= inc(sw);
            s_ref <= inc(s_ref); s_ppd <= inc(s_ppd);
            for (k = 0; k < 4; k = k + 1) begin
                age_act[5*k +: 5] <= inc(age_act[5*k +: 5]);
                age_rd [5*k +: 5] <= inc(age_rd [5*k +: 5]);
                age_wr [5*k +: 5] <= inc(age_wr [5*k +: 5]);
            end
            f0 <= inc(f0); f1 <= inc(f1); f2 <= inc(f2); f3 <= inc(f3);
            if (m_ap) begin
                if (ap_cd == 5'd0) begin m_ap <= 1'b0; sp <= 5'd1; end
                else ap_cd <= ap_cd - 5'd1;
            end
            if (c_act) begin
                age_act[5*g +: 5] <= 5'd1;
                f0 <= 5'd1; f1 <= inc(f0); f2 <= inc(f1); f3 <= inc(f2);
            end
            if (c_act && on_b) begin m_open <= 1'b1; m_row <= cmd_addr; sa <= 5'd1; end
            if (c_rd) begin
                age_rd[5*g +: 5] <= 5'd1;
                if (on_b) begin
                    sr <= 5'd1;
                    if (c_ap) begin m_open <= 1'b0; m_ap <= 1'b1; ap_cd <= ap_wait(sa, TRTP); end
                end
            end
            if (c_wr) begin
                age_wr[5*g +: 5] <= 5'd1;
                if (on_b) begin
                    sw <= 5'd1;
                    if (c_ap) begin m_open <= 1'b0; m_ap <= 1'b1; ap_cd <= ap_wait(sa, TW2PRE); end
                end
            end
            if (c_pre || c_pall) s_ppd <= 5'd1;
            if ((c_pre && on_b) || c_pall) begin
                if (m_open) begin m_open <= 1'b0; sp <= 5'd1; end
            end
            if (c_ref) s_ref <= 5'd1;
        end
    end

    // required spacing between group g and group h for a pair of the same kind
    function [4:0] need_ccd; input [1:0] h; input [1:0] gg;
        begin need_ccd = (BG_ENABLE != 0 && h == gg) ? TCCDL : TCCDS; end endfunction
    function [4:0] need_rrd; input [1:0] h; input [1:0] gg;
        begin need_rrd = (BG_ENABLE != 0 && h == gg) ? TRRDL : TRRDS; end endfunction
    function [4:0] need_w2r; input [1:0] h; input [1:0] gg;
        begin need_w2r = (BG_ENABLE != 0 && h == gg) ? TW2RL : TW2RS; end endfunction

    reg ok_rrd, ok_ccd_rd, ok_ccd_wr, ok_w2r, ok_r2w;
    integer h;
    always @(*) begin
        ok_rrd = 1'b1; ok_ccd_rd = 1'b1; ok_ccd_wr = 1'b1; ok_w2r = 1'b1; ok_r2w = 1'b1;
        for (h = 0; h < 4; h = h + 1) begin
            if (age_act[5*h +: 5] < need_rrd(h[1:0], g)) ok_rrd = 1'b0;
            if (age_rd [5*h +: 5] < need_ccd(h[1:0], g)) ok_ccd_rd = 1'b0;
            if (age_wr [5*h +: 5] < need_ccd(h[1:0], g)) ok_ccd_wr = 1'b0;
            if (age_wr [5*h +: 5] < need_w2r(h[1:0], g)) ok_w2r = 1'b0;
            if (age_rd [5*h +: 5] < TRTW)               ok_r2w = 1'b0;
        end
    end

    wire b_closed_ready = !m_open && !m_ap && (sp >= TRP) && (sa >= TRC);
    wire pre_ok_b = m_open && (sa >= TRAS) && (sr >= TRTP) && (sw >= TW2PRE);
    wire after_ref = (s_ref >= TRFC) || (REFRESH_EN == 0);

    // ---- request tracking ----------------------------------------------------------
    reg        r_have, r_wr;
    reg [3:0]  r_bank;
    reg [13:0] r_row;
    reg [6:0]  r_col;
    always @(posedge clk) begin
        if (!rst_n) r_have <= 1'b0;
        else if (req_valid && req_ready) begin
            r_have <= 1'b1; r_wr <= req_write; r_bank <= req_bank; r_row <= req_row; r_col <= req_col;
        end else if (req_done) r_have <= 1'b0;
    end

    // progress: with nothing holding the bus, a request is served within WLIM cycles
    reg [5:0] dcnt;
    always @(posedge clk) begin
        p_drain <= drain; p_sync <= ref_sync;
        if (!rst_n || !drain) dcnt <= 6'd0; else if (dcnt != 6'd63) dcnt <= dcnt + 6'd1;
    end
    reg [5:0] stall;
    always @(posedge clk) begin
        if (!rst_n || !r_have || req_done) stall <= 6'd0;
        else if (stall != 6'd63) stall <= stall + 6'd1;
    end

    reg        p_rst_n, p_valid;
    reg [4:0]  p_cmd;
    always @(posedge clk) begin p_rst_n <= rst_n; p_valid <= cmd_valid; p_cmd <= cmd; end

    always @(posedge clk) if (f_valid) begin
        assert (!err_bank && !err_timing && !err_enc);

        if (c_any) assert (cmd == `GDDR5_CMD_ACT || cmd == `GDDR5_CMD_RD || cmd == `GDDR5_CMD_RDA ||
                           cmd == `GDDR5_CMD_WOM || cmd == `GDDR5_CMD_WOMA || cmd == `GDDR5_CMD_PRE ||
                           cmd == `GDDR5_CMD_PREALL || cmd == `GDDR5_CMD_REF);
        if (c_rd || c_wr) assert ((AUTO_PRECHARGE != 0) == c_ap);

        // another sequencer owns the bus (`hold`) or the controller is draining
        if (hold && !ext_valid) assert (!cmd_valid);
        if (drain) assert (!c_act && !c_rd && !c_wr && !c_pre);
        // REFRESH and PRECHARGE ALL are never in the same cycle as a scheduler command
        // (one command per cycle is the bus itself; the model of each is above)
        // ACTIVE
        if (c_act) begin
            assert (ok_rrd);
            assert (f3 >= TFAW);
            assert (after_ref);
        end
        if (c_act && on_b) assert (b_closed_ready);
        // READ / WRITE
        if (c_rd && on_b) assert (m_open && sa >= TRCDRD);
        if (c_wr && on_b) assert (m_open && sa >= TRCDWR);
        if (c_rd) begin assert (ok_ccd_rd); assert (ok_w2r); assert (after_ref); end
        if (c_wr) begin assert (ok_ccd_wr); assert (ok_r2w); assert (after_ref); end
        // PRECHARGE
        if (c_pre && on_b) assert (pre_ok_b);
        if (c_pall && m_open) assert (pre_ok_b);
        if (c_pre || c_pall) begin assert (s_ppd >= TPPD); assert (after_ref); end
        // REFRESH
        if (c_ref) begin
            assert (b_closed_ready);
            assert (after_ref);
        end

        // requests
        assert (busy == r_have);
        if (req_done) begin
            assert (r_have && cmd_valid && cmd_bank == r_bank && cmd_addr[6:0] == r_col);
            assert (r_wr ? c_wr : c_rd);
            if (r_bank == B) assert (m_open && m_row == r_row);
        end
        if (c_rd || c_wr) assert (req_done);
        if (req_done) assert (!hold && !drain && !ext_valid);

        // the other banks' state is summarised by all_idle
        if (all_idle && rst_n) assert (!m_open && !m_ap && sp >= TRP && sa >= TRC && after_ref);

        // pins, one cycle after the command
        if (p_rst_n) begin
            if (!p_valid) assert (cs_n);
            if (p_valid && p_cmd == `GDDR5_CMD_ACT)   assert (!cs_n && !ras_n &&  cas_n &&  we_n);
            if (p_valid && (p_cmd == `GDDR5_CMD_RD || p_cmd == `GDDR5_CMD_RDA))
                                                      assert (!cs_n &&  ras_n && !cas_n &&  we_n);
            if (p_valid && (p_cmd == `GDDR5_CMD_WOM || p_cmd == `GDDR5_CMD_WOMA))
                                                      assert (!cs_n &&  ras_n && !cas_n && !we_n);
            if (p_valid && (p_cmd == `GDDR5_CMD_PRE || p_cmd == `GDDR5_CMD_PREALL))
                                                      assert (!cs_n && !ras_n &&  cas_n && !we_n);
            if (p_valid && p_cmd == `GDDR5_CMD_REF)   assert (!cs_n && !ras_n && !cas_n &&  we_n);
        end

        if (PROG != 0) assert (stall < WLIM);
        if (DRP != 0 && rst_n) assert (dcnt < WLIM || all_idle);
        if (REFOK != 0 && REFRESH_EN != 0) assert (!err_refresh);
        if (REFRESH_EN == 0) assert (!err_refresh && ref_debt == 5'd0);
        // while the refresh pause is high the debt stays zero
        if (p_rst_n && p_sync) assert (ref_debt == 5'd0);

        // external command: on the bus as given, alone
        if (ext_valid) begin
            assert (cmd_valid && cmd == ext_cmd && cmd_bank == ext_bank && cmd_addr == ext_addr);
            assert (!req_done);
        end
    end

    // ---- reachability ----------------------------------------------------------------
    //   1: ACTIVE   2: READ   3: WRITE   4: PRECHARGE   5: PRECHARGE ALL   6: REFRESH
    //   7: a row hit (READ right after a previous READ of the same row)   8: external command
    wire [9:0] reach_cond;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = c_act;
    assign reach_cond[2] = c_rd;
    assign reach_cond[3] = c_wr;
    assign reach_cond[4] = c_pre;
    assign reach_cond[5] = c_pall;
    assign reach_cond[6] = c_ref;
    assign reach_cond[7] = c_rd && sr < 5'd8 && sa < 5'd8;
    assign reach_cond[8] = ext_valid && cmd_valid;
    assign reach_cond[9] = c_ap;
    always @(posedge clk) if (f_valid && REACH != 0 && REACH < 10) assert (!reach_cond[REACH]);
endmodule
