"""cocotb tests for gddr5_addr_train against a model of the device's address-training mode.

The model keeps the address delay tap (zero on `adt_zero`, +1 on `adt_step`). Every pin of the
18-bit address has its own passing window of taps; outside it the pin is captured inverted. A
pin can also be stuck at 0 or swapped with another one. A special READ (command 20) is only
legal between the MR15 enter and exit MRS commands, and READs must be at least two cycles
apart. The model returns the captured word on the DQ/DBI_n pins of Table 11 after DELAY
cycles; the table is written out again here, by pin name, and is not taken from the RTL.

Checks: the MRS and READ sequence on the command bus, the exact patterns sent, the exact
number of READs (the DUT stops a tap at the first mismatch, so the model predicts the count),
the step and zero pulses, the final tap, the reported window, ok/fail, and that nothing
follows `done`. The expected result comes from the pass/fail list of the model with its own
longest-run search.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

MRS, ADTRD = 2, 20
NAMES = ("TMRD", "TADZ", "SAMPLE_DLY", "SETTLE", "NTAP", "MIN_WIDTH", "HAS_A12A13",
         "ENTER_OP", "EXIT_OP")

# pattern bit k -> pin name: k < 14 is A<k>, 14..17 is BA0..BA3
PINS = [f"A{k}" for k in range(14)] + ["BA0", "BA1", "BA2", "BA3"]
# Table 11 (JESD212C.01): pin -> ("dq", n) or ("dbi", n), bytes 0 and 2
TABLE11 = {"A10": ("dq", 0), "A9": ("dq", 2), "BA0": ("dq", 4), "BA3": ("dq", 6),
           "BA2": ("dq", 16), "BA1": ("dq", 18), "A11": ("dq", 20), "A8": ("dq", 22),
           "A12": ("dbi", 0),
           "A0": ("dq", 1), "A1": ("dq", 3), "A2": ("dq", 5), "A3": ("dq", 7),
           "A4": ("dq", 17), "A5": ("dq", 19), "A6": ("dq", 21), "A7": ("dq", 23),
           "A13": ("dbi", 2)}


def patterns():
    out = [1 << k for k in range(18)]
    out += [(~(1 << k)) & 0x3FFFF for k in range(18)]
    out += [0x2AAAA, 0x15555]
    return out


PATS = patterns()


class Dev:
    """Address training mode of the device."""

    def __init__(self, win, p, stuck=None, swap=None, glitch=()):
        self.win = win                # per pattern bit (lo, hi) of passing taps
        self.stuck = stuck or {}      # bit -> value it always captures
        self.swap = swap or {}        # bit -> bit it captures instead
        self.glitch = set(glitch)     # taps at which every READ fails on bit 0
        self.p = p
        self.tap = 0
        self.mode = False

    def capture(self, word, tap):
        out = 0
        for k in range(18):
            src = self.swap.get(k, k)
            b = (word >> src) & 1
            lo, hi = self.win[k]
            if not (lo <= tap <= hi):
                b ^= 1
            if k in self.stuck:
                b = self.stuck[k]
            out |= b << k
        if tap in self.glitch:
            out ^= 1
        return out

    def mask(self):
        return 0x3FFFF if self.p["HAS_A12A13"] else 0x3FFFF & ~((1 << 12) | (1 << 13))

    def pins(self, word):
        """(dq, dbi_n) for a captured word, by Table 11."""
        dq, dbi = 0, 0xF
        for k, name in enumerate(PINS):
            if name in ("A12", "A13") and not self.p["HAS_A12A13"]:
                continue                            # absent pin: DBI_n high
            kind, n = TABLE11[name]
            b = (word >> k) & 1
            if kind == "dq":
                dq |= b << n
            else:
                dbi = (dbi & ~(1 << n)) | (b << n)
        return dq, dbi

    def expected_taps(self):
        """(pass list, reads per tap) predicted by the model."""
        ok, reads = [], []
        for t in range(self.p["NTAP"]):
            n = 0
            good = True
            for w in PATS:
                n += 1
                if (self.capture(w, t) ^ w) & self.mask():
                    good = False
                    break
            ok.append(good)
            reads.append(n)
        return ok, reads


def longest_run(ok):
    best, bs, cur, cs = 0, 0, 0, 0
    for i, g in enumerate(ok):
        if g:
            if cur == 0:
                cs = i
            cur += 1
            if cur > best:
                best, bs = cur, cs
        else:
            cur = 0
    return bs if best else 0, best


async def start_dut(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.start.value = 0
    dut.all_idle.value = 1
    dut.dq.value = 0
    dut.dbi_n.value = 0xF
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rst_n.value = 1


def params(dut):
    return {k: int(getattr(dut, k).value) for k in NAMES}


async def run_once(dut, dev, delay=2, idle_delay=0, limit=400000):
    """One training run. Returns the event log."""
    p = dev.p
    log = []
    t = 0
    pending = []                  # (cycle, dq, dbi)
    last_read = -99
    done_seen = False
    for t in range(limit):
        await FallingEdge(dut.clk)
        if t == 3:
            dut.start.value = 1
            if idle_delay:
                dut.all_idle.value = 0
        if t == 3 + idle_delay and idle_delay:
            dut.all_idle.value = 1
        if t == 5:
            dut.start.value = 0
        for item in [x for x in pending if x[0] == t]:
            dut.dq.value, dut.dbi_n.value = item[1], item[2]
        pending = [x for x in pending if x[0] > t]
        if int(dut.adt_zero.value):
            dev.tap = 0
            log.append((t, "zero", None))
        if int(dut.adt_step.value):
            dev.tap += 1
            log.append((t, "step", dev.tap))
            assert dev.tap < p["NTAP"], f"cycle {t}: tap {dev.tap} beyond the sweep"
        if int(dut.cmd_valid.value):
            cmd = int(dut.cmd.value)
            bank, addr = int(dut.cmd_bank.value), int(dut.cmd_addr.value)
            if cmd == MRS:
                assert bank == 15, f"cycle {t}: MRS to bank {bank}"
                if addr == p["ENTER_OP"]:
                    dev.mode = True
                    log.append((t, "enter", None))
                else:
                    assert addr == p["EXIT_OP"], f"cycle {t}: MRS opcode {addr:#x}"
                    dev.mode = False
                    log.append((t, "exit", None))
            else:
                assert cmd == ADTRD, f"cycle {t}: command {cmd}"
                assert dev.mode, f"cycle {t}: READ outside address training mode"
                assert t - last_read >= 2, f"cycle {t}: READs {t - last_read} cycles apart"
                last_read = t
                word = ((bank & 0xF) << 14) | (addr & 0x3FFF)
                assert addr >> 14 == 0
                log.append((t, "read", word))
                dq, dbi = dev.pins(dev.capture(word, dev.tap))
                pending.append((t + delay, dq, dbi))
        if int(dut.done.value):
            log.append((t, "done", (int(dut.ok.value), int(dut.fail.value))))
            done_seen = True
            for _ in range(12):                     # nothing may follow done
                await FallingEdge(dut.clk)
                assert not int(dut.cmd_valid.value) and not int(dut.adt_step.value)
                assert not int(dut.adt_zero.value) and not int(dut.busy.value)
                assert not int(dut.done.value), "second done"
            break
    assert done_seen, f"no done within {limit} cycles"
    dut.start.value = 0
    return log


def check(dut, dev, log, expect_fail=None):
    p = dev.p
    ok, reads = dev.expected_taps()
    ws, wl = longest_run(ok)
    good = wl >= p["MIN_WIDTH"]
    target = ws + (wl - 1) // 2 if good else 0
    ev = [e for e in log if e[1] in ("enter", "exit", "done")]
    assert [e[1] for e in ev] == ["enter", "exit", "done"], f"sequence {[e[1] for e in ev]}"
    t_enter, t_exit, t_done = ev[0][0], ev[1][0], ev[2][0]
    # exit to done: TMRD + TADZ cycles after the exit command (done in the cycle after the wait)
    assert t_done - t_exit == max(p["TMRD"], 1) + p["TADZ"] + 1, f"exit to done {t_done - t_exit}"
    rd = [e for e in log if e[1] == "read"]
    # patterns: per tap, the list in order up to the first mismatch
    want = []
    for t in range(p["NTAP"]):
        want += PATS[:reads[t]]
    assert [e[2] for e in rd] == want, "pattern sequence"
    assert t_enter < rd[0][0] and rd[-1][0] < t_exit
    assert rd[0][0] - t_enter >= max(p["TMRD"], 1), "first READ closer than TMRD"
    steps = [e for e in log if e[1] == "step"]
    zeros = [e for e in log if e[1] == "zero"]
    assert len(zeros) == 2, f"{len(zeros)} zero pulses"
    assert len(steps) == (p["NTAP"] - 1) + target, f"{len(steps)} steps, expected {(p['NTAP'] - 1) + target}"
    assert dev.tap == target, f"final tap {dev.tap}, expected {target}"
    assert int(dut.tap.value) == target
    d = [e for e in log if e[1] == "done"][0][2]
    assert d == ((1, 0) if good else (0, 1)), f"ok/fail {d}, window ({ws}, {wl})"
    assert int(dut.win_start.value) == ws and int(dut.win_len.value) == wl, \
        f"window ({int(dut.win_start.value)}, {int(dut.win_len.value)}) expected ({ws}, {wl})"
    assert not dev.mode
    return good, ws, wl, target


def random_windows(rng, ntap, width_lo=4):
    """Per-pin windows whose intersection is non-empty and at least width_lo wide."""
    lo0 = rng.randint(0, max(0, ntap - width_lo - 8))
    hi0 = rng.randint(lo0 + width_lo - 1, ntap - 1)
    win = []
    for _ in range(18):
        win.append((rng.randint(max(0, lo0 - 3), lo0), rng.randint(hi0, min(ntap + 3, hi0 + 3))))
    return win


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=3_200_000, timeout_unit="ns")
async def windows(dut):
    """Random per-pin windows: the final tap is the middle of the common window."""
    await start_dut(dut)
    p = params(dut)
    rng = random.Random(5)
    for n in range(6):
        dev = Dev(random_windows(rng, p["NTAP"]), p)
        log = await run_once(dut, dev, delay=1 + n % (p["SAMPLE_DLY"] + 1))
        good, ws, wl, target = check(dut, dev, log)
        assert good, f"run {n}: window {wl}"


@cocotb.test(timeout_time=1_800_000, timeout_unit="ns")
async def narrow_and_empty(dut):
    """A window narrower than MIN_WIDTH, and no passing tap at all, are failures at tap 0."""
    await start_dut(dut)
    p = params(dut)
    if p["MIN_WIDTH"] > 1:
        w = p["MIN_WIDTH"] - 1
        dev = Dev([(5, 5 + w - 1)] * 18, p)
        good, _, _, _ = check(dut, dev, await run_once(dut, dev))
        assert not good
    w = p["MIN_WIDTH"]                                # exactly wide enough
    dev = Dev([(4, 4 + w - 1)] * 18, p)
    good, ws, wl, target = check(dut, dev, await run_once(dut, dev))
    assert good and (ws, wl) == (4, w)
    dev = Dev([(-5, -1)] * 18, p)                     # never inside
    good, ws, wl, _ = check(dut, dev, await run_once(dut, dev))
    assert not good and wl == 0
    dev = Dev([(0, p["NTAP"] + 5)] * 18, p)           # everywhere
    good, ws, wl, target = check(dut, dev, await run_once(dut, dev))
    assert good and ws == 0 and wl == p["NTAP"] and target == (p["NTAP"] - 1) // 2


@cocotb.test(timeout_time=3_300_000, timeout_unit="ns")
async def glitch_splits_window(dut):
    """A failing tap inside the window splits it: the longer half is used, the first on a tie."""
    await start_dut(dut)
    p = params(dut)
    n = p["NTAP"]
    dev = Dev([(0, n)] * 18, p, glitch={n // 4})
    good, ws, wl, target = check(dut, dev, await run_once(dut, dev))
    assert good and (ws, wl) == (n // 4 + 1, n - n // 4 - 1)
    a = n // 3 + 1                                    # runs a, a and at most a: the first one wins
    dev = Dev([(0, n)] * 18, p, glitch={a, 2 * a + 1})
    good, ws, wl, _ = check(dut, dev, await run_once(dut, dev))
    assert (ws, wl) == (0, a) and good == (a >= p["MIN_WIDTH"])
    dev = Dev([(0, n)] * 18, p, glitch=set(range(1, n, 2)))      # every other tap fails
    good, ws, wl, _ = check(dut, dev, await run_once(dut, dev))
    assert wl == 1 and not good or p["MIN_WIDTH"] <= 1


@cocotb.test(timeout_time=3_600_000, timeout_unit="ns")
async def faulty_pins(dut):
    """A pin stuck at 0 or one swapped with another is found by the walking patterns."""
    await start_dut(dut)
    p = params(dut)
    n = p["NTAP"]
    rng = random.Random(9)
    for k in (0, 7, 10, 13 if p["HAS_A12A13"] else 5, 14, 17):
        dev = Dev([(0, n)] * 18, p, stuck={k: 0})
        good, _, _, _ = check(dut, dev, await run_once(dut, dev))
        assert not good, f"stuck bit {k}"
        dev = Dev([(0, n)] * 18, p, stuck={k: 1})
        good, _, _, _ = check(dut, dev, await run_once(dut, dev))
        assert not good, f"stuck-at-1 bit {k}"
    for _ in range(3):
        a, b = rng.sample([k for k in range(18) if p["HAS_A12A13"] or k not in (12, 13)], 2)
        dev = Dev([(0, n)] * 18, p, swap={a: b})
        good, _, _, _ = check(dut, dev, await run_once(dut, dev))
        assert not good, f"bits {a} and {b} swapped"


@cocotb.test(timeout_time=300_000, timeout_unit="ns")
async def waits_for_idle(dut):
    """With the banks not idle nothing is sent; the run starts once they are."""
    await start_dut(dut)
    p = params(dut)
    dev = Dev(random_windows(random.Random(2), p["NTAP"]), p)
    log = await run_once(dut, dev, idle_delay=9)
    first = min(e[0] for e in log)
    assert first >= 3 + 9, f"first command at {first} while the banks were busy"
    check(dut, dev, log)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def late_echo_is_caught(dut):
    """An echo that arrives after the sampling cycle is read as stale data: no window."""
    await start_dut(dut)
    p = params(dut)
    dev = Dev([(0, p["NTAP"] + 5)] * 18, p)
    dut.dq.value = 0
    dut.dbi_n.value = 0xF
    log = await run_once(dut, dev, delay=p["SAMPLE_DLY"] + 3)
    d = [e for e in log if e[1] == "done"][0][2]
    assert d == (0, 1), f"late echo accepted: {d}"
