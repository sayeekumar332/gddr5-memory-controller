"""Unit test of gddr5_datapath alone (commands driven directly): the EDC clash flag.

A write EDC burst occupies two cycles starting WL+CRCWL cycles after the command pins (the cycle
after the command, P = T+1), a read EDC burst two cycles starting CL+CRCRL after its pins. When both
CRCs are on and the two bursts share a cycle, err_edc_clash must pulse in the cycle after each
shared cycle, and never otherwise. The expected cycles come from this arithmetic, not from the RTL.
Commands: write (code 6) in cycle 0, read (code 4) in cycle k, for every k from 0 to 60, plus the
read first. Needs the module's parameters CRC_W = CRC_R = 1.
"""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

WRITE, READ = 6, 4


async def run_case(dut, first, second, gap):
    """first/second: command codes; second is issued `gap` cycles after first. Returns the cycles
    (counted from the first command, the cycle it is on cmd = 0) in which err_edc_clash was high."""
    d = dut
    wl, cl = int(d.WL.value), int(d.CL.value)
    n = 80
    cmds = {0: first, gap: second}
    d.rst_n.value = 0
    d.cmd_valid.value = 0
    d.wpush.value = 0
    d.dq_rvalid.value = 0
    d.dq_rdata.value = 0
    d.dq_rdbi.value = 0xFFFF
    d.edc.value = 0xFFFF
    for _ in range(3):
        await FallingEdge(d.clk)
    d.rst_n.value = 1
    seen = []
    # queue two write words first so the write command finds data
    for _ in range(2):
        d.wpush.value = 1
        d.wdata.value = 0x1234
        await FallingEdge(d.clk)
    d.wpush.value = 0
    for t in range(n):
        if t in cmds:
            d.cmd_valid.value = 1
            d.cmd.value = cmds[t]
        else:
            d.cmd_valid.value = 0
        await RisingEdge(d.clk)
        await FallingEdge(d.clk)
        # after the rising edge that ends cycle t the registered flag shows the value for t+1
        if int(d.err_edc_clash.value):
            seen.append(t + 1)
    return seen


def expect(dut, first, second, gap):
    wl, cl = int(dut.WL.value), int(dut.CL.value)
    crcwl, crcrl = int(dut.CRCWL.value), int(dut.CRCRL.value)

    def window(code, t):
        base = t + 1 + (wl + crcwl if code == WRITE else cl + crcrl)
        return {base, base + 1}

    w = window(WRITE, 0 if first == WRITE else gap)
    r = window(READ, 0 if first == READ else gap)
    # the flag is registered: it shows in the cycle after the shared cycle
    return sorted(c + 1 for c in w & r)


@cocotb.test(timeout_time=2_000_000, timeout_unit="ns")
async def edc_clash(dut):
    """For every spacing of a write and a read: the clash flag pulses exactly in the cycles after
    the shared EDC cycles."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    hits = 0
    for first, second in ((WRITE, READ), (READ, WRITE)):
        for gap in range(1, 61):
            got = await run_case(dut, first, second, gap)
            want = expect(dut, first, second, gap)
            assert got == want, f"first {first} second {second} gap {gap}: flag in {got}, expected {want}"
            hits += bool(want)
    assert hits > 0, "no spacing makes the bursts overlap with these parameters"
