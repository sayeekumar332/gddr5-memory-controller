"""cocotb tests for the `drain` input of gddr5_ctrl_core (and its `all_idle` output).

Random traffic with drain bursts. While drain is high:
  * the scheduler starts nothing: the only commands on the bus are PRECHARGE ALL and
    REFRESH (refresh keeps running);
  * PRECHARGE ALL is issued only while some bank is not idle;
  * within a bounded time every bank is idle (all_idle), whatever was open or pending.
Throughout: the encoder pins equal the reference, no error flag rises, the refresh debt
(when enabled) equals the refreshes owed minus the REFRESH commands issued, and after
the last drain every queued request completes.
"""

import random

import cocotb
from cocotb.triggers import FallingEdge, Timer

from test_cmd_enc import expected as pins_expected
from test_core_ext import NAMES, start

REF, PREALL = 17, 15
BOUND = 150


async def run(dut, cycles, seed, p_send, burst, gap):
    rng = random.Random(seed)
    refresh = int(dut.REFRESH_EN.value) != 0
    trefi = int(dut.TREFI.value)
    abi_low = int(dut.ABI_MAX_LOW.value)
    refs = accepted = done = 0
    prev = None
    pending = None
    drain_left = gap_left = since = 0
    drain = 0
    seen_idle = False
    drains = idle_reached = preall_in_drain = 0
    for now in range(cycles + 600):
        sending = now < cycles
        if drain_left > 0:
            drain_left -= 1
            if drain_left == 0:
                gap_left = rng.randint(*gap)
        elif gap_left > 0:
            gap_left -= 1
        elif sending:
            drain_left = rng.randint(*burst)
            since, seen_idle = 0, False
            drains += 1
        drain = int(drain_left > 0)
        if pending is None and sending and rng.random() < p_send:
            pending = (rng.getrandbits(1), rng.randrange(16), rng.randrange(8), rng.randrange(128))
        abi = rng.getrandbits(1)
        dut.drain.value = drain
        dut.abi_enable.value = abi
        dut.req_valid.value = int(pending is not None)
        if pending:
            (dut.req_write.value, dut.req_bank.value,
             dut.req_row.value, dut.req_col.value) = pending
        await Timer(1, unit="ns")

        valid = int(dut.cmd_valid.value)
        code, cbank, caddr = int(dut.cmd.value), int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        idle = int(dut.all_idle.value)
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))
        if prev is not None:
            assert pins == pins_expected(*prev, abi_max_low=abi_low), f"cycle {now}: pins"
        if refresh:
            owed = now // trefi - refs
            assert int(dut.ref_debt.value) == owed, f"cycle {now}: ref_debt {int(dut.ref_debt.value)}, owed {owed}"
        if drain and valid:
            assert code in (REF, PREALL), f"cycle {now}: {NAMES.get(code, code)} issued during drain"
            if code == PREALL:
                assert not idle, f"cycle {now}: PRECHARGE ALL with every bank idle"
                preall_in_drain += 1
        if drain:
            since += 1
            if idle and not seen_idle:
                seen_idle = True
                idle_reached += 1
            assert seen_idle or since <= BOUND, f"cycle {now}: banks not idle {since} cycles into drain"
        if valid and code == REF:
            refs += 1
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
    return dict(accepted=accepted, drains=drains, idle_reached=idle_reached,
                preall_in_drain=preall_in_drain)


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def drain_bursts(dut):
    """Drain for 20 to 150 cycles at a time, with traffic in between."""
    await start(dut)
    st = await run(dut, 6000, 1, p_send=0.7, burst=(20, 150), gap=(10, 120))
    dut._log.info("stats: %s", st)
    assert st["drains"] > 20 and st["preall_in_drain"] > 5


@cocotb.test(timeout_time=400_000, timeout_unit="ns")
async def drain_long(dut):
    """A drain that never ends until the traffic stops: the bus goes quiet."""
    await start(dut)
    st = await run(dut, 3000, 2, p_send=0.9, burst=(400, 600), gap=(5, 20))
    dut._log.info("stats: %s", st)


@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def drain_short(dut):
    """One- to five-cycle drains: the scheduler is interrupted mid-request."""
    await start(dut)
    st = await run(dut, 6000, 3, p_send=0.9, burst=(1, 5), gap=(1, 30))
    dut._log.info("stats: %s", st)
