"""Lifecycle stimulus, checker and coverage for gddr5_ctrl_top: power-up, low power, WCK2CK training.

Stimulus: a second agent (`LifeAgent`) drives the control inputs (init_start, pd_req, sr_req,
train_req) with `LifeItem`s while the host agent sends requests. The BFM answers the training
phase detectors from a delay-line model (`TopBfm.set_phy`).

Checker (`LifeChecker`): protocol rules and reference models written outside the RTL.
  * init: lock-step against the InitModel of tests_cocotb/test_init.py in every cycle (RESET#,
    init_done, the command on the bus, the MRS fields, busy, refresh debt zero, no request done);
  * low power: the entry, dwell, exit and busy rules of tests_cocotb/test_top_power.py;
  * training: the run rules of tests_cocotb/test_top_train.py and the aligned delay values;
  * everywhere: no error flag, device pins equal the encoder reference one cycle later, every
    accepted request completes.
The request-level plan check of uvm_scoreboard.py is not used here: refresh, power and training
commands interleave with the requests and no independent plan model for that exists in this
environment. Per-command legality is therefore NOT checked in these configurations.
"""

import sys
from pathlib import Path

from cocotb.triggers import RisingEdge
from pyuvm import (ConfigDB, uvm_analysis_port, uvm_component, uvm_driver, uvm_sequence,
                   uvm_sequence_item, uvm_sequencer, uvm_subscriber)

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tests_cocotb"))
from test_cmd_enc import expected as pins_expected                    # noqa: E402
from uvm_mask import MaskTracker, norm                                # noqa: E402,F401
from test_init import InitModel, NOP, MRS, PREALL, REF                # noqa: E402

RD = (4, 5, 12)
WR = (6, 7, 8, 9, 10, 11, 13)
SRE = 18
NAMES = {1: "NOP", 2: "MRS", 3: "ACT", 4: "RD", 5: "RDA", 6: "WOM", 7: "WOMA", 8: "WSM",
         9: "WSMA", 10: "WDM", 11: "WDMA", 12: "RDTR", 13: "WRTR", 14: "PRE", 15: "PREALL",
         17: "REF", 18: "SRE"}


# ---- stimulus -------------------------------------------------------------------------

class LifeItem(uvm_sequence_item):
    """kind: init | pd | sr | train | idle; cycles: how long the control input stays high."""

    def __init__(self, name="life", kind="idle", cycles=1):
        super().__init__(name)
        self.kind, self.cycles = kind, cycles


class LifeDriver(uvm_driver):
    SIGNAL = {"init": "init_start", "pd": "pd_req", "sr": "sr_req", "train": "train_req"}

    def build_phase(self):
        self.bfm = ConfigDB().get(self, "", "bfm")

    async def run_phase(self):
        while True:
            item = await self.seq_item_port.get_next_item()
            sig = self.SIGNAL.get(item.kind)
            if sig:
                self.bfm.ctl[sig] = 1
            for _ in range(item.cycles):
                await RisingEdge(self.bfm.dut.clk)
            if sig:
                self.bfm.ctl[sig] = 0
            self.seq_item_port.item_done()


class LifeAgent(uvm_component):
    def build_phase(self):
        self.seqr = uvm_sequencer("seqr", self)
        self.driver = LifeDriver("driver", self)

    def connect_phase(self):
        self.driver.seq_item_port.connect(self.seqr.seq_item_export)


class LifeSeq(uvm_sequence):
    async def put(self, kind, cycles=1):
        item = LifeItem("li", kind, cycles)
        await self.start_item(item)
        await self.finish_item(item)


class InitSeq(LifeSeq):
    """Wait `start` cycles, pulse init_start for one cycle."""

    def __init__(self, name="init", start=4):
        super().__init__(name)
        self.delay = start

    async def body(self):
        await self.put("idle", self.delay)
        await self.put("init", 1)


class PowerSeq(LifeSeq):
    """Random power-down and self-refresh requests (as in tests_cocotb/test_top_power.py):
    every `mean` cycles on average the request changes to none (30 %), self-refresh (`bias_sr`) or
    power-down, for `cycles` cycles in total."""

    def __init__(self, name="power", seed=0, cycles=2000, mean=50, bias_sr=0.4, first=0):
        super().__init__(name)
        self.seed, self.cycles, self.mean, self.bias_sr, self.first = seed, cycles, mean, bias_sr, first

    async def body(self):
        import random
        rng = random.Random(self.seed)
        used = 0
        if self.first:
            await self.put("idle", self.first)
            used += self.first
        while used < self.cycles:
            n = max(1, int(rng.expovariate(1.0 / self.mean)))
            r = rng.random()
            kind = "idle" if r < 0.3 else ("sr" if r < 0.3 + self.bias_sr else "pd")
            await self.put(kind, n)
            used += n


class TrainSeq(LifeSeq):
    """Training requests (three cycles high, as in tests_cocotb/test_top_train.py) at the given
    cycles; `lowpower` optionally holds pd or sr requests for 300 cycles from the given cycles."""

    def __init__(self, name="train", at=(), lowpower=()):
        super().__init__(name)
        self.events = sorted([(a, "train", 3) for a in at] + [(a, k, 300) for a, k in lowpower])

    async def body(self):
        now = 0
        for at, kind, n in self.events:
            if at > now:
                await self.put("idle", at - now)
                now = at
            await self.put(kind, n)
            now += n


class TrainThenPowerSeq(LifeSeq):
    """A training request, then a pd or sr request `offset` cycles later (while the run is waiting
    for the scheduler to drain or is active), held for 300 cycles; one case per (offset, kind)."""

    def __init__(self, name="train_then_power", offsets=(2, 10, 25, 45), gap=700):
        super().__init__(name)
        self.offsets, self.gap = offsets, gap

    async def body(self):
        kinds = ("pd", "sr")
        for k, off in enumerate(self.offsets):
            for kind in kinds:
                await self.put("idle", 200)
                await self.put("train", 3)
                await self.put("idle", off)
                await self.put(kind, 300)
                await self.put("idle", self.gap)


# ---- checker --------------------------------------------------------------------------

class LifeChecker(uvm_subscriber):
    MAX_MESSAGES = 20
    DRAIN_LATENCY = 4          # cycles from a training request until the scheduler stops issuing

    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        self.bfm = bfm
        g = bfm.param
        self.ev_ap = uvm_analysis_port("ev_ap", self)
        self.abi_low = g("ABI_MAX_LOW")
        self.masks = MaskTracker(bfm)
        self.has_init, self.has_power, self.has_train = g("INIT_EN"), g("POWER_EN"), g("WCK_TRAIN_EN")
        self.n_errors, self.messages = 0, []
        self.accepted = self.done = 0
        self.prev = None
        self.hist = []
        # init
        self.ip = None
        if self.has_init:
            self.ip = dict(T_RESET=g("INIT_T_RESET"), T_ATS=g("INIT_T_ATS"), T_ATH=g("INIT_T_ATH"),
                           T_PWR=g("INIT_T_PWR"), CKE_AT_RESET=g("INIT_CKE_AT_RESET"),
                           NOP_COUNT=g("INIT_NOP_COUNT"), TRP=g("TRP"), TMRD=g("INIT_TMRD"),
                           WCK_WAIT=g("INIT_WCK_WAIT"), TRFC=g("TRFC"), N_MRS=g("INIT_N_MRS"),
                           N_MRS_A=g("INIT_N_MRS_A"))
            bv, ov = g("INIT_MRS_BANKS"), g("INIT_MRS_OPS")
            self.imodel = InitModel(self.ip, [(bv >> (4 * i)) & 0xF for i in range(16)],
                                    [(ov >> (12 * i)) & 0xFFF for i in range(16)])
            self.sch = self.imodel.schedule(10 ** 9)       # "not started"
            self.started = False
            self.init_refs_after = 0
            self.prev_cke = None
        # low power
        if self.has_power:
            self.pp = dict(tcke=g("PM_TCKE"), tpd=g("PM_TPD"), tcksre=g("PM_TCKSRE"),
                           tcksrx=g("PM_TCKSRX"), txpn=g("PM_TXPN"), txsnrw=g("PM_TXSNRW"),
                           trfc=g("TRFC"), trdsre=g("PM_TRDSRE"), twrsre=g("PM_TWRSRE"),
                           due=g("PM_DUE_DEBT"), max_debt=g("MAX_DEBT"))
            p = self.pp
            self.d_pd, self.d_sr = max(p["tpd"], p["tcke"]), max(p["tcke"], p["tcksre"] + p["tcksrx"])
            self.w_xpn, self.w_xsr = max(p["txpn"], p["tcke"]), max(p["txsnrw"], p["tcke"])
            self.ck_prev = None
            self.last_rd = self.last_wr = self.exit_u = -10 ** 9
            self.entry_u = -10 ** 9
            self.mode = self.last_mode = None
            self.post = None
            self.stats = dict(pd=0, sr=0, sr_ref=0, pd_ended_by_refresh=0)
        # training
        if self.has_train:
            self.tmrd = max(g("WT_TMRD"), 1)
            self.pll_on, self.pll_op = g("WT_PLL_ON"), g("WT_PLLRST_OP")
            self.backoff, self.inv_fix = g("WT_BACKOFF"), g("WT_INV_FIX")
            self.runs, self.cur = [], None
            self.exit_deadline, self.last_exit = -1, -10 ** 9
            self.in_sr_prev = 0
            self.sr_exits, self.data_times, self.busy_hist = [], [], []
            self.train_req_prev = 0
            self.pending_since = None     # cycle of a training request that has not started yet
            self.max_wait_cmds = 0

    # -- helpers
    def error(self, cycle, text):
        self.n_errors += 1
        if len(self.messages) < self.MAX_MESSAGES:
            self.messages.append(f"cycle {cycle}: {text}")
            self.logger.error("cycle %d: %s", cycle, text)

    def idle(self):
        return self.accepted == self.done and self.masks.idle()

    def emit(self, *ev):
        self.ev_ap.write(ev)

    # -- per cycle
    def write(self, t):
        now = t.cycle
        self.hist.append(t)
        for name, v in zip(("err_bank", "err_timing", "err_enc"), t.errs):
            if v:
                self.error(now, f"{name} high")
        if t.err_refresh:
            self.error(now, "err_refresh high")
        mask_exp = self.masks.step(t, NAMES.get(t.code, "NOP") if t.valid else None, self.error)
        if self.prev is not None:
            exp = mask_exp or pins_expected(*self.prev, abi_max_low=self.abi_low)
            if t.pins != exp:
                self.error(now, f"pins {t.pins} != {exp} for {self.prev}")
        self.prev = (NAMES.get(t.code, "NOP") if t.valid else "DES",
                     t.bank if t.valid else 0, t.addr if t.valid else 0, t.abi)
        if self.has_init:
            self.init_step(t)
        elif not self.has_power and not self.has_train and t.cke_n:
            self.error(now, "cke_n high with no sequencer to raise it")
        if self.has_power:
            self.power_step(t)
        if self.has_train:
            self.train_step(t)
        if (self.has_init and not self.has_power and not self.has_train
                and t.hold and t.valid and self.started and t.init_done):
            self.error(now, "command issued during hold after init")
        self.done += t.req_done
        if t.accepted:
            self.accepted += 1
            if self.has_init and not t.init_done:
                self.emit("init", "req_during")
            if self.has_power and t.cke_n:
                self.emit("power", "req_in_" + ("sr" if self.mode == "SR" else "pd"))
            if self.has_train and self.cur is not None:
                self.emit("train", "req_in_run")

    # -- power-up
    def init_step(self, t):
        now = t.cycle
        if not self.started and t.ctl[0]:
            self.started = True
            self.sch = self.imodel.schedule(now)
            self.emit("init", "start")
        sch = self.sch
        exp = self.imodel.outputs(now, sch)
        in_init = now < sch["done"]
        if t.reset_dev_n != exp["reset_n"]:
            self.error(now, f"reset_dev_n {t.reset_dev_n}, model {exp['reset_n']}")
        if t.init_done != exp["done"]:
            self.error(now, f"init_done {t.init_done}, model {exp['done']}")
        if in_init:
            if (t.valid, t.code) != (exp["valid"], exp["cmd"]):
                self.error(now, f"bus {t.valid},{t.code}, model {exp['valid']},{exp['cmd']}")
            if t.code == MRS and (t.bank, t.addr) != (exp["bank"], exp["addr"]):
                self.error(now, f"MRS fields {(t.bank, t.addr)}, model {(exp['bank'], exp['addr'])}")
            if now > sch["start"] and not t.busy:
                self.error(now, "busy low during the sequence")
            if t.ref_debt != 0:
                self.error(now, "refresh debt during init")
            if t.req_done:
                self.error(now, "request done during init")
            if t.hold:
                self.emit("init", "hold_during")
        elif t.valid and t.code == REF:
            self.init_refs_after += 1
            if self.init_refs_after == 1:
                self.emit("init", "ref_after")
        if self.prev_cke is not None and t.cke_n != self.prev_cke:
            self.error(now, f"cke_n pin {t.cke_n}, expected {self.prev_cke}")
        if not self.has_power:
            self.prev_cke = exp["cke"] if in_init else 0

    # -- low power (port of tests_cocotb/test_top_power.py)
    def power_step(self, t):
        now, p = t.cycle, self.pp
        idle_all = t.bank_idle == 0xFFFF
        pd, sr = t.ctl[1], t.ctl[2]
        self.hist_p = getattr(self, "hist_p", [])
        self.hist_p.append((t.valid, t.code, idle_all, t.ref_debt, t.busy, pd, sr))
        hist = self.hist_p
        if t.ref_debt > p["max_debt"]:
            self.error(now, f"refresh debt {t.ref_debt} above the limit")
        u = now - 1
        if u >= 4:
            ck_u, ck_p = t.cke_n, self.ck_prev
            v_u, c_u, idle_u, debt_u, busy_u, _, _ = hist[u]
            nm = NAMES.get(c_u, c_u)
            if ck_u and not ck_p:                              # entry
                if v_u and c_u != SRE:
                    self.error(u, f"entry with {nm}")
                if not idle_u:
                    self.error(u, "entry with a bank not idle")
                if u - self.last_rd < p["trdsre"]:
                    self.error(u, f"entry {u - self.last_rd} after a READ")
                if u - self.last_wr < p["twrsre"]:
                    self.error(u, f"entry {u - self.last_wr} after a WRITE")
                if u - self.exit_u < p["tcke"]:
                    self.error(u, f"CKE# low only {u - self.exit_u} cycles")
                self.mode = "SR" if v_u else "PD"
                self.entry_u = u
                self.stats["sr" if v_u else "pd"] += 1
                self.emit("power", "sr_entry" if v_u else "pd_entry")
                self.post = None
            elif ck_u and ck_p:
                if v_u:
                    self.error(u, f"command {nm} while CKE# is high")
            elif not ck_u and ck_p and self.mode is None:      # CKE# released after reset
                self.mode = None
            elif not ck_u and ck_p:                            # exit
                if v_u:
                    self.error(u, "command during exit")
                dwell = self.d_sr if self.mode == "SR" else self.d_pd
                if u - self.entry_u < dwell:
                    self.error(u, f"{self.mode} for {u - self.entry_u} < {dwell}")
                _, _, _, dbg, _, pd_d, sr_d = hist[u - 1]
                if self.mode == "PD":
                    if pd_d and not sr_d:
                        if dbg < p["due"]:
                            self.error(u, f"power-down left with debt {dbg} < {p['due']}")
                        self.stats["pd_ended_by_refresh"] += 1
                        self.emit("power", "pd_end_by_refresh")
                    else:
                        self.emit("power", "pd_end_by_request")
                self.exit_u = u
                self.last_mode = self.mode
                self.post = [self.mode, u, None]
            elif self.post is not None and v_u:                # first commands after exit
                kind, x, r = self.post
                if kind == "PD":
                    if u < x + self.w_xpn:
                        self.error(u, f"command {u - x} after power-down exit")
                    self.post = None
                elif r is None:
                    if u < x + self.w_xsr:
                        self.error(u, f"command {u - x} after self-refresh exit")
                    if c_u != REF:
                        self.error(u, f"{nm} before the exit REFRESH")
                    self.post[2] = u
                    self.stats["sr_ref"] += 1
                    self.emit("power", "sr_exit_ref")
                else:
                    if u < r + p["trfc"]:
                        self.error(u, f"command {u - r} after the exit REFRESH")
                    self.post = None
            if self.mode == "SR" and ck_u and u - self.entry_u >= 3 and debt_u != 0:
                self.error(u, f"refresh debt {debt_u} in self-refresh")
            if self.mode == "PD" and ck_u and ck_p and u - self.entry_u >= self.d_pd + 2 \
                    and debt_u > p["due"]:
                self.error(u, f"power-down with debt {debt_u} > {p['due']}")
            if ck_u:
                if not busy_u:
                    self.error(u, "busy low with CKE# high")
            elif self.exit_u >= 0 and self.last_mode is not None:
                end = self.exit_u + (self.w_xpn - 1 if self.last_mode == "PD" else self.w_xsr + p["trfc"])
                if self.exit_u <= u <= end and not busy_u:
                    self.error(u, f"busy low {u - self.exit_u} cycles after the exit")
            if v_u and c_u in RD:
                self.last_rd = u
            if v_u and c_u in WR:
                self.last_wr = u
        self.ck_prev = t.cke_n

    # -- training (port of tests_cocotb/test_top_train.py)
    def train_step(self, t):
        now, phy = t.cycle, self.bfm.phy
        if phy is None:                       # no training scenario attached yet
            self.busy_hist.append(t.busy)
            return
        enter_ops, exit_ops = self.bfm.mr3
        valid, code, bank, addr = t.valid, t.code, t.bank, t.addr
        idle_all = t.bank_idle == 0xFFFF
        for ch, (step, _) in enumerate(t.wck_steps):
            if phy.d[ch] < 0:
                self.error(now, f"channel {ch} below zero")
        cur = self.cur
        # A training request drains the scheduler: no new ACTIVE, READ or WRITE a few cycles later,
        # while the run waits for the banks to close.
        req = t.ctl[3]
        if req and not self.train_req_prev and cur is None and self.pending_since is None:
            self.pending_since = now
        self.train_req_prev = req
        if self.pending_since is not None:
            late = now - self.pending_since
            if valid and code == MRS and bank == 3:
                self.pending_since = None
            elif valid and (code == 3 or code in RD + WR):
                self.max_wait_cmds = max(self.max_wait_cmds, late)
                if late > self.DRAIN_LATENCY:
                    self.error(now, f"{NAMES.get(code, code)} issued {late} cycles after the training request")
        if valid and code == MRS and bank == 3:
            if addr in enter_ops and cur is not None:
                if not (len(cur["mrs"]) == 1 and "exit" not in cur):
                    self.error(now, "enter inside a run")
                elif addr == cur["mrs"][0][2]:
                    self.error(now, "inversion fix without a change")
                cur["mrs"].append((now, 3, addr))
                self.emit("train", "fix")
            elif addr in enter_ops:
                if not idle_all:
                    self.error(now, "enter with an open bank")
                if t.cke_n:
                    self.error(now, "MRS while CKE# is high")
                if t.in_sr or t.in_pd:
                    self.error(now, "enter while in a low-power state")
                self.cur = cur = dict(enter=now, mrs=[(now, 3, addr)])
                self.emit("train", "from_" + self.start_context(now))
            elif addr in exit_ops:
                if cur is None:
                    self.error(now, "exit without an enter")
                else:
                    cur["mrs"].append((now, 3, addr))
                    cur["exit"] = now
                    self.exit_deadline = now + self.tmrd
            else:
                self.error(now, f"unknown MR3 value {addr:#x}")
        elif valid and code == MRS and bank == 1:
            if cur is None:
                self.error(now, "PLL reset outside a run")
            else:
                cur["mrs"].append((now, 1, addr))
        elif cur is not None and "exit" not in cur and valid:
            self.error(now, f"command {code} inside a training run")
        if valid and code != MRS and cur is not None and "exit" not in cur:
            self.error(now, f"command {code} inside a training run")
        if cur is not None:
            if not t.busy:
                self.error(now, "busy low during a training run")
            if t.cke_n:
                self.error(now, "CKE# high during a training run")
        ex = cur["exit"] if (cur is not None and "exit" in cur) else self.last_exit
        if ex > 0 and valid and ex < now < ex + self.tmrd:
            self.error(now, f"command {now - ex} cycles after the exit, tMRD {self.tmrd}")
        self.busy_hist.append(t.busy)
        if cur is not None and "exit" in cur and now == self.exit_deadline:
            cur.update(done_at=now, ok=t.wck_ok, fail=t.wck_fail, d=list(phy.d), inv=list(phy.inv),
                       f=list(phy.f), phase=list(phy.phase))
            self.runs.append(cur)
            self.last_exit = cur["exit"]
            self.cur = None
            self.emit("train", "ok" if t.wck_ok else "fail")
            if t.wck_ok and self.pll_on and any(m[1] == 1 for m in cur["mrs"]):
                self.emit("train", "pll_reset")
        if valid and code in RD + WR:
            if self.cur is not None:
                self.error(now, "data command inside a training run")
            self.data_times.append(now)
        if self.in_sr_prev and not t.in_sr:
            self.sr_exits.append(now)
            self.last_sr_exit = now
        if self.last_pd_exit_pending(t):
            self.last_pd_exit = now
        self.in_sr_prev = t.in_sr
        self.in_pd_prev = t.in_pd

    def start_context(self, now):
        """What the run follows: a self-refresh exit, a power-down exit, or plain traffic/idle."""
        sr = getattr(self, "last_sr_exit", -10 ** 9)
        pd = getattr(self, "last_pd_exit", -10 ** 9)
        last_run = self.last_exit
        if sr > last_run and now - sr < 1000:
            return "sr_exit"
        if pd > last_run and now - pd < 1000:
            return "pd_exit"
        return "request"

    def last_pd_exit_pending(self, t):
        return bool(getattr(self, "in_pd_prev", 0) and not t.in_pd)

    # -- end of run
    def check_phase(self):
        if self.accepted != self.done:
            self.error(-1, f"{self.accepted} requests accepted, {self.done} completed")
        if self.has_init and not self.started:
            self.error(-1, "init was never started")
        if self.has_train:
            self.check_runs()
        assert self.n_errors == 0, (f"{self.n_errors} lifecycle errors; first:\n  "
                                    + "\n  ".join(self.messages))

    def check_runs(self):
        if self.cur is not None:
            self.error(-1, "a training run is still open")
        for k, r in enumerate(self.runs):
            plls = [m for m in r["mrs"] if m[1] == 1]
            if len(plls) != (1 if self.pll_on and r["ok"] else 0):
                self.error(-1, f"run {k}: PLL reset {r['mrs']}")
            if any(m[2] != self.pll_op for m in plls):
                self.error(-1, f"run {k}: PLL reset value {plls}")
            for (t0, _, _), (t1, _, _) in zip(r["mrs"], r["mrs"][1:]):
                if t1 - t0 < self.tmrd:
                    self.error(-1, f"run {k}: MRS gap {t1 - t0} < tMRD {self.tmrd}")
            if r["ok"]:
                want = [max(0, fc - self.backoff) for fc in r["f"]]
                if r["d"] != want or r["fail"]:
                    self.error(-1, f"run {k}: delays {r['d']}, expected {want}, fail {r['fail']}")
                if self.inv_fix and r["inv"] != r["phase"]:
                    self.error(-1, f"run {k}: inversion {r['inv']}, expected {list(phy.phase)}")

    def report_phase(self):
        extra = ""
        if self.has_power:
            extra += f", power {self.stats}"
        if self.has_train:
            extra += f", training runs {len(self.runs)} ({sum(r['ok'] for r in self.runs)} ok)"
        self.logger.info("lifecycle: %d requests accepted and completed, %d errors%s",
                         self.done, self.n_errors, extra)


# ---- coverage -------------------------------------------------------------------------

class LifeCoverage(uvm_subscriber):
    """One bin per kind of event the checker emits. Bins that the configuration cannot produce are
    left out. Percentages are over these bins only."""

    def build_phase(self):
        from cocotb_coverage.coverage import CoverPoint, coverage_section
        g = ConfigDB().get(self, "", "bfm").param
        points = []
        if g("INIT_EN"):
            points.append(CoverPoint("top.life.init", xf=lambda e: e[1] if e[0] == "init" else None,
                                     bins=["start", "req_during", "hold_during", "ref_after"]))
        if g("POWER_EN"):
            points.append(CoverPoint("top.life.power", xf=lambda e: e[1] if e[0] == "power" else None,
                                     bins=["pd_entry", "sr_entry", "pd_end_by_refresh",
                                           "pd_end_by_request", "sr_exit_ref", "req_in_pd",
                                           "req_in_sr"]))
        if g("WCK_TRAIN_EN"):
            bins = ["ok", "fail", "fix", "from_request", "req_in_run"]
            if g("WT_PLL_ON"):
                bins.append("pll_reset")
            if g("POWER_EN") and g("PM_TRAIN_EN"):
                bins.append("from_sr_exit")
                if g("PM_TRAIN_PD"):
                    bins.append("from_pd_exit")
            points.append(CoverPoint("top.life.train", xf=lambda e: e[1] if e[0] == "train" else None,
                                     bins=bins))

        if points:
            @coverage_section(*points)
            def sample(e):
                pass
            self._sample = sample
        else:
            self._sample = lambda e: None       # refresh only: no lifecycle bins

    def write(self, e):
        self._sample(e)
