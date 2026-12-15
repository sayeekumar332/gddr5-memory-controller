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
// Not included (phase 2): write masks, DBI, CRC/EDC, read/write training data.
// Checks (one-cycle pulses): write command with no queued word; push into a full queue;
// read half missing in its window; dq_rvalid outside a window.
// Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_datapath #(
    parameter DW    = 256,
    parameter WL    = 5,       // >= 1
    parameter CL    = 17,      // >= 1
    parameter DEPTH = 8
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

    output reg           err_wunderflow,
    output reg           err_woverflow,
    output reg           err_rmissing,
    output reg           err_runexpected
);
    localparam HALF = DW / 2;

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

    // stage j holds the word during cycle T+1+j; the first half leaves from stage WL, the
    // second half (kept in w_hi) one cycle later.
    reg [WL:0]    wv;
    reg [DW-1:0]  wd [0:WL];
    reg           hv;
    reg [HALF-1:0] hd;
    integer       j;

    always @(posedge clk) begin
        if (!rst_n) begin
            wv <= {(WL+1){1'b0}};
            hv <= 1'b0;
            hd <= {HALF{1'b0}};
        end else begin
            wv[0] <= is_write && q_out_valid;
            for (j = 1; j <= WL; j = j + 1)
                wv[j] <= wv[j-1];
            hv <= wv[WL];
            hd <= wd[WL][DW-1:HALF];
        end
    end

    always @(posedge clk) begin
        wd[0] <= q_out;
        for (j = 1; j <= WL; j = j + 1)
            wd[j] <= wd[j-1];
    end

    assign dq_wvalid = wv[WL] || hv;
    assign dq_wdata  = hv ? hd : wd[WL][HALF-1:0];

    // ---- read return --------------------------------------------------------------
    reg [CL+1:0]   rp;           // bit j set during cycle T+1+j for a read issued in cycle T
    reg [HALF-1:0] r_lo;
    wire first_win  = rp[CL];
    wire second_win = rp[CL+1];

    always @(posedge clk) begin
        if (!rst_n) begin
            rp      <= {(CL+2){1'b0}};
            r_valid <= 1'b0;
            r_data  <= {DW{1'b0}};
            r_lo    <= {HALF{1'b0}};
        end else begin
            rp      <= {rp[CL:0], is_read};
            r_valid <= second_win && dq_rvalid;
            if (first_win && dq_rvalid)
                r_lo <= dq_rdata;
            if (second_win && dq_rvalid)
                r_data <= {dq_rdata, r_lo};
        end
    end

    // ---- checks ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            err_wunderflow  <= 1'b0;
            err_woverflow   <= 1'b0;
            err_rmissing    <= 1'b0;
            err_runexpected <= 1'b0;
        end else begin
            err_wunderflow  <= is_write && !q_out_valid;
            err_woverflow   <= wpush && !q_in_ready;
            err_rmissing    <= (first_win || second_win) && !dq_rvalid;
            err_runexpected <= dq_rvalid && !(first_win || second_win);
        end
    end

endmodule
