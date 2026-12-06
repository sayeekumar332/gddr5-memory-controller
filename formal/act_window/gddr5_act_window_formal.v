`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_act_window_formal - formal wrapper for the rolling activate window
//
// Checks two things about gddr5_act_window, from its ports only:
//
//   1. The rule itself (tFAW with SLOTS=4, t32AW with SLOTS=32): among any WIN
//      consecutive cycles there are at most SLOTS ACTIVEs that the module let
//      through (a push while `full` is low).
//   2. `full` is high exactly when SLOTS accepted ACTIVEs fall in the previous
//      WIN-1 cycles, so the module does not block more than it has to: the
//      (SLOTS+1)th ACTIVE is allowed exactly WIN cycles after the first.
//
// A shift register of accepted pushes is the whole model. The push input is free,
// so pushes while `full` is high (which the module must ignore) are included.
//
// Assumptions: the first cycle is a reset. WIN must be at least 2 and below
// 2**CW. Verilog-2005. Run with formal/act_window/act_window.sby.
//   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_act_window_formal #(
    parameter SLOTS = 2,
    parameter WIN   = 5,
    parameter CW    = 4
) (
    input wire clk,
    input wire rst_n,
    input wire push
);

    wire full;

    gddr5_act_window #(.SLOTS(SLOTS), .WIN(WIN), .CW(CW)) dut (
        .clk(clk), .rst_n(rst_n), .push(push), .full(full)
    );

    // hist[i] = an ACTIVE was accepted i+1 cycles ago
    reg [WIN-1:0] hist = {WIN{1'b0}};
    wire          acc  = push && !full;

    integer i;
    integer cnt_prev;          // accepted ACTIVEs in the previous WIN-1 cycles
    always @(*) begin
        cnt_prev = 0;
        for (i = 0; i < WIN - 1; i = i + 1)
            cnt_prev = cnt_prev + hist[i];
    end

    always @(posedge clk) begin
        if (!rst_n) hist <= {WIN{1'b0}};
        else        hist <= {hist[WIN-2:0], acc};
    end

    reg f_valid = 1'b0;
    always @(posedge clk) f_valid <= 1'b1;
    always @(*) if (!f_valid) assume (!rst_n);

    always @(posedge clk) if (f_valid) begin
        // the rule: at most SLOTS in any WIN consecutive cycles
        assert (cnt_prev + acc <= SLOTS);
        // no more blocking than needed, no less
        assert (full == (cnt_prev >= SLOTS));
    end

`ifdef COVER_ALL
    always @(posedge clk) if (f_valid) begin
        cover (acc);
        cover (full);
        cover (push && full);
        cover (cnt_prev == SLOTS - 1 && acc);
        cover (hist[WIN-2] && !full && cnt_prev == SLOTS - 1 && !acc);
    end
`endif

endmodule
