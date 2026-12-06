"""cocotb tests for gddr5_power against a time-stamp reference model.

The RTL is a state machine with down-counters. The model keeps, instead, the cycle in
which each state was left or each command seen, and decides every transition by
comparing the current cycle with those stamps. Both see the same random inputs and
every output is compared in every cycle.

Conventions: a decision taken in cycle c with the inputs of cycle c shows as the new
state in cycle c + 1. A wait of N cycles (N > 1) loads a counter with N - 1, so that a
state entered in cycle s may leave in cycle s + N - 1 and the next state starts in s + N;
for N <= 1 it leaves in its first cycle.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

RD, RDA, RDTR = 4, 5, 12
WRS = (6, 7, 8, 9, 10, 11, 13)
OTHER = (1, 3, 14, 15, 17)          # NOP, ACT, PRE, PREALL, REF
SRE, REF = 18, 17

NAMES = ("TCKE", "TCKSRE", "TCKSRX", "TPD", "TXPN", "TXSNRW", "TRFC", "TRDSRE", "TWRSRE",
         "TRAIN_EN", "TRAIN_PD")


class PowerModel:
    def __init__(self, p):
        self.p = p
        self.st = "OFF"
        self.mode_sr = 0
        self.t_rd = self.t_wr = None        # cycle of the last READ / WRITE
        self.t_mark = None                  # cycle the current wait started
        self.d_pd = max(p["TPD"], p["TCKE"])
        self.d_sr = max(p["TCKE"], p["TCKSRE"] + p["TCKSRX"])
        self.w_xpn = max(p["TXPN"], p["TCKE"])
        self.w_xsr = max(p["TXSNRW"], p["TCKE"])
        self.visits = {}

    @staticmethod
    def wait_ok(c, mark, n):
        return c >= mark + max(n, 1)

    def outputs(self):
        s, sr = self.st, self.mode_sr
        return dict(
            cke_n=int(s in ("ENTRY", "PD", "SR")),
            pm_valid=int((s == "ENTRY" and sr) or s == "REF"),
            pm_cmd=REF if s == "REF" else SRE,
            drain=int(s == "DRAIN"),
            hold=int(s not in ("OFF", "ACT", "DRAIN")),
            ref_sync=int(bool(sr) and s in ("ENTRY", "SR", "XSR", "REF", "RFC")),
            in_pd=int(s == "PD"), in_sr=int(s == "SR"),
            need_train=int(s == "TRAIN"), busy=int(s not in ("OFF", "ACT")))

    def step(self, c, i):
        """Advance one cycle with the inputs of cycle c."""
        p = self.p
        rd_zero = self.t_rd is None or c >= self.t_rd + max(p["TRDSRE"], 1)
        wr_zero = self.t_wr is None or c >= self.t_wr + max(p["TWRSRE"], 1)
        quiet = rd_zero and wr_zero and i["all_idle"] and not i["obs_valid"]
        s, nxt = self.st, self.st
        if s == "OFF":
            if i["en"]:
                nxt = "ACT"
        elif s == "ACT":
            if i["req_sr"] or (i["req_pd"] and not i["ref_due"]):
                nxt, self.mode_sr = "DRAIN", i["req_sr"]
        elif s == "DRAIN":
            if not self.mode_sr and i["req_sr"]:
                self.mode_sr = 1
            elif not (i["req_sr"] if self.mode_sr else i["req_pd"]):
                nxt = "ACT"
            elif quiet and (self.mode_sr or not i["ref_due"]):
                nxt, self.t_mark = "ENTRY", c + 1       # the entry cycle
        elif s == "ENTRY":
            nxt = "SR" if self.mode_sr else "PD"
        elif s == "PD":
            if self.wait_ok(c, self.t_mark, self.d_pd) and (
                    not i["req_pd"] or i["ref_due"] or i["req_sr"]):
                nxt, self.t_mark = "XPD", c
        elif s == "SR":
            if self.wait_ok(c, self.t_mark, self.d_sr) and not i["req_sr"]:
                nxt, self.t_mark = "XSR", c
        elif s == "XPD":
            if self.wait_ok(c, self.t_mark, self.w_xpn):
                nxt = "TRAIN" if (p["TRAIN_EN"] and p["TRAIN_PD"]) else "ACT"
        elif s == "XSR":
            if self.wait_ok(c, self.t_mark, self.w_xsr):
                nxt = "REF"
        elif s == "REF":
            nxt, self.t_mark = "RFC", c
        elif s == "RFC":
            if self.wait_ok(c, self.t_mark, p["TRFC"]):
                nxt = "TRAIN" if p["TRAIN_EN"] else "ACT"
        elif s == "TRAIN":
            if i["train_done"]:
                nxt = "ACT"
        # the stamps of the commands on the bus this cycle
        if i["obs_valid"] and i["obs_cmd"] in (RD, RDA, RDTR):
            self.t_rd = c
        if i["obs_valid"] and i["obs_cmd"] in WRS:
            self.t_wr = c
        if nxt != s:
            self.visits[(s, nxt)] = self.visits.get((s, nxt), 0) + 1
        self.st = nxt


def read_params(dut):
    return {k: int(getattr(dut, k).value) for k in NAMES}


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in ("en", "req_pd", "req_sr", "ref_due", "train_done", "all_idle", "obs_valid", "obs_cmd"):
        getattr(dut, n).value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, en_at=5, p_req=0.02, p_idle=0.1, p_bus=0.25, p_due=0.01,
              p_train=0.05, bias_sr=0.3):
    rng = random.Random(seed)
    p = read_params(dut)
    model = PowerModel(p)
    req_pd = req_sr = ref_due = all_idle = 0
    stats = {}
    for c in range(cycles):
        if rng.random() < p_req:
            kind = rng.random()
            req_pd, req_sr = (0, 0) if kind < 0.3 else ((0, 1) if kind < 0.3 + bias_sr else (1, 0))
            if rng.random() < 0.1:
                req_pd = req_sr = 1
        if rng.random() < p_due:
            ref_due ^= 1
        if rng.random() < p_idle:
            all_idle ^= 1
        obs_valid = int(rng.random() < p_bus)
        obs_cmd = rng.choice((RD, RDA, RDTR) + WRS + OTHER) if obs_valid else 0
        i = dict(en=int(c >= en_at), req_pd=req_pd, req_sr=req_sr, ref_due=ref_due,
                 train_done=int(rng.random() < p_train), all_idle=all_idle,
                 obs_valid=obs_valid, obs_cmd=obs_cmd)
        for k, v in i.items():
            getattr(dut, k).value = v
        await Timer(1, unit="ns")
        exp = model.outputs()
        got = {k: int(getattr(dut, k).value) for k in exp}
        if not exp["pm_valid"]:
            got["pm_cmd"] = exp["pm_cmd"] = 0       # the command code matters only when valid
        assert got == exp, f"cycle {c}: state {model.st}: DUT {got} != model {exp}"
        stats[model.st] = stats.get(model.st, 0) + 1
        model.step(c, i)
        await FallingEdge(dut.clk)
    return stats, model.visits, p


def need(visits, *edges):
    missing = [e for e in edges if visits.get(e, 0) == 0]
    assert not missing, f"never exercised: {missing}"


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=6_100_000, timeout_unit="ns")
async def random_traffic(dut):
    """Random requests, refresh-due, bus activity and idle status."""
    await start(dut)
    stats, v, p = await run(dut, 60000, seed=1)
    dut._log.info("visits: %s", v)
    need(v, ("ACT", "DRAIN"), ("DRAIN", "ENTRY"), ("ENTRY", "PD"), ("ENTRY", "SR"),
         ("PD", "XPD"), ("SR", "XSR"), ("XSR", "REF"), ("REF", "RFC"), ("DRAIN", "ACT"))
    sr_end = "TRAIN" if p["TRAIN_EN"] else "ACT"
    pd_end = "TRAIN" if p["TRAIN_EN"] and p["TRAIN_PD"] else "ACT"
    need(v, ("RFC", sr_end), ("XPD", pd_end))
    if p["TRAIN_EN"]:
        need(v, ("TRAIN", "ACT"))


@cocotb.test(timeout_time=4_100_000, timeout_unit="ns")
async def mostly_sr(dut):
    """Mostly self-refresh requests, quiet bus (long dwell and exit paths)."""
    await start(dut)
    await run(dut, 40000, seed=2, p_req=0.005, p_bus=0.02, p_idle=0.3, bias_sr=0.8)


@cocotb.test(timeout_time=4_100_000, timeout_unit="ns")
async def busy_bus(dut):
    """Bus traffic keeps the read/write timers running; entry must wait for them."""
    await start(dut)
    stats, v, p = await run(dut, 40000, seed=3, p_req=0.03, p_bus=0.12, p_idle=0.2, p_due=0.003)
    need(v, ("DRAIN", "ENTRY"))
