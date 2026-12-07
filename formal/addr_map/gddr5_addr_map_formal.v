`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// gddr5_addr_map_formal - formal wrapper for the flat address to bank/row/column map
//
// The module has no state, so every input value is checked in one step. The
// address is free. Each output is compared with a bit-by-bit formula written from
// the module header, and the map is shown to be one to one by rebuilding the
// address from the three outputs.
//
// MODE 0: addr = { row, bank, col }
// MODE 1: addr = { row, col[COL_W-1:2], b[3:0], col[1:0] },
//         group = b[1:0], in_group = b[3:2], bank = { group, in_group }
// XOR_BANK: bank[1:0] is XORed with row[1:0].
// MODE 1 needs COL_W of at least 3 (the RTL header says 2; see formal/README.md).
// Verilog-2005.
// -----------------------------------------------------------------------------
module gddr5_addr_map_formal #(
    parameter MODE     = 1,
    parameter XOR_BANK = 0,
    parameter ROW_W    = 14,
    parameter COL_W    = 7
) (
    input wire                    clk,
    input wire [ROW_W+COL_W+3:0]  addr
);
    wire [3:0]       bank;
    wire [ROW_W-1:0] row;
    wire [COL_W-1:0] col;

    gddr5_addr_map #(.MODE(MODE), .XOR_BANK(XOR_BANK), .ROW_W(ROW_W), .COL_W(COL_W)) dut (
        .addr(addr), .bank(bank), .row(row), .col(col));

    // the row is the top ROW_W bits in both modes
    wire [ROW_W-1:0] e_row = addr[ROW_W+COL_W+3:COL_W+4];

    // the bank before the row XOR, and the column
    reg [3:0]       e_bank0;
    reg [COL_W-1:0] e_col;
    always @(*) begin
        if (MODE == 0) begin
            e_bank0 = addr[COL_W+3:COL_W];
            e_col   = addr[COL_W-1:0];
        end else begin
            // group = addr[3:2], in_group = addr[5:4]
            e_bank0 = {addr[3:2], addr[5:4]};
            e_col   = {addr[COL_W+3:6], addr[1:0]};
        end
    end
    wire [3:0] e_bank = (XOR_BANK != 0) ? {e_bank0[3:2], e_bank0[1:0] ^ e_row[1:0]}
                                        : e_bank0;

    // address rebuilt from the outputs (the inverse map)
    wire [3:0] b0 = (XOR_BANK != 0) ? {bank[3:2], bank[1:0] ^ row[1:0]} : bank;
    reg [ROW_W+COL_W+3:0] back;
    always @(*) begin
        if (MODE == 0) back = {row, b0, col};
        else           back = {row, col[COL_W-1:2], b0[1:0], b0[3:2], col[1:0]};
    end

    always @(posedge clk) begin
        assert (row  == e_row);
        assert (col  == e_col);
        assert (bank == e_bank);
        assert (back == addr);          // one to one: no two addresses share an output
    end
endmodule
