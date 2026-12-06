"""cocotb tests for gddr5_refresh_ab against a Python reference model.

The model keeps absolute cycle numbers (when the last REFRESH and the last PRECHARGE
ALL were acknowledged, when the interval last restarted) where the RTL keeps
down-counters. Every output is compared in every cycle: ref_valid, ref_urgent,
ref_need_pre, ref_busy, debt and both sticky error flags.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

NEVER = -10**9
NAMES = ("TREFI", "MAX_DEBT", "URGENT_DEBT", "TRFC", "TRP")


class AllBankModel:
    def __init__(self, p):
        self.p = p
        self.reset()

    def reset(self):
        self.n = 0                  # cycles since reset release
        self.epoch = 0              # cycle in which the current interval began
        self.debt = 0
        self.last_ref = NEVER
        self.last_pre = NEVER
        self.err_overdue = False
        self.err_ack = False

    def _open(self, last, spacing):
        # spacing N: a command in cycle t lets the next one issue in cycle t + N;
        # 0 and 1 both mean "next cycle"
        return self.n >= last + max(spacing, 1)

    def outputs(self, idle):
        p = self.p
        rfc_open = self._open(self.last_ref, p["TRFC"])
        rp_open = self._open(self.last_pre, p["TRP"])
        urgent = self.debt >= p["URGENT_DEBT"]
        valid = self.debt != 0 and bool(idle) and rfc_open and rp_open
        return dict(valid=int(valid), urgent=int(urgent), need_pre=int(urgent and not idle),
                    busy=int(not rfc_open), debt=self.debt,
                    err_overdue=int(self.err_overdue), err_ack=int(self.err_ack))

    def step(self, idle, ref_ack, pre_ack, sync):
        p = self.p
        o = self.outputs(idle)
        take = bool(ref_ack) and bool(o["valid"])
        tick = (self.n - self.epoch) % p["TREFI"] == p["TREFI"] - 1
        if ref_ack:
            self.last_ref = self.n
        if pre_ack:
            self.last_pre = self.n
        if sync:
            self.debt = 0
            self.epoch = self.n + 1
        else:
            if tick and not take:
                if self.debt >= p["MAX_DEBT"]:
                    self.err_overdue = True
                else:
                    self.debt += 1
            elif take and not tick:
                self.debt -= 1
        if ref_ack and not o["valid"]:
            self.err_ack = True
        self.n += 1
        return take


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.all_idle.value = 1
    dut.ref_ack.value = 0
    dut.pre_ack.value = 0
    dut.ref_sync.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_idle=0.8, p_ack=0.8, p_pre=0.05, p_sync=0.0,
              p_bad_ack=0.0, reset_at=()):
    rng = random.Random(seed)
    model = AllBankModel({k: int(getattr(dut, k).value) for k in NAMES})
    stats = dict(takes=0, overdue=0, need_pre=0, urgent=0, valid=0, busy=0, gated=0)
    for now in range(cycles):
        if now in reset_at:
            dut.rst_n.value = 0
            await FallingEdge(dut.clk)
            await FallingEdge(dut.clk)
            dut.rst_n.value = 1
            model.reset()
        idle = int(rng.random() < p_idle)
        pre = int(rng.random() < p_pre)
        sync = int(rng.random() < p_sync)
        dut.all_idle.value = idle
        dut.pre_ack.value = pre
        dut.ref_sync.value = sync
        dut.ref_ack.value = 0
        await Timer(1, unit="ns")

        exp = model.outputs(idle)
        got = dict(valid=int(dut.ref_valid.value), urgent=int(dut.ref_urgent.value),
                   need_pre=int(dut.ref_need_pre.value), busy=int(dut.ref_busy.value),
                   debt=int(dut.debt.value), err_overdue=int(dut.err_overdue.value),
                   err_ack=int(dut.err_ack.value))
        assert got == exp, f"cycle {now}: DUT {got} != model {exp}"
        for k in ("valid", "urgent", "need_pre", "busy"):
            stats[k] += exp[k]
        # a refresh is owed and the banks are idle, but a gate holds it back
        stats["gated"] += int(exp["debt"] != 0 and idle and not exp["valid"])

        ack = int((exp["valid"] and rng.random() < p_ack)
                  or (not exp["valid"] and rng.random() < p_bad_ack))
        dut.ref_ack.value = ack
        stats["takes"] += model.step(idle, ack, pre, sync)
        await FallingEdge(dut.clk)
    stats["overdue"] = int(model.err_overdue)
    return stats


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def diligent(dut):
    """Banks usually idle and offers taken: refreshes keep up and the gates are exercised."""
    await start(dut)
    st = await run(dut, 6000, 1, p_idle=0.9, p_ack=0.95)
    dut._log.info("stats: %s", st)
    assert st["takes"] > 10
    if int(dut.TRFC.value) > 1:        # with TRFC of 0 or 1 the gate is never seen closed
        assert st["busy"] > 0


@cocotb.test(timeout_time=600_000, timeout_unit="ns")
async def lazy(dut):
    """Banks rarely idle and acks rare: debt saturates, urgency and need_pre rise."""
    await start(dut)
    st = await run(dut, 5000, 2, p_idle=0.004, p_ack=0.3)
    dut._log.info("stats: %s", st)
    assert st["urgent"] > 20 and st["need_pre"] > 20 and st["overdue"] == 1


@cocotb.test(timeout_time=600_000, timeout_unit="ns")
async def with_sync(dut):
    """Self-refresh exit clears the debt and restarts the interval at random times."""
    await start(dut)
    st = await run(dut, 5000, 3, p_idle=0.7, p_ack=0.9, p_sync=0.01)
    assert st["takes"] > 5


@cocotb.test(timeout_time=500_000, timeout_unit="ns")
async def bad_acks_and_resets(dut):
    """Acknowledgements with no offer set err_ack; a reset clears the flags."""
    await start(dut)
    st = await run(dut, 4000, 4, p_idle=0.8, p_ack=0.8, p_bad_ack=0.002,
                   reset_at=(1000, 2500, 2501))
    assert st["takes"] > 5
