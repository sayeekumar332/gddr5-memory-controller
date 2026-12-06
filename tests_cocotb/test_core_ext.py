"""cocotb test of the external command port of gddr5_ctrl_core.

Random requests run while the test injects external commands (MRS, NOP, PRECHARGE ALL,
REFRESH, with random register and opcode) at random cycles, with and without `hold`.
Checked every cycle:
  - when ext_valid is high the issued command is exactly the external one;
  - the encoder pins one cycle later match the encoder reference model (random abi_enable);
  - the commands the core issues itself (everything but the external ones) obey the
    command-stream monitor of test_ctrl_refresh_ab, and with refresh enabled the refresh
    debt equals the refreshes owed minus the REFRESH commands the core issued: an
    external command must not let a refresh or precharge-all strobe the banks unseen;
  - no error flag rises (an external command never disturbs the bank state machines or
    the timing tracker, because it bypasses them and silences the scheduler and refresh);
  - every accepted request completes.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_cmd_enc import expected as pins_expected
from test_ctrl_refresh_ab import Monitor

CODES = {"MRS": 2, "NOP": 1, "PREALL": 15, "REF": 17}
NAMES = {2: "MRS", 1: "NOP", 15: "PREALL", 17: "REF", 3: "ACT", 4: "RD", 5: "RDA", 6: "WOM",
         7: "WOMA", 14: "PRE"}


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.hold.value = 0
    dut.ext_valid.value = 0
    dut.ref_sync.value = 0
    dut.drain.value = 0
    dut.ext_cmd.value = 0
    dut.ext_bank.value = 0
    dut.ext_addr.value = 0
    dut.abi_enable.value = 0
    dut.cke_n_in.value = 0
    dut.req_valid.value = 0
    dut.req_write.value = 0
    dut.req_bank.value = 0
    dut.req_row.value = 0
    dut.req_col.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_ext, p_hold_with_ext, p_send=0.6):
    rng = random.Random(seed)
    refresh = int(dut.REFRESH_EN.value) != 0
    p = {k: int(getattr(dut, k).value) for k in
         ("TREFI", "TRFC", "TRP", "TRAS", "TRC", "TRCDRD", "TRCDWR", "TRTP", "TW2PRE",
          "TPPD", "URGENT_DEBT")}
    mon = Monitor(p)
    prev = None
    accepted = done = ext_count = ext_unheld = 0
    pending = None
    for now in range(cycles + 400):
        sending = now < cycles
        ext = sending and rng.random() < p_ext
        hold = int(ext and rng.random() < p_hold_with_ext)
        if pending is None and sending and rng.random() < p_send:
            pending = (rng.getrandbits(1), rng.randrange(16), rng.randrange(1 << 14),
                       rng.randrange(1 << 7))
        abi = rng.getrandbits(1)
        name = rng.choice(list(CODES))
        bank, addr = rng.randrange(16), rng.randrange(1 << 12)
        dut.hold.value = hold
        dut.abi_enable.value = abi
        dut.ext_valid.value = int(ext)
        dut.ext_cmd.value = CODES[name]
        dut.ext_bank.value = bank
        dut.ext_addr.value = addr
        dut.req_valid.value = int(pending is not None)
        if pending:
            (dut.req_write.value, dut.req_bank.value,
             dut.req_row.value, dut.req_col.value) = pending
        await Timer(1, unit="ns")

        valid = int(dut.cmd_valid.value)
        code, cbank, caddr = int(dut.cmd.value), int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))
        if prev is not None:
            exp = pins_expected(*prev, abi_max_low=int(dut.ABI_MAX_LOW.value))
            assert pins == exp, f"cycle {now}: pins {pins} != {exp} for {prev}"
        debt = int(dut.ref_debt.value)
        if refresh:
            owed = now // p["TREFI"] - mon.refs
            assert debt == owed, f"cycle {now}: ref_debt {debt} but {owed} refreshes owed"
        if valid and not ext:
            mon.command(now, code, cbank, int(dut.busy.value), debt)
        if ext:
            assert valid and code == CODES[name] and cbank == bank and caddr == addr, \
                f"cycle {now}: external {name} {bank} {addr:#x} but the bus has {code} {cbank} {caddr:#x}"
            ext_count += 1
            ext_unheld += int(not hold)
        for f in ("err_bank", "err_timing", "err_enc") + (("err_refresh",) if refresh else ()):
            assert not int(getattr(dut, f).value), f"cycle {now}: {f}"
        done += int(dut.req_done.value)
        if pending is not None and int(dut.req_ready.value):
            accepted += 1
            pending = None
        prev = (NAMES.get(code, "NOP") if valid else "DES", cbank, caddr, abi) if valid else ("DES", 0, 0, abi)
        await FallingEdge(dut.clk)
    assert pending is None
    assert done == accepted, f"{done} of {accepted} requests completed"
    return dict(accepted=accepted, ext=ext_count, ext_unheld=ext_unheld)


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=500_000, timeout_unit="ns")
async def ext_with_hold(dut):
    """The sequencer holds the bus while it injects commands."""
    await start(dut)
    st = await run(dut, 4000, 1, p_ext=0.1, p_hold_with_ext=1.0)
    dut._log.info("stats: %s", st)
    assert st["ext"] > 100


@cocotb.test(timeout_time=500_000, timeout_unit="ns")
async def ext_without_hold(dut):
    """External commands take priority even when hold is low: the scheduler is silenced."""
    await start(dut)
    st = await run(dut, 4000, 2, p_ext=0.15, p_hold_with_ext=0.0)
    dut._log.info("stats: %s", st)
    assert st["ext_unheld"] > 100


@cocotb.test(timeout_time=400_000, timeout_unit="ns")
async def ext_dense(dut):
    """Back-to-back external commands for long stretches."""
    await start(dut)
    st = await run(dut, 3000, 3, p_ext=0.7, p_hold_with_ext=0.5, p_send=0.9)
    dut._log.info("stats: %s", st)
    assert st["ext"] > 1500
