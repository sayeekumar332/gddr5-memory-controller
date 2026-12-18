`timescale 1ns/1ps
`include "gddr5_cmds.vh"
// -----------------------------------------------------------------------------
// gddr5_cmd_enc_formal - formal wrapper for the command and address encoder
//
// Drives gddr5_cmd_enc with free inputs (command code of any value, bank,
// address, valid, abi_enable, cke_n_in and, after the first cycle, rst_n). The
// outputs are registered, so the outputs of one cycle are checked against the
// inputs of the cycle before.
//
// The check works backwards from the output pins: the two address phases are
// de-inverted using the ABI# flags and unpacked into logical address bits, and
// those bits and the command pins are compared with the command truth table
// (SK hynix H5GQ2H24AFR datasheet Table 16) for the code that was applied:
//
//   DES / NOP / MRS / ACT / RD, RDA / WOM, WOMA / WSM, WSMA / WDM, WDMA /
//   ADTRD / RDTR / WRTR / PRE / PREALL / REF / SRE
//
// Pins the table marks "X" are not checked. REFPB is not in the SK hynix table;
// it is checked as the REFRESH pins with A8 low and a bank address, as the
// encoder's header states for JESD212C.01. The pin-to-phase order (which pin
// carries which logical bit on each phase) is the one in the encoder's header
// (JESD212C.01 Table 6) and is not re-derived here.
//
// Address bus inversion (a direct rule, not a copy of the RTL):
//   - with abi_enable low, ABI# is high and the pins are not inverted;
//   - with abi_enable high, at most ABI_MAX_LOW pins are driven low on each phase;
//   - ABI# is low exactly when the un-inverted phase would have had more than
//     ABI_MAX_LOW pins low, so a phase is inverted when needed and not otherwise.
// With HAS_A12A13 = 0 the shared A12/A13 pin does not exist and is not counted.
//
// A mask cycle (mask_valid, JESD212C.01 7.8, Tables 19 and 22) must give NOP pins with the 16 mask bits on
// the pins those tables list, and A12/A13 high; mask_valid together with cmd_valid must give DESELECT and
// cmd_err.
//
// Undefined codes (including the reserved LDFF code) must give DESELECT pins and
// cmd_err; every defined code must leave cmd_err low. A reset gives the idle pin
// state. Verilog-2005.   -DCOVER_ALL : reachability covers.
// -----------------------------------------------------------------------------
module gddr5_cmd_enc_formal #(
    parameter HAS_A12A13  = 1,
    parameter ABI_MAX_LOW = 5
) (
    input wire        clk,
    input wire        rst_n,
    input wire        cmd_valid,
    input wire        mask_valid,
    input wire [15:0] mask,
    input wire [4:0]  cmd,
    input wire [3:0]  bank,
    input wire [13:0] addr,
    input wire        abi_enable,
    input wire        cke_n_in
);

    wire        cke_n, cs_n, ras_n, cas_n, we_n, abi_n_ph1, abi_n_ph2, cmd_err;
    wire [8:0]  addr_ph1, addr_ph2;

    gddr5_cmd_enc #(.HAS_A12A13(HAS_A12A13), .ABI_MAX_LOW(ABI_MAX_LOW)) dut (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd(cmd), .bank(bank), .addr(addr),
        .mask_valid(mask_valid), .mask(mask),
        .abi_enable(abi_enable), .cke_n_in(cke_n_in),
        .cke_n(cke_n), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n),
        .addr_ph1(addr_ph1), .addr_ph2(addr_ph2),
        .abi_n_ph1(abi_n_ph1), .abi_n_ph2(abi_n_ph2), .cmd_err(cmd_err)
    );

    // ---- previous-cycle inputs ----------------------------------------------
    reg        f_valid = 1'b0;
    reg        p_rst_n, p_valid, p_abi, p_cke, p_mv;
    reg [15:0] p_mask;
    reg [4:0]  p_cmd;
    reg [3:0]  p_bank;
    reg [13:0] p_addr;
    always @(posedge clk) begin
        f_valid <= 1'b1;
        p_rst_n <= rst_n;
        p_valid <= cmd_valid;
        p_mv    <= mask_valid;
        p_mask  <= mask;
        p_cmd   <= cmd;
        p_bank  <= bank;
        p_addr  <= addr;
        p_abi   <= abi_enable;
        p_cke   <= cke_n_in;
    end
    always @(*) if (!f_valid) assume (!rst_n);
    wire ok = f_valid && p_rst_n;

    // ---- outputs read back as logical bits ----------------------------------
    wire [8:0] raw1 = addr_ph1 ^ {9{~abi_n_ph1}};     // phase 1 before inversion
    wire [8:0] raw2 = addr_ph2 ^ {9{~abi_n_ph2}};     // phase 2 before inversion
    wire [3:0] l_ba = raw1[8:5];
    wire [13:0] l_a = {raw2[4], raw1[4], raw1[3], raw1[2], raw1[1], raw1[0],   // A13 A12 A11 A10 A9 A8
                       raw2[0], raw2[3], raw2[6], raw2[7], raw2[8], raw2[5],   // A7 A6 A5 A4 A3 A2
                       raw2[1], raw2[2]};                                      // A1 A0
    wire a11 = l_a[11], a10 = l_a[10], a8 = l_a[8];

    // ---- low-pin count (independent of the RTL's function) -------------------
    localparam [8:0] MASK = (HAS_A12A13 != 0) ? 9'h1FF : 9'h1EF;
    function [3:0] lows;
        input [8:0] v;
        integer i;
        begin
            lows = 4'd0;
            for (i = 0; i < 9; i = i + 1)
                if (MASK[i] && !v[i]) lows = lows + 4'd1;
        end
    endfunction

    // ---- checks ----------------------------------------------------------------
    always @(posedge clk) if (f_valid) begin
        if (!p_rst_n) begin   // the cycle after a reset cycle: idle pins
            assert (cke_n && cs_n && ras_n && cas_n && we_n);
            assert (addr_ph1 == 9'h1FF && addr_ph2 == 9'h1FF);
            assert (abi_n_ph1 && abi_n_ph2 && !cmd_err);
        end
    end

    always @(posedge clk) if (ok) begin
        assert (cke_n == p_cke);

        // address bus inversion
        if (!p_abi) begin
            assert (abi_n_ph1 && abi_n_ph2);
        end else begin
            assert (lows(addr_ph1) <= ABI_MAX_LOW);
            assert (lows(addr_ph2) <= ABI_MAX_LOW);
            assert ((!abi_n_ph1) == (lows(raw1) > ABI_MAX_LOW));
            assert ((!abi_n_ph2) == (lows(raw2) > ABI_MAX_LOW));
        end

        // command pins and fields
        if (p_mv && p_valid) begin
            // a mask cycle and a command in the same cycle: DESELECT and an error
            assert (cs_n && cmd_err);
        end else if (p_mv) begin
            // mask cycle (JESD212C.01 7.8, Tables 19 and 22): NOP pins, mask on the address pins
            assert (!cs_n && ras_n && cas_n && we_n && !cmd_err);
            // group 0: beats 0..3 on A10 A9 BA0 BA3 (CK_t), beats 4..7 on A0 A1 A2 A3 (CK_c)
            assert ({l_a[3], l_a[2], l_a[1], l_a[0], l_ba[3], l_ba[0], l_a[9], l_a[10]} == p_mask[7:0]);   // beat 7 .. beat 0
            // group 1: beats 0..3 on BA2 BA1 A11 A8, beats 4..7 on A4 A5 A6 A7
            assert ({l_a[7], l_a[6], l_a[5], l_a[4], l_a[8], l_a[11], l_ba[1], l_ba[2]} == p_mask[15:8]);  // beat 7 .. beat 0
            if (HAS_A12A13 != 0) assert (l_a[13] && l_a[12]);
        end else if (!p_valid) begin
            assert (cs_n && !cmd_err);
        end else begin
            case (p_cmd)
                `GDDR5_CMD_DES: assert (cs_n && !cmd_err);
                `GDDR5_CMD_NOP: assert (!cs_n && ras_n && cas_n && we_n && !cmd_err);
                `GDDR5_CMD_MRS: begin
                    assert (!cs_n && !ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank);
                    assert (l_a[11:0] == p_addr[11:0]);
                end
                `GDDR5_CMD_ACT: begin
                    assert (!cs_n && !ras_n && cas_n && we_n && !cmd_err);
                    assert (l_ba == p_bank);
                    assert (l_a[11:0] == p_addr[11:0]);
                    if (HAS_A12A13 != 0) assert (l_a[13:12] == p_addr[13:12]);
                end
                `GDDR5_CMD_RD:  begin
                    assert (!cs_n && ras_n && !cas_n && we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 && !a10 && !a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_RDA: begin
                    assert (!cs_n && ras_n && !cas_n && we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 && !a10 &&  a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WOM: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 && !a10 && !a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WOMA: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 && !a10 &&  a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WSM: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 &&  a10 && !a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WSMA: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank && !a11 &&  a10 &&  a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WDM: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank &&  a11 && !a10 && !a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_WDMA: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank &&  a11 && !a10 &&  a8 && l_a[6:0] == p_addr[6:0]);
                end
                `GDDR5_CMD_ADTRD: begin
                    assert (!cs_n && ras_n && !cas_n && we_n && !cmd_err);
                    assert (l_ba == p_bank && l_a == p_addr);   // pattern goes out unchanged
                end
                `GDDR5_CMD_RDTR: begin
                    assert (!cs_n && ras_n && !cas_n && we_n && !cmd_err);
                    assert (a11 && a10 && !a8);
                end
                `GDDR5_CMD_WRTR: begin
                    assert (!cs_n && ras_n && !cas_n && !we_n && !cmd_err);
                    assert (a11 && a10 && !a8);
                end
                `GDDR5_CMD_PRE: begin
                    assert (!cs_n && !ras_n && cas_n && !we_n && !cmd_err);
                    assert (l_ba == p_bank && !a8);
                end
                `GDDR5_CMD_PREALL: begin
                    assert (!cs_n && !ras_n && cas_n && !we_n && !cmd_err);
                    assert (a8);
                end
                `GDDR5_CMD_REF: assert (!cs_n && !ras_n && !cas_n && we_n && !cmd_err);
                `GDDR5_CMD_REFPB: begin
                    assert (!cs_n && !ras_n && !cas_n && we_n && !cmd_err);
                    assert (l_ba == p_bank && !a8);
                end
                `GDDR5_CMD_SRE: assert (!cs_n && !ras_n && !cas_n && we_n && !cmd_err);
                default: assert (cs_n && cmd_err);       // undefined, incl. reserved LDFF
            endcase
        end
    end

`ifdef COVER_ALL
    // every defined code, an undefined one, and an inversion on each phase
    genvar gk;
    generate
        for (gk = 0; gk <= 18; gk = gk + 1) begin : g_cov
            always @(posedge clk) cover (ok && p_valid && p_cmd == gk);
        end
    endgenerate
    always @(posedge clk) begin
        cover (ok && p_valid && p_cmd == `GDDR5_CMD_ADTRD);
        cover (ok && p_valid && p_cmd == 5'd19 && cmd_err);
        cover (ok && p_mv && !p_valid && !cmd_err && p_mask != 16'd0 && p_mask != 16'hFFFF);
        cover (ok && p_mv && p_valid && cmd_err);
        cover (ok && p_abi && !abi_n_ph1);
        cover (ok && p_abi && !abi_n_ph2);
        cover (ok && p_abi && abi_n_ph1 && abi_n_ph2 && p_valid && p_cmd == `GDDR5_CMD_ACT);
    end
`endif

endmodule
