`timescale 1ns/1ps
// gddr5_wck_ch: one WCK2CK phase channel (WCK01 or WCK23).
//
// go_chk   : confirm the starting reading. CONFIRM consecutive samples of
//            "early" give r_ok = 1; CONFIRM consecutive "late" give r_late = 1;
//            neither within 4*CONFIRM samples gives r_ok = r_late = 0.
// go_sweep : raise the delay one step at a time (step pulse, inc = 1), wait
//            SETTLE cycles after each step, and stop when CONFIRM consecutive
//            samples read "late". Then move back BACKOFF steps (inc = 0).
//            r_ok = 1 when the early-to-late change was found, 0 when
//            MAX_STEPS steps were not enough.
// fin pulses for one cycle when the requested job ends; r_ok and r_late hold
// their value until the next go.
module gddr5_wck_ch #(
    parameter SETTLE    = 4,
    parameter CONFIRM   = 3,    // 1 to 15
    parameter MAX_STEPS = 64,   // 1 to 255
    parameter BACKOFF   = 0     // 0 to 255
) (
    input  wire clk,
    input  wire rst_n,
    input  wire go_chk,
    input  wire go_sweep,
    input  wire edc_early,      // 1: WCK is early, 0: WCK is late
    output wire step,           // one delay step this cycle
    output wire inc,            // 1: more delay, 0: less delay
    output wire fin,
    output reg  r_ok,
    output reg  r_late
);
    localparam [3:0] C_IDLE = 4'd0, C_CKW = 4'd1, C_CK = 4'd2, C_SWW = 4'd3,
                     C_SW = 4'd4, C_STP = 4'd5, C_BK = 4'd6, C_END = 4'd7;
    localparam [8:0] N_CONF = CONFIRM;
    localparam [8:0] N_CHK  = 4 * CONFIRM;
    localparam [8:0] N_MAX  = MAX_STEPS;
    localparam [8:0] N_BACK = (BACKOFF > 0) ? BACKOFF : 1;

    function [7:0] ld;
        input [31:0] n;
        begin
            ld = (n > 32'd1) ? (n[7:0] - 8'd1) : 8'd0;
        end
    endfunction

    reg [3:0] st;
    reg [7:0] cnt;      // settle wait
    reg [7:0] ce;       // consecutive early samples
    reg [7:0] cl;       // consecutive late samples
    reg [7:0] tot;      // samples taken in the check
    reg [7:0] steps;    // delay steps taken up
    reg [7:0] back;     // steps taken back

    wire [8:0] ce1 = {1'b0, ce} + 9'd1;
    wire [8:0] cl1 = {1'b0, cl} + 9'd1;
    wire [8:0] tot1 = {1'b0, tot} + 9'd1;
    wire [8:0] bk1 = {1'b0, back} + 9'd1;

    assign step = (st == C_STP) || (st == C_BK);
    assign inc  = (st == C_STP);
    assign fin  = (st == C_END);

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= C_IDLE; cnt <= 8'd0; ce <= 8'd0; cl <= 8'd0; tot <= 8'd0;
            steps <= 8'd0; back <= 8'd0; r_ok <= 1'b0; r_late <= 1'b0;
        end else begin
            case (st)
                C_IDLE, C_END: begin
                    st <= C_IDLE;
                    if (go_chk) begin
                        st <= C_CKW; cnt <= ld(SETTLE); ce <= 8'd0; cl <= 8'd0;
                        tot <= 8'd0; r_ok <= 1'b0; r_late <= 1'b0;
                    end else if (go_sweep) begin
                        st <= C_SWW; cnt <= ld(SETTLE); cl <= 8'd0; steps <= 8'd0;
                        back <= 8'd0; r_ok <= 1'b0; r_late <= 1'b0;
                    end
                end
                C_CKW, C_SWW: begin
                    if (cnt == 8'd0) st <= (st == C_CKW) ? C_CK : C_SW;
                    else cnt <= cnt - 8'd1;
                end
                C_CK: begin
                    tot <= tot1[7:0];
                    ce  <= edc_early ? ce1[7:0] : 8'd0;
                    cl  <= edc_early ? 8'd0 : cl1[7:0];
                    if (edc_early && ce1 >= N_CONF) begin
                        r_ok <= 1'b1; st <= C_END;
                    end else if (!edc_early && cl1 >= N_CONF) begin
                        r_late <= 1'b1; st <= C_END;
                    end else if (tot1 >= N_CHK) begin
                        st <= C_END;
                    end
                end
                C_SW: begin
                    if (edc_early) begin
                        cl <= 8'd0;
                        st <= ({1'b0, steps} >= N_MAX) ? C_END : C_STP;
                    end else begin
                        cl <= cl1[7:0];
                        if (cl1 >= N_CONF) begin
                            if (BACKOFF > 0) st <= C_BK;
                            else begin r_ok <= 1'b1; st <= C_END; end
                        end
                    end
                end
                C_STP: begin
                    steps <= steps + 8'd1; cnt <= ld(SETTLE); cl <= 8'd0; st <= C_SWW;
                end
                C_BK: begin
                    back <= bk1[7:0];
                    if (bk1 >= N_BACK) begin r_ok <= 1'b1; st <= C_END; end
                end
                default: st <= C_IDLE;
            endcase
        end
    end
endmodule
