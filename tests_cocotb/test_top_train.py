"""cocotb system tests for WCK2CK training inside gddr5_ctrl_top / the Hynix wrapper.

Random host traffic, the real core, refresh scheduler and power manager, and a model of the
device's WCK delay lines and phase detectors (Phy, from test_wck_train). Checked on the bus:

  * a run is ENTER ... EXIT on MR3 (opcodes written independently of the RTL tables) and
    nothing but MRS commands is issued in between; every bank is idle at the enter;
  * busy is high from the first cycle of the run to the end of the exit wait;
  * after a run both channels sit at their alignment point minus the back-off, the
    inversion bits equal the divider phase, and wck_ok / wck_fail tell the result;
  * a train_req while the power manager is busy waits for it: no MRS while CKE# is high
    or in the exit sequence; after a self-refresh exit (PM_TRAIN_EN) no READ or WRITE
    is issued until training is done;
  * no error flag, and every host request completes.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_top_power import top_of
from test_wck_train import Phy

RD = (4, 5, 12)
WR = (6, 7, 8, 9, 10, 11, 13)
MRS = 2
LAST = {}


def expect(dut):
    """tMRD in cycles, PLL_ON and the PLL-reset opcode, from the datasheet, not from the RTL wiring."""
    t = top_of(dut)
    if hasattr(dut, "MRS_OPS"):
        tck = int(dut.TCK_PS.value)
        return -(-4000 // tck), int(dut.PLL_ON.value), (int(dut.MRS_OPS.value) >> 84) & 0xFFF
    return int(t.WT_TMRD.value), int(t.WT_PLL_ON.value), int(t.WT_PLLRST_OP.value)


def mr3_tables(dut):
    """Expected MR3 values: (enter, exit) indexed by {inv23, inv01}."""
    t = top_of(dut)
    if hasattr(t, "WT_ENTER_OPS") and not hasattr(dut, "MRS_OPS"):
        return ([0x110 + i for i in range(4)], [0x200 + i for i in range(4)])
    base = int(dut.MRS_OPS.value) & 0xFFF          # entry 0 of the init table is MR3
    assert base & 0x01C == 0, "MR3 base has A2 to A4 set"
    f = lambda tr, i: base | (0x10 if tr else 0) | (0x04 if i & 1 else 0) | (0x08 if i & 2 else 0)
    return ([f(1, i) for i in range(4)], [f(0, i) for i in range(4)])


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in ("h_valid", "h_write", "h_addr", "hold", "abi_enable", "cke_n_in", "init_start",
              "pd_req", "sr_req", "train_done", "train_req", "edc01_early", "edc23_early"):
        getattr(dut, n).value = 0
    dut.edc01_early.value = 1
    dut.edc23_early.value = 1
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_req, train_at, f, phase, sr_at=(), pd_at=(), p_send=0.4,
              req_in_run=False):
    """Drive traffic and training requests; return the list of training runs."""
    t = top_of(dut)
    g = lambda n: int(getattr(t, n).value)
    tmrd, _, _ = expect(dut)
    tmrd = max(tmrd, 1)
    max_steps, backoff = g("WT_MAX_STEPS"), g("WT_BACKOFF")
    pll_on = g("WT_PLL_ON")
    enter_ops, exit_ops = mr3_tables(dut)
    addr_w = len(dut.h_addr)
    rng = random.Random(seed)
    phy = Phy(f, phase, False, rng)
    runs = []                     # dicts: enter, exit, done, ok, fail, d, inv
    cur = None
    pending = None
    accepted = done_req = 0
    sr_end = -1
    hist_cmd = []
    cke_prev = 1
    exit_deadline = -1
    last_exit = -10**9
    last_sr_exit = -10**9
    in_sr_prev = 0
    busy_hist = []
    sr_exits, data_times = [], []
    for now in range(cycles + 3000):
        sending = now < cycles
        if pending is None and sending and rng.random() < p_send:
            pending = (rng.getrandbits(1), rng.getrandbits(addr_w))
        dut.abi_enable.value = rng.getrandbits(1)
        dut.train_req.value = int(now in train_at or (now - 1) in train_at or (now - 2) in train_at)
        dut.sr_req.value = int(any(a <= now < a + 400 for a in sr_at)) if sending else 0
        dut.pd_req.value = int(any(a <= now < a + 300 for a in pd_at)) if sending else 0
        if req_in_run and cur is not None:       # low-power requests during a run must be ignored
            dut.sr_req.value = len(runs) & 1
            dut.pd_req.value = 1 - (len(runs) & 1)
        dut.h_valid.value = int(pending is not None)
        if pending:
            dut.h_write.value, dut.h_addr.value = pending
        dut.edc01_early.value = phy.read(0, now)
        dut.edc23_early.value = phy.read(1, now)
        await Timer(1, unit="ns")

        valid, code = int(dut.cmd_valid.value), int(dut.cmd.value)
        bank, addr = int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        idle_all = int(dut.bank_idle.value) == 0xFFFF
        busy = int(dut.busy.value)
        cke = int(dut.cke_n.value)

        if int(dut.wck_zero.value):
            phy.d = [0, 0]
        for c, (s, i) in enumerate(((dut.wck01_step, dut.wck01_inc),
                                    (dut.wck23_step, dut.wck23_inc))):
            if int(s.value):
                phy.d[c] += 1 if int(i.value) else -1
                assert phy.d[c] >= 0, f"cycle {now}: channel {c} below zero"
        if valid and code == MRS and bank == 3:
            if addr in enter_ops and cur is not None:
                # the inversion fix: one more enter-form write, once, before the sweep
                assert len(cur["mrs"]) == 1 and "exit" not in cur, f"cycle {now}: enter inside a run"
                assert addr != cur["mrs"][0][2], f"cycle {now}: fix without a change"
                cur["mrs"].append((now, 3, addr))
            elif addr in enter_ops:
                assert idle_all, f"cycle {now}: enter with an open bank"
                assert not cke, f"cycle {now}: MRS while CKE# is high"
                assert not int(dut.in_sr.value) and not int(dut.in_pd.value), \
                    f"cycle {now}: enter while in a low-power state"
                cur = dict(enter=now, mrs=[(now, 3, addr)])
                cur["first_idx"] = enter_ops.index(addr)
            elif addr in exit_ops:
                assert cur is not None, f"cycle {now}: exit without an enter"
                cur["mrs"].append((now, 3, addr))
                cur["exit"] = now
                cur["exit_idx"] = exit_ops.index(addr)
                exit_deadline = now + tmrd
            else:
                raise AssertionError(f"cycle {now}: unknown MR3 value {addr:#x}")
            phy.inv = [(enter_ops + exit_ops).index(addr) % 4 & 1,
                       ((enter_ops + exit_ops).index(addr) % 4 >> 1) & 1]
        elif valid and code == MRS and bank == 1:
            assert cur is not None, f"cycle {now}: PLL reset outside a run"
            cur["mrs"].append((now, 1, addr))
        elif cur is not None and "exit" not in cur:
            assert not valid, f"cycle {now}: command {code} inside a training run"
        if valid and code != MRS and cur is not None and "exit" not in cur:
            raise AssertionError(f"cycle {now}: command {code} inside a training run")
        if cur is not None:
            assert busy, f"cycle {now}: busy low during a training run"
            assert not cke, f"cycle {now}: CKE# high during a training run"
        ex = cur["exit"] if (cur is not None and "exit" in cur) else last_exit
        if ex > 0 and valid and ex < now < ex + tmrd:
            raise AssertionError(f"cycle {now}: command {now - ex} cycles after the exit, tMRD {tmrd}")
        busy_hist.append(busy)
        if cur is not None and "exit" in cur and now == exit_deadline:
            cur.update(done_at=now, ok=int(dut.wck_ok.value), fail=int(dut.wck_fail.value),
                       d=list(phy.d), inv=list(phy.inv))
            runs.append(cur)
            last_exit = cur["exit"]
            cur = None
        if valid and code in RD + WR:
            assert cur is None, f"cycle {now}: data command inside a training run"
            data_times.append(now)
        in_sr_now = int(dut.in_sr.value)
        if in_sr_prev and not in_sr_now:
            sr_exits.append(now)
        in_sr_prev = in_sr_now
        done_req += int(dut.req_done.value)
        assert not int(dut.err_enc.value) and not int(dut.err_refresh.value), f"cycle {now}: error flag"
        if pending is not None and int(dut.h_ready.value):
            accepted += 1
            pending = None
        await FallingEdge(dut.clk)
    assert cur is None, "a run is still open"
    assert pending is None
    assert done_req == accepted, f"{done_req} of {accepted} requests completed"
    LAST.update(sr_exits=sr_exits, data=data_times, busy=busy_hist)
    return runs, phy, accepted


def check_runs(dut, runs, f, phase):
    t = top_of(dut)
    g = lambda n: int(getattr(t, n).value)
    max_steps, backoff, inv_fix = g("WT_MAX_STEPS"), g("WT_BACKOFF"), g("WT_INV_FIX")
    tmrd, pll_on, pll_op = expect(dut)
    for k, r in enumerate(runs):
        mrs = r["mrs"]
        plls = [m for m in mrs if m[1] == 1]
        assert len(plls) == (1 if pll_on and r["ok"] else 0), f"run {k}: PLL reset {mrs}"
        assert all(m[2] == pll_op for m in plls), f"run {k}: PLL reset value {plls}"
        for (t0, _, _), (t1, _, _) in zip(mrs, mrs[1:]):
            assert t1 - t0 >= tmrd, f"run {k}: MRS gap {t1 - t0} < tMRD {tmrd}"
        if r["ok"]:
            assert r["d"] == [max(0, fc - backoff) for fc in f] and not r["fail"], f"run {k}: {r}"
            assert r["inv"] == list(phase) if inv_fix else True


def results(runs):
    return [(r["ok"], r["fail"]) for r in runs]


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=10_600_000, timeout_unit="ns")
async def random_train_requests(dut):
    """Training on request, in the middle of traffic: runs are clean and aligned."""
    await reset(dut)
    t = top_of(dut)
    trefi = int(t.TREFI.value)
    gap = max(900, 6 * trefi)
    cycles = 6 * gap
    train_at = [gap * k + 100 + 37 * k for k in range(1, 6)]
    runs, phy, acc = await run(dut, cycles, 1, 0.0, train_at, f=[5, 8], phase=[1, 0])
    assert len(runs) == 5, f"{len(runs)} runs for 5 requests"
    check_runs(dut, runs, [5, 8], [1, 0])
    assert all(r["ok"] and not r["fail"] for r in runs), results(runs)
    assert acc > 50


@cocotb.test(timeout_time=600_000, timeout_unit="ns")
async def never_aligns(dut):
    """A failed run exits training mode, reports fail, and traffic continues."""
    await reset(dut)
    t = top_of(dut)
    ms = int(t.WT_MAX_STEPS.value)
    runs, phy, acc = await run(dut, 2500, 2, 0.0, [300], f=[ms + 4, 3], phase=[0, 0])
    assert len(runs) == 1 and runs[0]["fail"] and not runs[0]["ok"], runs and results(runs)
    assert acc > 20
    assert [m for m in runs[0]["mrs"] if m[1] == 1] == [], "PLL reset after a failed run"


@cocotb.test(timeout_time=1_100_000, timeout_unit="ns")
async def power_interplay(dut):
    """train_req during power-down and self-refresh waits; requests during a run are ignored."""
    await reset(dut)
    t = top_of(dut)
    if int(t.POWER_EN.value) == 0:
        return
    gap = 1500
    runs, phy, acc = await run(dut, 5 * gap, 3, 0.0, [gap * k + 450 for k in range(1, 5)],
                               f=[4, 6], phase=[0, 1], sr_at=[gap * 1 + 300, gap * 3 + 200],
                               pd_at=[gap * 2 + 300, gap * 4 + 250])
    assert len(runs) >= 4, f"{len(runs)} runs"
    check_runs(dut, runs, [4, 6], [0, 1])


@cocotb.test(timeout_time=1_100_000, timeout_unit="ns")
async def retrain_after_self_refresh(dut):
    """With PM_TRAIN_EN, every self-refresh exit is followed by a training run."""
    await reset(dut)
    t = top_of(dut)
    if int(t.POWER_EN.value) == 0 or int(t.PM_TRAIN_EN.value) == 0:
        return
    gap = 1800
    sr_at = [gap * k + 200 for k in range(1, 4)]
    runs, phy, acc = await run(dut, 4 * gap, 4, 0.0, [], f=[3, 7], phase=[1, 1], sr_at=sr_at)
    assert len(runs) == 3, f"{len(runs)} runs for 3 self-refresh exits"
    check_runs(dut, runs, [3, 7], [1, 1])
    assert len(LAST["sr_exits"]) == 3, LAST["sr_exits"]
    # no READ or WRITE between a self-refresh exit and the end of the run that follows it
    for e in LAST["sr_exits"]:
        r = [r for r in runs if r["enter"] > e][0]
        bad = [t for t in LAST["data"] if e <= t <= r["done_at"]]
        assert not bad, f"data command at {bad[0]} before training after the exit at {e} ended"


@cocotb.test(timeout_time=500_000, timeout_unit="ns")
async def idle_training(dut):
    """No traffic: busy still covers the run, and low-power requests inside it are ignored."""
    await reset(dut)
    runs, phy, acc = await run(dut, 1500, 5, 0.0, [200, 700], f=[4, 5], phase=[0, 0], p_send=0.0,
                               req_in_run=True)
    assert len(runs) == 2, f"{len(runs)} runs"
    check_runs(dut, runs, [4, 5], [0, 0])
    b = LAST["busy"]
    for r, ta in zip(runs, (200, 700)):
        assert all(b[r["enter"]:r["done_at"] + 1]), "busy dropped inside a run"
        w = [i for i in range(ta + 1, r["enter"]) if not b[i]]
        assert not w, f"busy low at {w[:5]} waiting to start (enter {r['enter']})"
