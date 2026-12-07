`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_power_formal - formal wrapper for the power-down / self-refresh manager
//
// Drives gddr5_power with free en, req_pd, req_sr, ref_due, train_done, all_idle,
// obs_valid, obs_cmd (all 32 values) and, after the first cycle, rst_n. The only
// assumption is a reset in the first cycle.
//
// A specification model follows the sequence in the module header. It differs
// from the RTL in how it counts: every wait is "cycles already spent in the state"
// (an up counter), and the read and write quiet times are "cycles since the last
// READ / WRITE" instead of down counters. The READ and WRITE commands are told
// apart by their numeric codes, not by the RTL's list. All outputs are compared
// every cycle.
//
// Rules checked as well, with their own counters (not the model's):
//   - CKE# goes high only after a quiet bus: all banks idle, no command on the bus
//     and the READ and WRITE times (tRDSRE, tWRSRE) elapsed the cycle before;
//   - CKE# stays high at least tPD (power-down) or tCKSRE + tCKSRX (self-refresh),
//     and never less than tCKE, plus the entry cycle;
//   - CKE# stays low at least tCKE after an exit; the REFRESH after a self-refresh
//     exit comes exactly max(tXSNRW, tCKE) cycles after CKE# falls;
//   - SRE goes out only with CKE# high, REFRESH only with CKE# low;
//   - `hold` is high from the entry cycle to the end of the exit sequence, and
//     `drain` only while draining;
//   - `ref_sync` only in self-refresh sequences.
// Verilog-2005.   -DCOVER_ALL : not used. REACH = K: see the end of the file.
// -----------------------------------------------------------------------------
module gddr5_power_formal #(
    parameter TCKE     = 2,
    parameter TCKSRE   = 2,
    parameter TCKSRX   = 2,
    parameter TPD      = 3,
    parameter TXPN     = 3,
    parameter TXSNRW   = 4,
    parameter TRFC     = 3,
    parameter TRDSRE   = 2,
    parameter TWRSRE   = 3,
    parameter TRAIN_EN = 0,
    parameter TRAIN_PD = 0,
    parameter REACH    = 0
) (
    input wire       clk,
    input wire       rst_n,
    input wire       en,
    input wire       req_pd,
    input wire       req_sr,
    input wire       ref_due,
    input wire       train_done,
    input wire       all_idle,
    input wire       obs_valid,
    input wire [4:0] obs_cmd
);
    wire       cke_n, pm_valid, drain, hold, ref_sync, in_pd, in_sr, need_train, busy;
    wire [4:0] pm_cmd;

    gddr5_power #(.TCKE(TCKE), .TCKSRE(TCKSRE), .TCKSRX(TCKSRX), .TPD(TPD), .TXPN(TXPN),
                  .TXSNRW(TXSNRW), .TRFC(TRFC), .TRDSRE(TRDSRE), .TWRSRE(TWRSRE),
                  .TRAIN_EN(TRAIN_EN), .TRAIN_PD(TRAIN_PD)) dut (
        .clk(clk), .rst_n(rst_n), .en(en), .req_pd(req_pd), .req_sr(req_sr),
        .ref_due(ref_due), .train_done(train_done), .all_idle(all_idle),
        .obs_valid(obs_valid), .obs_cmd(obs_cmd),
        .cke_n(cke_n), .pm_valid(pm_valid), .pm_cmd(pm_cmd), .drain(drain), .hold(hold),
        .ref_sync(ref_sync), .in_pd(in_pd), .in_sr(in_sr), .need_train(need_train),
        .busy(busy));

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    // ---- constants (times in cycles; a wait of N takes at least one cycle) --------------
    localparam D_PD  = (TPD > TCKE) ? TPD : TCKE;
    localparam D_SR  = (TCKE > TCKSRE + TCKSRX) ? TCKE : TCKSRE + TCKSRX;
    localparam W_XPN = (TXPN > TCKE) ? TXPN : TCKE;
    localparam W_XSR = (TXSNRW > TCKE) ? TXSNRW : TCKE;
    localparam N_PD  = (D_PD  > 1) ? D_PD  : 1;
    localparam N_SR  = (D_SR  > 1) ? D_SR  : 1;
    localparam N_XPN = (W_XPN > 1) ? W_XPN : 1;
    localparam N_XSR = (W_XSR > 1) ? W_XSR : 1;
    localparam N_RFC = (TRFC  > 1) ? TRFC  : 1;
    localparam N_RD  = (TRDSRE > 1) ? TRDSRE : 1;
    localparam N_WR  = (TWRSRE > 1) ? TWRSRE : 1;

    // ---- model ------------------------------------------------------------------------------
    localparam [3:0] M_OFF = 4'd0, M_ACT = 4'd1, M_DRAIN = 4'd2, M_ENTRY = 4'd3, M_PD = 4'd4,
                     M_SR = 4'd5, M_XPD = 4'd6, M_XSR = 4'd7, M_REF = 4'd8, M_RFC = 4'd9,
                     M_TRAIN = 4'd10;
    reg [3:0] m_st;
    reg       m_sr;               // the mode latched when the drain starts
    reg [7:0] m_age;              // cycles already spent in the state
    reg [7:0] m_srd, m_swr;       // cycles since the last READ / WRITE (saturating)

    wire m_rd = obs_valid && (obs_cmd == 5'd4 || obs_cmd == 5'd5 || obs_cmd == 5'd12);
    wire m_wr = obs_valid && ((obs_cmd >= 5'd6 && obs_cmd <= 5'd11) || obs_cmd == 5'd13);
    wire m_quiet = (m_srd >= N_RD) && (m_swr >= N_WR) && all_idle && !obs_valid;
    wire m_want  = req_sr || (req_pd && !ref_due);

    reg [3:0] m_nx;               // next state
    reg       m_nsr;
    always @(*) begin
        m_nx = m_st; m_nsr = m_sr;
        case (m_st)
            M_OFF:   if (en) m_nx = M_ACT;
            M_ACT:   if (m_want) begin m_nx = M_DRAIN; m_nsr = req_sr; end
            M_DRAIN: begin
                if (!m_sr && req_sr) m_nsr = 1'b1;
                else if (m_sr ? !req_sr : !req_pd) m_nx = M_ACT;
                else if (m_quiet && (m_sr || !ref_due)) m_nx = M_ENTRY;
            end
            M_ENTRY: m_nx = m_sr ? M_SR : M_PD;
            M_PD:    if (m_age + 1 >= N_PD && (!req_pd || ref_due || req_sr)) m_nx = M_XPD;
            M_SR:    if (m_age + 1 >= N_SR && !req_sr) m_nx = M_XSR;
            M_XPD:   if (m_age + 1 >= N_XPN) m_nx = (TRAIN_EN != 0 && TRAIN_PD != 0) ? M_TRAIN : M_ACT;
            M_XSR:   if (m_age + 1 >= N_XSR) m_nx = M_REF;
            M_REF:   m_nx = M_RFC;
            M_RFC:   if (m_age + 1 >= N_RFC) m_nx = (TRAIN_EN != 0) ? M_TRAIN : M_ACT;
            M_TRAIN: if (train_done) m_nx = M_ACT;
            default: m_nx = M_OFF;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            m_st <= M_OFF; m_sr <= 1'b0; m_age <= 8'd0; m_srd <= 8'hFF; m_swr <= 8'hFF;
        end else begin
            m_st  <= m_nx;
            m_sr  <= m_nsr;
            m_age <= (m_nx != m_st) ? 8'd0 : ((m_age == 8'hFF) ? 8'hFF : m_age + 8'd1);
            m_srd <= m_rd ? 8'd1 : ((m_srd == 8'hFF) ? 8'hFF : m_srd + 8'd1);
            m_swr <= m_wr ? 8'd1 : ((m_swr == 8'hFF) ? 8'hFF : m_swr + 8'd1);
        end
    end

    wire e_cke   = (m_st == M_ENTRY) || (m_st == M_PD) || (m_st == M_SR);
    wire e_pmv   = ((m_st == M_ENTRY) && m_sr) || (m_st == M_REF);
    wire [4:0] e_pmc = (m_st == M_REF) ? `GDDR5_CMD_REF : `GDDR5_CMD_SRE;
    wire e_drain = (m_st == M_DRAIN);
    wire e_hold  = (m_st != M_OFF) && (m_st != M_ACT) && (m_st != M_DRAIN);
    wire e_sync  = m_sr && (m_st == M_ENTRY || m_st == M_SR || m_st == M_XSR ||
                            m_st == M_REF || m_st == M_RFC);
    wire e_busy  = (m_st != M_OFF) && (m_st != M_ACT);

    always @(posedge clk) if (f_valid) begin
        assert (cke_n    == e_cke);
        assert (pm_valid == e_pmv);
        if (e_pmv) assert (pm_cmd == e_pmc);
        assert (drain    == e_drain);
        assert (hold     == e_hold);
        assert (ref_sync == e_sync);
        assert (in_pd    == (m_st == M_PD));
        assert (in_sr    == (m_st == M_SR));
        assert (need_train == (m_st == M_TRAIN));
        assert (busy     == e_busy);
    end

    // ---- rules with their own counters ------------------------------------------------------------
    reg        mode_was_sr, ref_due_p, p_sr_d, p_in_pd;
    reg        p_rst_n, p_cke_n, p_all_idle, p_obs_valid, p_drain, p_sr_mode;
    reg [7:0]  p_srd, p_swr;
    reg [7:0]  hi_len, lo_len;          // cycles CKE# has been high / low (saturating)
    reg [7:0]  s_srd, s_swr;            // cycles since the last READ / WRITE, own copy
    wire       o_rd = obs_valid && (obs_cmd == `GDDR5_CMD_RD || obs_cmd == `GDDR5_CMD_RDA ||
                                    obs_cmd == `GDDR5_CMD_RDTR);
    wire       o_wr = obs_valid && (obs_cmd == `GDDR5_CMD_WOM || obs_cmd == `GDDR5_CMD_WOMA ||
                                    obs_cmd == `GDDR5_CMD_WSM || obs_cmd == `GDDR5_CMD_WSMA ||
                                    obs_cmd == `GDDR5_CMD_WDM || obs_cmd == `GDDR5_CMD_WDMA ||
                                    obs_cmd == `GDDR5_CMD_WRTR);
    always @(posedge clk) begin
        p_rst_n <= rst_n; p_cke_n <= cke_n; p_all_idle <= all_idle; p_obs_valid <= obs_valid;
        p_drain <= drain; p_srd <= s_srd; p_swr <= s_swr; p_sr_mode <= in_sr;
        if (!rst_n) begin
            hi_len <= 8'd0; lo_len <= 8'hFF; s_srd <= 8'hFF; s_swr <= 8'hFF;
        end else begin
            hi_len <= cke_n ? ((hi_len == 8'hFF) ? 8'hFF : hi_len + 8'd1) : 8'd0;
            lo_len <= cke_n ? 8'd0 : ((lo_len == 8'hFF) ? 8'hFF : lo_len + 8'd1);
            s_srd  <= o_rd ? 8'd1 : ((s_srd == 8'hFF) ? 8'hFF : s_srd + 8'd1);
            s_swr  <= o_wr ? 8'd1 : ((s_swr == 8'hFF) ? 8'hFF : s_swr + 8'd1);
        end
    end

    wire okx  = f_valid && p_rst_n;
    wire rise = cke_n && !p_cke_n;
    wire fall = !cke_n && p_cke_n;

    always @(posedge clk) if (okx) begin
        // entry only from a quiet bus
        if (rise) begin
            assert (p_drain && p_all_idle && !p_obs_valid);
            assert (p_srd >= N_RD && p_swr >= N_WR);
        end
        // CKE# high for long enough, then low for long enough
        if (fall) begin
            assert (hi_len >= (mode_was_sr ? N_SR : N_PD) + 1);
        end
        if (rise) assert (lo_len >= TCKE);
        // commands
        if (pm_valid && pm_cmd == `GDDR5_CMD_SRE) assert (cke_n);
        if (pm_valid && pm_cmd == `GDDR5_CMD_REF) begin
            assert (!cke_n);
            assert (lo_len == N_XSR);
        end
        assert (!(pm_valid && pm_cmd != `GDDR5_CMD_SRE && pm_cmd != `GDDR5_CMD_REF));
        // the other outputs
        assert (hold == (busy && !drain));
        assert (!drain || busy);
        if (ref_sync) assert (busy);
        if (cke_n) assert (hold && busy && !drain);
    end
    // which kind of high phase just ended
    always @(posedge clk) begin
        if (!rst_n) mode_was_sr <= 1'b0;
        else if (in_sr) mode_was_sr <= 1'b1;
        else if (in_pd) mode_was_sr <= 1'b0;
    end

    // ---- reachability --------------------------------------------------------------------------------
    // REACH = K asserts that condition K never happens; the task is expected to
    // FAIL, and the failure shows the condition can be reached (see power.sby).
    //   1: power-down entered     2: self-refresh entered     3: REFRESH sent
    //   4: training state reached 5: drain withdrawn (back to idle without entry)
    //   6: power-down left because a refresh is due           7: drain upgraded to self-refresh
    wire [7:0] reach_cond;
    always @(posedge clk) p_in_pd <= in_pd;
    assign reach_cond[0] = 1'b0;
    assign reach_cond[1] = in_pd;
    assign reach_cond[2] = in_sr;
    assign reach_cond[3] = pm_valid && pm_cmd == `GDDR5_CMD_REF;
    assign reach_cond[4] = need_train;
    assign reach_cond[5] = p_drain && !drain && !cke_n && !hold && busy == 1'b0 && p_rst_n;
    assign reach_cond[6] = p_in_pd && !in_pd && ref_due_p;
    assign reach_cond[7] = drain && m_sr && !p_sr_d;
    always @(posedge clk) begin ref_due_p <= ref_due; p_sr_d <= drain && m_sr; end
    always @(posedge clk) if (f_valid && REACH != 0) assert (!reach_cond[REACH]);
endmodule
