// -----------------------------------------------------------------------------
// gddr5_h5gq2h24afr_mr.vh - mode-register opcodes of the SK hynix H5GQ2H24AFR
//
// Included inside the module body of gddr5_h5gq2h24afr. Each function returns the
// 12-bit opcode (A11..A0) of one mode register; the register number is the bank
// field of the MRS command (BA3..BA0). Field positions are those of Figures 23 to 32
// of the datasheet (Rev. 1.2, Nov. 2011). Reserved and RFU bits are 0.
//
//   MR0  A11-A8 WR - 4          A7 test mode (0)   A6-A3 CLmrs - 5     A2-A0 WLmrs
//   MR1  A11 PLL reset   A10 ABI off   A9 WDBI off   A8 RDBI off   A7 PLL on
//        A6 cal update off   A5-A4 ADR/CMD termination   A3-A2 data termination
//        A1-A0 driver strength
//   MR2  impedance offsets, all 0 here
//   MR3  A11 bank groups on   A9-A8 WCK termination   A7-A6 DRAM info
//        A5 RDQS mode   A4 WCK2CK training   A3 WCK23 invert   A2 WCK01 invert
//        A1-A0 self-refresh interval
//   MR4  A11 EDC13 invert   A10 WR CRC off   A9 RD CRC off   A8-A7 CRCRL
//        A6-A4 CRCWL - 7   A3-A0 EDC hold pattern
//   MR5  A5-A3 PLL bandwidth   A2 LP3   A1 LP2
//   MR6  A11-A8 and A7-A4 VREFD offsets   A3 internal VREFD   A2 auto VREFD training
//        A1 VREFD merge   A0 WCK2CK alignment point
//   MR7  A11-A10 DCC   A7 half VREFD   A6 temperature sensor   A5 data preamble
//        A4 WCK2CK auto sync   A3 low-frequency mode   A0 PLL standby
//
// Arguments are plain integers; values outside the field range are not checked here.
// -----------------------------------------------------------------------------

function [11:0] mr0;
    input integer wl, cl, wr;
    begin
        mr0 = {wr[3:0] - 4'd4, 1'b0, cl[3:0] - 4'd5, wl[2:0]};
    end
endfunction

// pll_on: 1 enables the PLL and issues the PLL reset (A11) with it
function [11:0] mr1;
    input integer pll_on, abi_on, wdbi_on, rdbi_on, data_term, adr_term;
    begin
        mr1 = {pll_on[0], ~abi_on[0], ~wdbi_on[0], ~rdbi_on[0], pll_on[0],
               1'b0, adr_term[1:0], data_term[1:0], 2'b00};
    end
endfunction

function [11:0] mr2;
    input integer unused;
    begin
        mr2 = 12'd0;
    end
endfunction

function [11:0] mr3;
    input integer bank_groups_on, wck_term, sr_int;
    begin
        mr3 = {bank_groups_on[0], 1'b0, wck_term[1:0], 2'b00, 1'b0, 1'b0, 1'b0, 1'b0, sr_int[1:0]};
    end
endfunction

// MR3 for WCK2CK training: the programmed value with A4 (training), A3 (WCK23 invert)
// and A2 (WCK01 invert) set as given.
function [11:0] mr3t;
    input [11:0] base;
    input integer train, inv01, inv23;
    begin
        mr3t = base | {7'd0, train[0], inv23[0], inv01[0], 2'b00};
    end
endfunction

function [11:0] mr4;
    input integer crc_on, crcrl, crcwl;
    begin
        mr4 = {1'b0, ~crc_on[0], ~crc_on[0], crcrl[1:0], crcwl[2:0] - 3'd7, 4'b1111};
    end
endfunction

function [11:0] mr5;
    input integer pll_bw;
    begin
        mr5 = {6'd0, pll_bw[2:0], 3'b000};
    end
endfunction

function [11:0] mr6;
    input integer wck_pin;
    begin
        mr6 = {11'd0, wck_pin[0]};
    end
endfunction

function [11:0] mr7;
    input integer low_freq, auto_sync, preamble;
    begin
        mr7 = {4'd0, 1'b0, 1'b0, preamble[0], auto_sync[0], low_freq[0], 3'b000};
    end
endfunction
