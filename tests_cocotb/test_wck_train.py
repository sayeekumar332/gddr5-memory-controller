"""cocotb tests for gddr5_wck_train against a model of the device's phase detectors.

The PHY model keeps, for each WCK channel, a delay d (steps) and a true alignment point F:
the raw reading is "early" while d < F and "late" from d = F on. A divider phase flag swaps
early and late for a channel until its inversion bit is changed by an MRS to MR3; the model
decodes those MRS commands from the opcodes the test gives the DUT. The checks are on the
bus (command order and spacings), the step pulses (exact count, exact spacing), the final
delay of each channel (F - BACKOFF), the inversion state and the done/ok/fail flags.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

MRS = 2
NAMES = ("TMRD", "TLK", "SETTLE", "CONFIRM", "MAX_STEPS", "BACKOFF", "PLL_ON", "INV_FIX")
PLLRST = 0x5A5


def enter_op(i):
    return 0x110 + i


def exit_op(i):
    return 0x200 + i


class Phy:
    """Delay lines and phase detectors, one cycle per call of tick()."""

    def __init__(self, f, phase, glitch, rng):
        self.f, self.phase, self.glitch, self.rng = f, phase, glitch, rng
        self.mode = [None, None]      # None, "late" (stuck late) or "alt" (alternating)
        self.d = [0, 0]
        self.inv = [0, 0]
        self.last_g = [-9, -9]
        self.zero_seen = 0

    def read(self, c, t):
        if self.mode[c] == "late":
            return 0
        if self.mode[c] == "alt":
            return t & 1
        raw = 1 if self.d[c] < self.f[c] else 0
        v = raw ^ self.phase[c] ^ self.inv[c]
        if self.glitch and v == 1 and t - self.last_g[c] > 1 and self.rng.random() < 0.08:
            self.last_g[c] = t
            return 0
        return v


async def start_dut(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.start.value = 0
    dut.all_idle.value = 1
    dut.edc01_early.value = 1
    dut.edc23_early.value = 1
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1


async def run_once(dut, p, f, phase, glitch=False, seed=0, idle_delay=0, hold_start=False,
                   modes=(None, None), phy=None, limit=60000):
    """One training run. Returns the Phy and the event log."""
    rng = random.Random(seed)
    phy = phy or Phy(f, phase, glitch, rng)
    phy.f, phy.phase, phy.glitch = f, phase, glitch
    phy.mode = list(modes)
    log = []          # (cycle, kind, detail)
    t = 0
    started = False
    done_seen = False
    steps = [[], []]
    for t in range(limit):
        await FallingEdge(dut.clk)
        if t == 3:
            dut.start.value = 1
            started = True
            if idle_delay:
                dut.all_idle.value = 0
        if t == 3 + idle_delay and idle_delay:
            dut.all_idle.value = 1
        if t == 5 and not hold_start:
            dut.start.value = 0
        # outputs of this cycle
        if int(dut.cmd_valid.value):
            assert int(dut.cmd.value) == MRS, f"cycle {t}: command {int(dut.cmd.value)}"
            log.append((t, "mrs", (int(dut.cmd_bank.value), int(dut.cmd_addr.value))))
        if int(dut.wck_zero.value):
            log.append((t, "zero", None))
            phy.d = [0, 0]
        for c, (s, i) in enumerate(((dut.wck01_step, dut.wck01_inc), (dut.wck23_step, dut.wck23_inc))):
            if int(s.value):
                inc = int(i.value)
                steps[c].append((t, inc))
                phy.d[c] += 1 if inc else -1
                assert phy.d[c] >= 0, f"cycle {t}: channel {c} below zero"
        # MRS decode takes effect for the next cycle's reading
        if log and log[-1][0] == t and log[-1][1] == "mrs":
            bank, addr = log[-1][2]
            if bank == 3:
                for i in range(4):
                    if addr == enter_op(i) or addr == exit_op(i):
                        phy.inv = [i & 1, (i >> 1) & 1]
        # inputs for this cycle
        dut.edc01_early.value = phy.read(0, t)
        dut.edc23_early.value = phy.read(1, t)
        if int(dut.done.value):
            log.append((t, "done", (int(dut.ok.value), int(dut.fail.value))))
            done_seen = True
            for _ in range(12):                     # nothing may follow done
                await FallingEdge(dut.clk)
                assert not int(dut.cmd_valid.value) and not int(dut.wck01_step.value)
                assert not int(dut.wck23_step.value) and not int(dut.busy.value)
                assert not int(dut.done.value), "second done"
            break
    assert started and done_seen, f"no done within {limit} cycles"
    dut.start.value = 0
    return phy, log, steps


def check(dut, p, f, phase, phy, log, steps, inv_fix_expected=True):
    """Everything the run must show for an aligned outcome."""
    tmrd = max(p["TMRD"], 1)
    mrs = [(e[0], e[2][0], e[2][1]) for e in log if e[1] == "mrs"]
    first, last = mrs[0], mrs[-1]
    assert first[1] == 3 and 0x110 <= first[2] <= 0x113, f"first MRS {first}"
    assert last[1] == 3 and 0x200 <= last[2] <= 0x203, f"last MRS {last}"
    for (t0, _, _), (t1, _, _) in zip(mrs, mrs[1:]):
        assert t1 - t0 >= tmrd, f"MRS gap {t1 - t0} < TMRD {tmrd}"
    done = [e for e in log if e[1] == "done"][0]
    assert done[0] - last[0] == tmrd, f"exit to done {done[0] - last[0]} != {tmrd}"
    assert len([e for e in log if e[1] == "zero"]) == 1


def need_fix_first(before_inv, phase):
    return list(before_inv) != list(phase)


def timing_model(p, log, steps):
    """Cycle-exact schedule of a run without glitches and without an inversion fix."""
    tmrd, sx, c, b = max(p["TMRD"], 1), max(p["SETTLE"], 1), p["CONFIRM"], p["BACKOFF"]
    mrs = [e for e in log if e[1] == "mrs"]
    t_e = mrs[0][0]
    T = t_e + tmrd                          # the cycle of the check start state
    first_step = T + 7 + 2 * sx + c
    ups = [[t for t, inc in st if inc] for st in steps]
    assert min(u[0] for u in ups) == first_step, f"first step {min(u[0] for u in ups)} != {first_step}"
    tf = max(u[-1] + sx + c + b + 1 for u in ups)
    t_next = tf + 2
    assert mrs[1][0] == t_next, f"first MRS after the sweep at {mrs[1][0]}, model {t_next}"


def params(dut):
    return {k: int(getattr(dut, k).value) for k in NAMES}


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=200_000, timeout_unit="ns")
async def aligned_runs(dut):
    """Random alignment points, divider phases and glitches: both channels end at F - BACKOFF."""
    await start_dut(dut)
    p = params(dut)
    rng = random.Random(11)
    phy = None
    for n in range(14):
        f = [rng.randint(max(1, p["BACKOFF"]), min(p["MAX_STEPS"], 12)) for _ in range(2)]
        phase = [rng.randint(0, 1) for _ in range(2)] if p["INV_FIX"] else [0, 0]
        glitch = p["CONFIRM"] >= 2 and rng.random() < 0.6
        before_inv = list(phy.inv) if phy else [0, 0]
        phy, log, steps = await run_once(dut, p, f, phase, glitch, seed=n, phy=phy)
        d = [e for e in log if e[1] == "done"][0][2]
        assert d == (1, 0), f"run {n}: ok/fail {d}"
        check(dut, p, f, phase, phy, log, steps)
        # inversion state ends equal to the divider phase of each channel
        assert phy.inv == phase, f"run {n}: inversion {phy.inv} for phase {phase}"
        assert [int(dut.inv01.value), int(dut.inv23.value)] == phase
        # exact steps and final delay
        for c in range(2):
            ups = [t for t, inc in steps[c] if inc]
            dn = [t for t, inc in steps[c] if not inc]
            assert len(ups) == f[c], f"run {n}: channel {c} {len(ups)} steps, F {f[c]}"
            assert len(dn) == p["BACKOFF"]
            assert phy.d[c] == f[c] - p["BACKOFF"]
            for a, b in zip(ups, ups[1:]):
                if glitch:       # a false late reading costs extra sample cycles
                    assert b - a >= max(p["SETTLE"], 1) + 2, f"spacing {b - a}"
                else:
                    assert b - a == max(p["SETTLE"], 1) + 2, f"spacing {b - a}"
        if not glitch and not need_fix_first(before_inv, phase):
            timing_model(p, log, steps)
        elif not glitch:
            m3 = [e for e in log if e[1] == "mrs"]
            tm, sx, cc = max(p["TMRD"], 1), max(p["SETTLE"], 1), p["CONFIRM"]
            assert m3[1][0] == m3[0][0] + tm + 4 + sx + cc, \
                f"fix MRS at {m3[1][0] - m3[0][0]} after the enter, model {tm + 4 + sx + cc}"
        # inversion fixes cost exactly one extra MRS per run (when the stored state differs)
        mrs = [e for e in log if e[1] == "mrs" and e[2][0] == 3]
        need_fix = before_inv != phase
        n_exp = 2 + (1 if need_fix else 0)
        assert len(mrs) == n_exp, f"run {n}: {len(mrs)} MR3 writes, expected {n_exp}"
        pll = [e for e in log if e[1] == "mrs" and e[2][0] == 1]
        assert len(pll) == (1 if p["PLL_ON"] else 0)
        if pll:
            ex = mrs[-1]
            assert ex[0] - pll[0][0] == max(p["TLK"], p["TMRD"]), f"PLL reset to exit {ex[0] - pll[0][0]}"
            assert pll[0][2][1] == PLLRST
            assert pll[0][0] > max(t for st in steps for t, _ in st)
        # the enter/exit opcodes carry the inversion state at that time
        assert mrs[0][2][1] == enter_op(before_inv[0] | before_inv[1] << 1)
        assert mrs[-1][2][1] == exit_op(phase[0] | phase[1] << 1)
        if need_fix:
            assert mrs[1][2][1] == enter_op(phase[0] | phase[1] << 1)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def never_aligns(dut):
    """No change within MAX_STEPS: exactly MAX_STEPS steps, no PLL reset, exit, fail."""
    await start_dut(dut)
    p = params(dut)
    f = [p["MAX_STEPS"] + 5, 3]
    phy, log, steps = await run_once(dut, p, f, [0, 0])
    assert [e for e in log if e[1] == "done"][0][2] == (0, 1)
    ups = [t for t, inc in steps[0] if inc]
    assert len(ups) == p["MAX_STEPS"], f"{len(ups)} steps"
    mrs = [e for e in log if e[1] == "mrs"]
    assert not [e for e in mrs if e[2][0] == 1], "PLL reset after a failed sweep"
    assert mrs[-1][2][1] in (exit_op(0), exit_op(1), exit_op(2), exit_op(3))
    assert len(mrs) == 2
    assert not [t for t, inc in steps[0] if not inc], "back-off after a failed sweep"
    # the next run works again
    phy, log, steps = await run_once(dut, p, [4, 4], [0, 0], phy=phy)
    assert [e for e in log if e[1] == "done"][0][2] == (1, 0)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def late_start(dut):
    """A channel reading late at the start is fixed by inversion once, or fails without INV_FIX."""
    await start_dut(dut)
    p = params(dut)
    phy, log, steps = await run_once(dut, p, [3, 3], [1, 0])
    done = [e for e in log if e[1] == "done"][0][2]
    if p["INV_FIX"]:
        assert done == (1, 0)
        assert len([e for e in log if e[1] == "mrs" and e[2][0] == 3]) == 3
    else:
        assert done == (0, 1)
        assert not [1 for st in steps for _ in st], "stepped although the start reading was late"
        assert len([e for e in log if e[1] == "mrs"]) == 2


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def unresolved_reading(dut):
    """A reading that never settles fails the check without any step."""
    await start_dut(dut)
    p = params(dut)
    if p["CONFIRM"] < 2:
        return
    # f is irrelevant: the reading alternates every cycle
    dut.start.value = 1
    seen_done = None
    mrs_t = []
    for t in range(4000):
        await FallingEdge(dut.clk)
        if t == 2:
            dut.start.value = 0
        dut.edc01_early.value = t & 1
        dut.edc23_early.value = t & 1
        assert not int(dut.wck01_step.value) and not int(dut.wck23_step.value)
        if int(dut.cmd_valid.value):
            mrs_t.append(t)
        if int(dut.done.value):
            seen_done = (int(dut.ok.value), int(dut.fail.value), t)
            break
    assert seen_done[:2] == (0, 1), seen_done
    assert len(mrs_t) == 2, f"MRS at {mrs_t}"
    tmrd, sx, c = max(p["TMRD"], 1), max(p["SETTLE"], 1), p["CONFIRM"]
    tf = mrs_t[0] + tmrd + 2 + sx + 4 * c
    assert mrs_t[1] == tf + 2, f"exit at {mrs_t[1]}, model {tf + 2}"
    assert seen_done[2] == mrs_t[1] + tmrd


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def start_handling(dut):
    """start waits for all_idle, runs once per rising edge, and a held start does not repeat."""
    await start_dut(dut)
    p = params(dut)
    phy, log, steps = await run_once(dut, p, [3, 4], [0, 0], idle_delay=40, hold_start=True)
    first = [e for e in log if e[1] == "mrs"][0][0]
    assert first >= 3 + 40, f"started at {first} while a bank was open"
    assert [e for e in log if e[1] == "done"][0][2] == (1, 0)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def stuck_late(dut):
    """A channel that reads late whatever the inversion gets one fix, never a second."""
    await start_dut(dut)
    p = params(dut)
    phy, log, steps = await run_once(dut, p, [3, 3], [0, 0], modes=("late", None))
    done = [e for e in log if e[1] == "done"][0][2]
    assert done == (0, 1)
    n3 = len([e for e in log if e[1] == "mrs" and e[2][0] == 3])
    assert n3 == (3 if p["INV_FIX"] else 2), f"{n3} MR3 writes"
    assert not [1 for st in steps for _ in st]


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def mixed_unresolved(dut):
    """One channel unresolved and the other late: no inversion fix, the run fails."""
    await start_dut(dut)
    p = params(dut)
    if p["CONFIRM"] < 2:
        return
    phy, log, steps = await run_once(dut, p, [3, 3], [0, 0], modes=("alt", "late"))
    assert [e for e in log if e[1] == "done"][0][2] == (0, 1)
    assert len([e for e in log if e[1] == "mrs" and e[2][0] == 3]) == 2


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def idle_recheck(dut):
    """all_idle must hold in two consecutive cycles: a one-cycle pulse starts nothing."""
    await start_dut(dut)
    p = params(dut)
    dut.all_idle.value = 0
    await FallingEdge(dut.clk)
    dut.start.value = 1
    await FallingEdge(dut.clk)
    dut.start.value = 0
    for _ in range(6):
        await FallingEdge(dut.clk)
    # one cycle of all_idle: the request is accepted but the recheck fails
    dut.all_idle.value = 1
    await FallingEdge(dut.clk)
    assert int(dut.active.value), "the recheck cycle is not active (the parent must hold)"
    dut.all_idle.value = 0
    for _ in range(30):
        await FallingEdge(dut.clk)
        assert not int(dut.cmd_valid.value), "run started on a one-cycle all_idle"
        assert not int(dut.active.value), "active on a one-cycle all_idle"
    assert int(dut.busy.value), "the request was dropped"
    dut.all_idle.value = 1
    seen = False
    for _ in range(40):
        await FallingEdge(dut.clk)
        if int(dut.cmd_valid.value):
            seen = True
            break
    assert seen, "no run after all_idle came back"
    assert int(dut.active.value)
