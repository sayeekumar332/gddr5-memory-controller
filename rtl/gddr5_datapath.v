`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_datapath - write-data queue and DQ timing, read-data return (phase 1)
//
// Sits beside gddr5_ctrl_top and watches the command it issues (cmd_valid, cmd).
// It does not decide anything about commands; it only moves data.
//
// Host word: DW bits = one burst (BL8 x 32 DQ = 256). On the DQ side a burst takes two
// clock cycles of HALF = DW/2 bits (four beats of 32 pins per cycle), low half first.
//
// Write: the host word is queued when the request is accepted (wpush). The column
//   command pops it when it issues; the word then travels WL cycles and leaves on
//   dq_wdata in two cycles. Writes are in order, as the scheduler issues them.
// Read: the device returns data CL cycles after the command, in two cycles. The two
//   halves are assembled into r_data and r_valid pulses for one cycle after the second
//   half. Reads return in order, so no tag is needed.
//
// Timing convention (cycle level, not pin accurate): the command is seen in cycle T
// (cmd_valid), its pins are on the device in cycle T+1 (the encoder registers them), and
// WL / CL count from that cycle: the first write half is on dq_wdata in cycle T+1+WL,
// the first read half is expected on dq_rdata in cycle T+1+CL.
//
// Phase 2a (parameters WDBI, RDBI, CRC_W, CRC_R, all 0 by default = phase 1 behaviour):
//   DBI (JESD212C.01 7.11): per byte, more than four 0 bits -> the byte is inverted and DBI_n
//     is driven low. The controller encodes writes (dq_wdbi) and decodes reads (dq_rdbi).
//     Bit (beat*4 + lane) of a 16-bit DBI vector is the DBI_n level of that byte in the cycle's
//     beat (four beats per cycle); the 32-bit vector inside the module covers the burst.
//   CRC / EDC (7.12): per byte lane, CRC-8 (x^8+x^2+x+1, seed 0) over 72 bits = 8 DQ x 8 beats
//     and DBI_n x 8 beats as they are on the bus (write: the encoded data; read: as received).
//     DBI_n counts as all ones when DBI is off for that direction. The device returns each
//     lane's CRC on EDC over two cycles, X0..X3 then X4..X7, EDC bit (beat*4 + lane); the
//     controller compares it with its own CRC (crc_werr, crc_rerr, pulses). Write EDC starts
//     WL+CRCWL cycles and read EDC CL+CRCRL cycles after the command (same counting as WL and
//     CL). The data path only reports a mismatch; it does not retry.
//   The mask commands (WSM, WDM) do not change the CRC (7.12) and are not issued yet.
// Not included: write masks, read/write training data, EDC hold pattern checks.
// Checks (one-cycle pulses): write command with no queued word; push into a full queue;
// read half missing in its window; dq_rvalid outside a window; write and read EDC bursts in
// the same cycle (err_edc_clash, only with both CRCs on).
// Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_datapath #(
    parameter DW    = 256,
    parameter WL    = 5,       // >= 1
    parameter CL    = 17,      // >= 1
    parameter DEPTH = 8,
    parameter WDBI  = 0,       // write DBI on (MR1 A9)
    parameter RDBI  = 0,       // read DBI on (MR1 A8)
    parameter CRC_W = 0,       // write CRC check on (MR4 A10 = 0)
    parameter CRC_R = 0,       // read CRC check on (MR4 A9 = 0)
    parameter CRCWL = 8,       // 7 to 14
    parameter CRCRL = 3        // 0 to 4
) (
    input  wire          clk,
    input  wire          rst_n,

    // host side
    input  wire          wpush,          // a write request was accepted this cycle
    input  wire [DW-1:0] wdata,
    output wire [15:0]   wlevel,
    output reg           r_valid,        // pulses once per read, with r_data
    output reg  [DW-1:0] r_data,

    // command issued by the controller (before encoding)
    input  wire          cmd_valid,
    input  wire [4:0]    cmd,

    // DQ bus
    output wire          dq_wvalid,
    output wire [DW/2-1:0] dq_wdata,
    input  wire          dq_rvalid,
    input  wire [DW/2-1:0] dq_rdata,
    output wire [15:0]   dq_wdbi,        // DBI_n of the write half on dq_wdata (all ones when WDBI = 0)
    input  wire [15:0]   dq_rdbi,        // DBI_n of the read half on dq_rdata (ignored when RDBI = 0)
    input  wire [15:0]   edc,            // EDC pins, bit beat*4 + lane (read every cycle)

    output reg           err_wunderflow,
    output reg           err_woverflow,
    output reg           err_rmissing,
    output reg           err_runexpected,
    output reg           crc_werr,       // write CRC from the device differs from the controller's
    output reg           crc_rerr,       // read CRC from the device differs from the controller's
    output reg           err_edc_clash
);
    localparam HALF = DW / 2;
    localparam WCL  = CRC_W ? WL + CRCWL + 2 : 1;   // write CRC pipeline depth (stage index of the compare)
    localparam RCL  = CRC_R ? CRCRL : 0;            // read CRC pipeline depth
    // Last bit of the issue-marker shift registers that is used: with a CRC off nothing past the data
    // window is kept (an unused tail bit would be a dangling flop). WEDC / REDC: first EDC cycle.
    localparam WTOP = CRC_W ? WL + CRCWL + 1 : WL;
    localparam RTOP = CRC_R ? CL + CRCRL + 1 : CL + 1;
    localparam WEDC = CRC_W ? WL + CRCWL : 0;
    localparam REDC = CRC_R ? CL + CRCRL : 0;

    // DBI: 256-bit word -> bus bits, DBI_n bits (bit beat*4 + lane)
    function [DW-1:0] dbi_bus;
        input [DW-1:0] w;
        integer t, l, k, z;
        reg [7:0] b;
        begin
            for (t = 0; t < 8; t = t + 1)
                for (l = 0; l < 4; l = l + 1) begin
                    b = w[t*32 + l*8 +: 8];
                    z = 0;
                    for (k = 0; k < 8; k = k + 1)
                        if (!b[k]) z = z + 1;
                    dbi_bus[t*32 + l*8 +: 8] = (z > 4) ? ~b : b;
                end
        end
    endfunction

    function [31:0] dbi_n;
        input [DW-1:0] w;
        integer t, l, k, z;
        reg [7:0] b;
        begin
            for (t = 0; t < 8; t = t + 1)
                for (l = 0; l < 4; l = l + 1) begin
                    b = w[t*32 + l*8 +: 8];
                    z = 0;
                    for (k = 0; k < 8; k = k + 1)
                        if (!b[k]) z = z + 1;
                    dbi_n[t*4 + l] = !(z > 4);
                end
        end
    endfunction

    function [DW-1:0] dbi_dec;
        input [DW-1:0] bus;
        input [31:0]   n;
        integer t, l;
        begin
            for (t = 0; t < 8; t = t + 1)
                for (l = 0; l < 4; l = l + 1)
                    dbi_dec[t*32 + l*8 +: 8] = n[t*4 + l] ? bus[t*32 + l*8 +: 8] : ~bus[t*32 + l*8 +: 8];
        end
    endfunction

    // CRC of the four lanes (lane l in bits 8l+7:8l). Message bit D[k*8+t] = DQ k of the lane in
    // beat t, D[64+t] = DBI_n in beat t; the first serial bit is D[71]; seed 0.
    function [31:0] crc4;
        input [DW-1:0] bus;
        input [31:0]   n;
        integer t, k, l, i;
        reg [71:0] d;
        reg [7:0]  c;
        reg        fb;
        begin
            for (l = 0; l < 4; l = l + 1) begin
                for (t = 0; t < 8; t = t + 1) begin
                    for (k = 0; k < 8; k = k + 1)
                        d[k*8 + t] = bus[t*32 + l*8 + k];
                    d[64 + t] = n[t*4 + l];
                end
                c = 8'd0;
                for (i = 71; i >= 0; i = i - 1) begin
                    fb = c[7] ^ d[i];
                    c  = {c[6:0], 1'b0};
                    if (fb) c = c ^ 8'h07;
                end
                crc4[8*l +: 8] = c;
            end
        end
    endfunction

    // expected EDC pins of a CRC: cycle 0 carries X0..X3, cycle 1 X4..X7 (bit beat*4 + lane)
    function [15:0] edc_half;
        input [31:0] crc;
        input        second;
        integer b, l;
        begin
            for (b = 0; b < 4; b = b + 1)
                for (l = 0; l < 4; l = l + 1)
                    edc_half[b*4 + l] = crc[8*l + 4*second + b];
        end
    endfunction

    wire is_write = cmd_valid && (cmd >= 5'd6) && (cmd <= 5'd11);   // WOM .. WDMA
    wire is_read  = cmd_valid && ((cmd == 5'd4) || (cmd == 5'd5));  // RD, RDA

    // ---- write queue ------------------------------------------------------------
    wire          q_in_ready, q_out_valid;
    wire [DW-1:0] q_out;

    gddr5_req_fifo #(.WIDTH(DW), .DEPTH(DEPTH)) u_wq (
        .clk(clk), .rst_n(rst_n),
        .in_valid(wpush), .in_ready(q_in_ready), .in_data(wdata),
        .out_valid(q_out_valid), .out_ready(is_write), .out_data(q_out),
        .level(wlevel));

    // stage j holds the word during cycle T+1+j (stage 0: as queued, stages 1..WL: as on the
    // bus, i.e. DBI-encoded when WDBI); the first half leaves from stage WL, the second half
    // (kept in hd, hb) one cycle later. wv[j] marks a write issued in cycle T during cycle T+1+j.
    reg [WTOP:0]   wv;
    reg [DW-1:0]   wd [0:WL];
    reg [31:0]     wb [1:WL];
    reg [31:0]     wc [1:WCL];
    reg [WCL:1]    wcv;
    reg            hv;
    reg [HALF-1:0] hd;
    reg [15:0]     hb;
    integer        j;

    wire [DW-1:0] e_bus = WDBI ? dbi_bus(wd[0]) : wd[0];
    wire [31:0]   e_dbi = WDBI ? dbi_n(wd[0]) : 32'hFFFFFFFF;

    always @(posedge clk) begin
        if (!rst_n) begin
            wv  <= {(WTOP+1){1'b0}};
            wcv <= {WCL{1'b0}};
            hv  <= 1'b0;
            hd  <= {HALF{1'b0}};
            hb  <= 16'hFFFF;
        end else begin
            wv[0] <= is_write && q_out_valid;
            for (j = 1; j <= WTOP; j = j + 1)
                wv[j] <= wv[j-1];
            hv <= wv[WL];
            hd <= wd[WL][DW-1:HALF];
            hb <= wb[WL][31:16];
            wcv[1] <= wv[0];
            for (j = 2; j <= WCL; j = j + 1)
                wcv[j] <= wcv[j-1];
        end
    end

    always @(posedge clk) begin
        wd[0] <= q_out;
        wd[1] <= e_bus;
        wb[1] <= e_dbi;
        for (j = 2; j <= WL; j = j + 1) begin
            wd[j] <= wd[j-1];
            wb[j] <= wb[j-1];
        end
        wc[1] <= CRC_W ? crc4(e_bus, e_dbi) : 32'd0;
        for (j = 2; j <= WCL; j = j + 1)
            wc[j] <= wc[j-1];
    end

    assign dq_wvalid = wv[WL] || hv;
    assign dq_wdata  = hv ? hd : wd[WL][HALF-1:0];
    assign dq_wdbi   = hv ? hb : wb[WL][15:0];

    // ---- read return --------------------------------------------------------------
    reg [RTOP:0]   rp;       // bit j set during cycle T+1+j for a read issued in cycle T
    reg [HALF-1:0] r_lo;
    reg [15:0]     r_lob;
    wire first_win  = rp[CL];
    wire second_win = rp[CL+1];
    wire [DW-1:0] r_bus = {dq_rdata, r_lo};
    wire [31:0]   r_n   = RDBI ? {dq_rdbi, r_lob} : 32'hFFFFFFFF;

    reg [31:0]     rc  [0:RCL];   // expected read CRC; stage i is valid in cycle T+3+CL+i
    reg [RCL:0]    rcv;
    integer        i;

    always @(posedge clk) begin
        if (!rst_n) begin
            rp      <= {(RTOP+1){1'b0}};
            r_valid <= 1'b0;
            r_data  <= {DW{1'b0}};
            r_lo    <= {HALF{1'b0}};
            r_lob   <= 16'hFFFF;
            rcv     <= {(RCL+1){1'b0}};
        end else begin
            rp      <= {rp[RTOP-1:0], is_read};
            r_valid <= second_win && dq_rvalid;
            if (first_win && dq_rvalid) begin
                r_lo  <= dq_rdata;
                r_lob <= dq_rdbi;
            end
            if (second_win && dq_rvalid)
                r_data <= RDBI ? dbi_dec(r_bus, r_n) : r_bus;
            rcv[0] <= second_win && dq_rvalid;
            for (i = 1; i <= RCL; i = i + 1)
                rcv[i] <= rcv[i-1];
        end
    end

    always @(posedge clk) begin
        rc[0] <= CRC_R ? crc4(r_bus, r_n) : 32'd0;
        for (i = 1; i <= RCL; i = i + 1)
            rc[i] <= rc[i-1];
    end

    // ---- EDC compare ---------------------------------------------------------------
    // edc_q1 / edc_q0: the EDC pins of the two cycles before this one (first, second half).
    reg [15:0] edc_q0, edc_q1;
    always @(posedge clk) begin
        edc_q0 <= edc;
        edc_q1 <= edc_q0;
    end

    wire w_cmp = CRC_W && wcv[WCL];
    wire r_cmp = CRC_R && rcv[RCL];
    wire w_bad = w_cmp && ((edc_q1 != edc_half(wc[WCL], 1'b0)) || (edc_q0 != edc_half(wc[WCL], 1'b1)));
    wire r_bad = r_cmp && ((edc_q1 != edc_half(rc[RCL], 1'b0)) || (edc_q0 != edc_half(rc[RCL], 1'b1)));
    wire w_edc_now = wv[WEDC] || wv[WEDC+1];
    wire r_edc_now = rp[REDC] || rp[REDC+1];

    // ---- checks ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            err_wunderflow  <= 1'b0;
            err_woverflow   <= 1'b0;
            err_rmissing    <= 1'b0;
            err_runexpected <= 1'b0;
            crc_werr        <= 1'b0;
            crc_rerr        <= 1'b0;
            err_edc_clash   <= 1'b0;
        end else begin
            err_wunderflow  <= is_write && !q_out_valid;
            err_woverflow   <= wpush && !q_in_ready;
            err_rmissing    <= (first_win || second_win) && !dq_rvalid;
            err_runexpected <= dq_rvalid && !(first_win || second_win);
            crc_werr        <= w_bad;
            crc_rerr        <= r_bad;
            err_edc_clash   <= CRC_W && CRC_R && w_edc_now && r_edc_now;
        end
    end

endmodule
