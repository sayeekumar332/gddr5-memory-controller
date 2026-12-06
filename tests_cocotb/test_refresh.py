"""cocotb tests for gddr5_refresh against a Python reference model.

The model keeps absolute cycle numbers (when the last REFPB was acknowledged, when
the last set finished) and a list of banks, where the RTL keeps down-counters and a
bit mask. Every output is compared in every cycle: ref_valid, ref_bank, ref_urgent,
ref_need_pre, debt, pending and both sticky error flags.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

NEVER = -10**9


class RefreshModel:
    def __init__(self, p):
        self.p = p
        self.reset()

    def reset(self):
        self.n = 0                       # cycles since reset release
        self.pending = [True] * 16
        self.debt = 0
        self.last_ack = NEVER
        self.last_set = NEVER
        self.err_overdue = False
        self.err_ack = False

    def _gate(self, last, spacing):
        # spacing N means a command may issue in cycle last + N; 0 and 1 both mean "next cycle"
        return self.n >= last + max(spacing, 1)

    def outputs(self, can, cmd_ok):
        p = self.p
        ready = [self.pending[i] and bool(can >> i & 1) for i in range(16)]
        any_ready = any(ready)
        first_ready = ready.index(True) if any_ready else 0
        first_pend = self.pending.index(True) if any(self.pending) else 0
        gates = self._gate(self.last_ack, p["TRREFD"]) and self._gate(self.last_set, p["TRFCPB"])
        valid = self.debt != 0 and any_ready and bool(cmd_ok) and gates
        urgent = self.debt >= p["URGENT_DEBT"]
        return dict(valid=int(valid), bank=first_ready if any_ready else first_pend,
                    urgent=int(urgent), need_pre=int(urgent and not any_ready and any(self.pending)),
                    debt=self.debt,
                    pending=sum(1 << i for i in range(16) if self.pending[i]),
                    err_overdue=int(self.err_overdue), err_ack=int(self.err_ack))

    def step(self, can, cmd_ok, ack, sync):
        p = self.p
        o = self.outputs(can, cmd_ok)
        take = bool(ack) and bool(o["valid"])
        tick = self.n % p["TREFIPB"] == p["TREFIPB"] - 1
        bank = o["bank"]
        set_done = take and sum(self.pending) == 1
        if take:
            self.last_ack = self.n
        if set_done:
            self.last_set = self.n
        if sync or set_done:
            self.pending = [True] * 16
        elif take:
            self.pending[bank] = False
        if tick and not take:
            if self.debt >= p["MAX_DEBT"]:
                self.err_overdue = True
            else:
                self.debt += 1
        elif take and not tick:
            self.debt -= 1
        if ack and not o["valid"]:
            self.err_ack = True
        self.n += 1
        return take


NAMES = ("TREFIPB", "MAX_DEBT", "URGENT_DEBT", "TRFCPB", "TRREFD")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.bank_can_refpb.value = 0xFFFF
    dut.cmd_ok.value = 1
    dut.ref_ack.value = 0
    dut.ref_sync.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_can=0.8, p_ok=0.9, p_ack=0.8, p_sync=0.0,
              p_bad_ack=0.0, reset_at=()):
    rng = random.Random(seed)
    model = RefreshModel({k: int(getattr(dut, k).value) for k in NAMES})
    stats = dict(takes=0, sets=0, overdue=0, need_pre=0, urgent=0, valid=0)
    # start() released reset at a falling edge; cycle 0 is the cycle that begins there
    for now in range(cycles):
        if now in reset_at:
            dut.rst_n.value = 0
            await FallingEdge(dut.clk)
            await FallingEdge(dut.clk)
            dut.rst_n.value = 1
            model.reset()
        can = 0
        for i in range(16):
            if rng.random() < p_can:
                can |= 1 << i
        ok = int(rng.random() < p_ok)
        sync = int(rng.random() < p_sync)
        dut.bank_can_refpb.value = can
        dut.cmd_ok.value = ok
        dut.ref_sync.value = sync
        dut.ref_ack.value = 0
        await Timer(1, unit="ns")

        exp = model.outputs(can, ok)
        got = dict(valid=int(dut.ref_valid.value), bank=int(dut.ref_bank.value),
                   urgent=int(dut.ref_urgent.value), need_pre=int(dut.ref_need_pre.value),
                   debt=int(dut.debt.value), pending=int(dut.pending.value),
                   err_overdue=int(dut.err_overdue.value), err_ack=int(dut.err_ack.value))
        assert got == exp, f"cycle {now}: DUT {got} != model {exp}"
        stats["valid"] += exp["valid"]
        stats["urgent"] += exp["urgent"]
        stats["need_pre"] += exp["need_pre"]

        ack = int((exp["valid"] and rng.random() < p_ack) or (not exp["valid"] and rng.random() < p_bad_ack))
        dut.ref_ack.value = ack
        take = model.step(can, ok, ack, sync)
        stats["takes"] += take
        if take and all(model.pending):
            stats["sets"] += 1
        await FallingEdge(dut.clk)
    stats["overdue"] = int(model.err_overdue)
    return stats


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def diligent(dut):
    """The parent acknowledges almost every offer: sets complete, no deadline is missed."""
    await start(dut)
    st = await run(dut, 6000, 1, p_can=0.9, p_ok=0.95, p_ack=0.95)
    dut._log.info("stats: %s", st)
    assert st["takes"] > 50 and st["sets"] >= 2


@cocotb.test(timeout_time=600_000, timeout_unit="ns")
async def lazy(dut):
    """Banks rarely ready and acks rare: debt saturates and the deadline flag rises."""
    await start(dut)
    st = await run(dut, 5000, 2, p_can=0.05, p_ok=0.5, p_ack=0.3)
    dut._log.info("stats: %s", st)
    assert st["urgent"] > 100 and st["need_pre"] > 20


@cocotb.test(timeout_time=600_000, timeout_unit="ns")
async def with_sync(dut):
    """REF or self-refresh entry restarts the set at random times."""
    await start(dut)
    st = await run(dut, 5000, 3, p_can=0.7, p_ok=0.9, p_ack=0.9, p_sync=0.01)
    assert st["takes"] > 30


@cocotb.test(timeout_time=500_000, timeout_unit="ns")
async def bad_acks_and_resets(dut):
    """Acknowledgements with no offer set err_ack; a reset clears it."""
    await start(dut)
    st = await run(dut, 4000, 4, p_can=0.8, p_ok=0.9, p_ack=0.8, p_bad_ack=0.002,
                   reset_at=(1000, 2500, 2501))
    assert st["takes"] > 10
