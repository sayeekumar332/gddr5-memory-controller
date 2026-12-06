`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_req_fifo_formal - formal wrapper for the request FIFO
//
// Drives gddr5_req_fifo with free inputs (in_valid, in_data, out_ready and, after
// the first cycle, rst_n) and compares every output, every cycle, with a model
// written differently from the RTL: a plain shift queue (the oldest entry is
// always in slot 0, a pop shifts every entry down) instead of a ring buffer with
// two pointers.
//
//   - in_ready, out_valid and level follow the model's entry count;
//   - out_data is the oldest accepted word whenever out_valid is high, so words
//     leave in the order they went in and are never changed or lost;
//   - a push while full and a pop while empty have no effect;
//   - a reset empties the FIFO, also in the middle of a run.
//
// No handshake rule is assumed: in_valid and out_ready may change at any time.
// The only assumption is that the first cycle is a reset. Verilog-2005.
// Run with formal/req_fifo/req_fifo.sby.   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_req_fifo_formal #(
    parameter WIDTH = 3,
    parameter DEPTH = 5
) (
    input wire             clk,
    input wire             rst_n,
    input wire             in_valid,
    input wire [WIDTH-1:0] in_data,
    input wire             out_ready
);

    wire             in_ready, out_valid;
    wire [WIDTH-1:0] out_data;
    wire [15:0]      level;

    gddr5_req_fifo #(.WIDTH(WIDTH), .DEPTH(DEPTH)) dut (
        .clk(clk), .rst_n(rst_n),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .out_valid(out_valid), .out_ready(out_ready), .out_data(out_data),
        .level(level)
    );

    // ---- specification model: a shift queue ---------------------------------
    reg [WIDTH*DEPTH-1:0] mq     = {(WIDTH*DEPTH){1'b0}};   // slot 0 = oldest
    reg [15:0]            mcount = 16'd0;

    wire m_ready = (mcount != DEPTH);
    wire m_valid = (mcount != 16'd0);
    wire m_push  = in_valid && m_ready;
    wire m_pop   = m_valid && out_ready;
    wire [15:0] m_slot = mcount - {15'd0, m_pop};     // slot a pushed word lands in

    integer k;
    always @(posedge clk) begin
        if (!rst_n) begin
            mcount <= 16'd0;
        end else begin
            if (m_pop)
                for (k = 0; k < DEPTH; k = k + 1)
                    mq[WIDTH*k +: WIDTH] <= (k + 1 < DEPTH) ? mq[WIDTH*(k+1) +: WIDTH]
                                                            : {WIDTH{1'b0}};
            if (m_push) mq[WIDTH*m_slot[7:0] +: WIDTH] <= in_data;
            mcount <= mcount + {15'd0, m_push} - {15'd0, m_pop};
        end
    end

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    always @(posedge clk) if (f_valid) begin
        assert (mcount <= DEPTH);
        assert (in_ready  == m_ready);
        assert (out_valid == m_valid);
        assert (level     == mcount);
        if (out_valid) assert (out_data == mq[WIDTH-1:0]);
    end

`ifdef COVER_ALL
    always @(posedge clk) if (f_valid) begin
        cover (!m_ready);
        cover (m_valid);
        cover (in_valid && !m_ready);                 // a push offered while full
        cover (m_push && m_pop);                      // push and pop together
        cover (m_push && m_pop && mcount == DEPTH - 1);   // push and pop at one below full
        cover (out_ready && !m_valid);                // a pop offered while empty
        cover (mcount == 16'd1 && m_pop && !m_push);  // back to empty
    end
`endif

endmodule
