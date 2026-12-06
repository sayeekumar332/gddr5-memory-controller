"""cocotb test: the mode-register table the Hynix wrapper programs at power-up.

The expected opcodes are built here, field by field, from the datasheet figures
(H5GQ2H24AFR Rev. 1.2, Figures 22 to 32) with a bit-position table, independently of
the Verilog functions. The wrapper's elaborated table (INIT_MRS_BANKS / INIT_MRS_OPS of
the inner top) is compared entry by entry, in the order the sequence uses.

The test needs no clock: the table is a constant of the elaborated design.
"""

import cocotb
from cocotb.triggers import Timer


def put(v, lo, width, value):
    """Place `value` in bits [lo+width-1:lo] of v; the value must fit."""
    assert 0 <= value < (1 << width), (lo, width, value)
    return v | (value << lo)


def expected_table(g):
    tck, vdd135 = g("TCK_PS"), g("VDD_135")
    twr_ps = 16000 if vdd135 else 12000
    wr = g("WR") or max(4, -(-twr_ps // tck))
    wl, cl = g("WL"), g("CL")
    # MR0: A2-A0 WL, A6-A3 CL-5, A7 test mode, A11-A8 WR-4
    mr0 = put(put(put(0, 0, 3, wl), 3, 4, cl - 5), 8, 4, wr - 4)
    # MR1: A1-A0 driver strength 00 (auto calibration), A3-A2 data termination,
    # A5-A4 ADR/CMD termination 00 (CKE# at reset), A6 cal update on (0), A7 PLL on,
    # A8 RDBI off=1, A9 WDBI off=1, A10 ABI off=1, A11 PLL reset
    mr1 = put(0, 2, 2, g("DATA_TERM"))
    mr1 = put(mr1, 7, 1, g("PLL_ON"))
    mr1 = put(mr1, 8, 1, 0 if g("RDBI") else 1)
    mr1 = put(mr1, 9, 1, 0 if g("WDBI") else 1)
    mr1 = put(mr1, 10, 1, 0 if g("ABI_ON") else 1)
    mr1 = put(mr1, 11, 1, g("PLL_ON"))
    # MR2: all offsets 0
    mr2 = 0
    # MR3: A1-A0 self refresh, A8-A9 WCK termination, A11 bank groups on
    mr3 = put(put(put(0, 0, 2, g("SR_INT")), 8, 2, g("WCK_TERM")), 11, 1, g("BG_ENABLE"))
    # MR4: A3-A0 hold pattern 1111, A6-A4 CRCWL-7, A8-A7 CRCRL, A9 RD CRC off=1, A10 WR CRC off=1
    off = 0 if g("CRC_EN") else 1
    mr4 = put(0, 0, 4, 15)
    mr4 = put(mr4, 4, 3, g("CRCWL") - 7)
    mr4 = put(mr4, 7, 2, g("CRCRL"))
    mr4 = put(put(mr4, 9, 1, off), 10, 1, off)
    # MR5: A5-A3 PLL bandwidth
    mr5 = put(0, 3, 3, g("PLL_BW"))
    # MR6: A0 alignment point
    mr6 = put(0, 0, 1, g("WCK_PIN"))
    # MR7: A3 low frequency, A4 auto sync, A5 preamble
    mr7 = put(put(put(0, 3, 1, g("LOW_FREQ")), 4, 1, g("AUTO_SYNC")), 5, 1, g("DATA_PREAMBLE"))
    # order: WCK termination (group A), then the rest, PLL reset (MR1) last
    return [(3, mr3), (0, mr0), (2, mr2), (4, mr4), (5, mr5), (6, mr6), (7, mr7), (1, mr1)]


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def mode_register_table(dut):
    t = dut.u_top
    g = lambda n: int(getattr(dut, n).value)
    await Timer(1, unit="ns")
    exp = expected_table(g)
    assert int(t.INIT_N_MRS.value) == len(exp)
    assert int(t.INIT_N_MRS_A.value) == 1
    bv, ov = int(t.INIT_MRS_BANKS.value), int(t.INIT_MRS_OPS.value)
    got = [((bv >> (4 * i)) & 0xF, (ov >> (12 * i)) & 0xFFF) for i in range(len(exp))]
    for i, (e, o) in enumerate(zip(exp, got)):
        assert e == o, f"entry {i}: expected MR{e[0]}={e[1]:03x}, got MR{o[0]}={o[1]:03x}"
    # unused entries stay zero
    assert bv >> (4 * len(exp)) == 0 and ov >> (12 * len(exp)) == 0
    dut._log.info("table: %s", " ".join(f"MR{b}={o:03x}" for b, o in got))
