"""pyuvm tests for gddr5_ctrl_top, run under cocotb (`make TEST=<name>`).

Tests: smoke, random, linear, bank_sweep, conflict, burst, sparse, mask, closure. `closure` runs every
sequence once and requires the functional coverage in uvm_coverage.py to reach 100 %.
"""

import os

import cocotb
from cocotb.triggers import RisingEdge
from pyuvm import ConfigDB, uvm_root, uvm_test

from uvm_bfm import TopBfm
from cocotb_coverage.coverage import coverage_db
from uvm_coverage import percent, report
from uvm_env import TopEnv
from uvm_data import (BankDataSeq, DbiSeq, MixDataSeq, PatternSeq, RawSeq, RunDataSeq, UnwrittenSeq,
                      WawSeq)
from uvm_life import InitSeq, PowerSeq, TrainSeq, TrainThenPowerSeq
from uvm_seqs import (BankSweepSeq, BurstSeq, ConflictSeq, LinearSeq, MaskClosedSeq, MaskMixSeq, MaskSeq, RandomSeq,
                      SparseSeq)

DRAIN_CYCLES = 200000

# Errors injected by the device model when write and read CRC are both on (the scoreboard expects
# exactly the resulting CRC error pulses and read words). Numbers count bursts from 0: a bit
# flipped in a read word, in a write EDC and in a read EDC. Corrupted write words are not
# injected here (the cocotb test crc_faults does that); the end-of-test memory check needs the
# host's last word to be what the device stores.
FAULTS = {"rdata": {5: 77, 21: 0}, "wedc": {3: 9, 30: 31}, "redc": {8: 20, 40: 0}}


class BaseTest(uvm_test):
    HOLD = (0.0, 8)         # probability that a hold burst starts, longest burst

    def build_phase(self):
        self.bfm = ConfigDB().get(self, "", "bfm")
        self.bfm.configure(seed=11, p_hold_start=self.HOLD[0], hold_len=self.HOLD[1])
        self.env = TopEnv("env", self)

    def sequences(self):
        raise NotImplementedError

    async def run_phase(self):
        self.raise_objection()
        for seq in self.sequences():
            await seq.start(self.env.agent.seqr)
        for _ in range(DRAIN_CYCLES):
            if self.env.idle() and not self.bfm.dut.busy.value:
                break
            await RisingEdge(self.bfm.dut.clk)
        else:
            raise AssertionError("controller did not drain")
        self.drop_objection()

    def report_phase(self):
        pct = report(self.logger.info)
        self.logger.info("functional coverage: %.1f %%", pct)
        coverage_db.export_to_xml(os.environ.get("COV_XML", "coverage.xml"))


class SmokeTest(BaseTest):
    def sequences(self):
        return [RandomSeq("smoke", seed=1, n=20)]


class RandomTest(BaseTest):
    HOLD = (0.02, 8)

    def sequences(self):
        return [RandomSeq("random", seed=2, n=1500, p_gap=0.2)]


class LinearTest(BaseTest):
    def sequences(self):
        return [LinearSeq("linear", n=300)]


class BankSweepTest(BaseTest):
    def sequences(self):
        return [BankSweepSeq("sweep")]


class ConflictTest(BaseTest):
    def sequences(self):
        return [ConflictSeq("conflict")]


class BurstTest(BaseTest):
    def sequences(self):
        return [BurstSeq("burst")]


class MaskTest(BaseTest):
    """Write masks (needs WMASK_EN 1): directed masks, then random reads and writes with random
    masks and random hold. Runs on gddr5_ctrl_top and on gddr5_ctrl_data."""
    HOLD = (0.02, 8)

    def sequences(self):
        assert self.bfm.wmask_en, "the mask test needs WMASK_EN 1"
        return [MaskClosedSeq("mask_closed"), MaskSeq("mask"), MaskMixSeq("mask_mix", seed=7, n=800)]


class SparseTest(BaseTest):
    def sequences(self):
        return [SparseSeq("sparse")]


class ClosureTest(BaseTest):
    HOLD = (0.02, 8)

    def sequences(self):
        # masked writes to closed banks come first: they need banks that nothing has touched yet
        seqs = [MaskClosedSeq("mask_closed")] if self.bfm.wmask_en else []
        seqs += [BankSweepSeq("sweep"), ConflictSeq("conflict"), BurstSeq("burst"),
                 RandomSeq("random", seed=6, n=800), LinearSeq("linear", n=150),
                 SparseSeq("sparse", n=6)]
        if self.bfm.wmask_en:
            seqs += [MaskSeq("mask"), MaskMixSeq("mask_mix", seed=8, n=500)]
        if self.bfm.has_data:           # gddr5_ctrl_data: the data bins need their own sequences
            seqs += DataBase.all_data()
        return seqs

    def check_phase(self):
        pct = percent()
        if pct != 100.0:
            report(self.logger.info)
        assert pct == 100.0, f"functional coverage {pct:.1f} % (closure needs 100 %)"


class DataBase(BaseTest):
    """Tests for gddr5_ctrl_data (`make DUT=data`). The scoreboard, request coverage and data
    checks run together; every other test of this file also runs on gddr5_ctrl_data."""

    @staticmethod
    def all_data():
        return [RawSeq("raw"), WawSeq("waw"), UnwrittenSeq("unwritten"), PatternSeq("pattern"), DbiSeq("dbi"),
                BankDataSeq("bank_data"), RunDataSeq("run_data"), MixDataSeq("mix_data", seed=3)]


class DataRawTest(DataBase):
    def sequences(self):
        return [RawSeq("raw"), WawSeq("waw"), UnwrittenSeq("unwritten")]


class DataPatternTest(DataBase):
    def sequences(self):
        return [PatternSeq("pattern"), DbiSeq("dbi"), BankDataSeq("bank_data")]


class DataRunTest(DataBase):
    def sequences(self):
        return [RunDataSeq("run_data")]


class DataMixTest(DataBase):
    HOLD = (0.02, 8)

    def sequences(self):
        return [MixDataSeq("mix_data", seed=3, n=1500, p_gap=0.3)]


class DataClosureTest(ClosureTest):
    """Every sequence of the file; requires 100 % of the request, cycle and data bins."""


class LifeBase(BaseTest):
    """Scenarios for configurations with power-up, low power or training enabled.

    Each scenario runs a host sequence and a lifecycle sequence together, then waits until the
    controller is quiet. The scenarios follow tests_cocotb/test_top_{init,power,train}.py."""

    def par(self, name):
        return self.bfm.param(name)

    def scenarios(self):
        raise NotImplementedError

    async def cycles(self, n):
        for _ in range(n):
            await RisingEdge(self.bfm.dut.clk)

    async def together(self, host, life):
        tasks = [cocotb.start_soon(life.start(self.env.life.seqr))]
        if host is not None:
            tasks.append(cocotb.start_soon(host.start(self.env.agent.seqr)))
        for t in tasks:
            await t

    def hostseq(self, name, n, seed, p_gap=0.5, max_gap=2):
        return RandomSeq(name, seed=seed, n=n, rows=8, p_gap=p_gap, max_gap=max_gap) if n else None

    async def drain(self):
        d = self.bfm.dut
        for _ in range(DRAIN_CYCLES):
            if self.env.idle() and not int(d.busy.value) and not int(d.in_pd.value) \
                    and not int(d.in_sr.value) and not int(d.cke_n.value):
                return
            await RisingEdge(d.clk)
        raise AssertionError("controller did not drain")

    async def run_phase(self):
        self.raise_objection()
        for scenario in self.scenarios():
            await scenario()
            await self.drain()
        self.drop_objection()

    # ---- power-up
    async def init(self, hold=None):
        if hold:
            self.bfm.p_hold_start, self.bfm.hold_len = hold
        await self.together(self.hostseq("init_req", 6, 21), InitSeq("init", start=4))
        await self.cycles(450)          # refresh runs after the sequence
        self.bfm.p_hold_start = 0.0

    async def init_quiet(self):
        """Power-up with no host request, so only the sequencer keeps busy high."""
        await self.together(None, InitSeq("init_quiet", start=4))
        await self.cycles(450)

    # ---- low power
    async def power(self, cycles=12000, mean=50, bias_sr=0.4, n=2500, seed=1, max_gap=2):
        await self.together(self.hostseq("power_req", n, seed, 0.5 if max_gap == 2 else 1.0, max_gap),
                            PowerSeq("power", seed=seed, cycles=cycles, mean=mean, bias_sr=bias_sr))

    async def power_pd(self):
        await self.power(cycles=8000, mean=200, bias_sr=0.05, n=1500, seed=2)

    async def power_sr(self):
        trefi = self.par("TREFI")
        await self.power(cycles=int(24 * 12 * trefi), mean=12 * trefi, bias_sr=0.9, n=300,
                         seed=4, max_gap=int(2 * 24 * 12 * trefi / 300))

    async def power_idle(self):
        await self.power(cycles=8000, mean=50, bias_sr=0.4, n=0, seed=5)

    # ---- training
    def runs(self):
        return self.env.checker.runs

    async def train(self):
        self.bfm.set_phy([5, 8], [1, 0], seed=1)
        gap = max(900, 6 * self.par("TREFI"))
        at = [gap * k + 100 + 37 * k for k in range(1, 6)]
        before = len(self.runs())
        await self.together(self.hostseq("train_req", 150, 3, 1.0, 60), TrainSeq("train", at=at))
        await self.drain()
        assert len(self.runs()) - before == 5, f"{len(self.runs()) - before} runs for 5 requests"

    async def train_busy(self):
        """Training requests against back-to-back host traffic: the run must still start."""
        self.bfm.set_phy([5, 3], [0, 1], seed=7)
        before = len(self.runs())
        await self.together(self.hostseq("tb_req", 1500, 8, 0.1, 1),
                            TrainSeq("tb", at=[400, 1400, 2400]))
        await self.drain()
        n = len(self.runs()) - before
        assert n == 3, f"{n} runs for 3 requests"

    async def train_fail(self):
        self.bfm.set_phy([self.par("WT_MAX_STEPS") + 4, 3], [0, 0], seed=2)
        before = len(self.runs())
        await self.together(self.hostseq("fail_req", 400, 4), TrainSeq("train_fail", at=[300]))
        await self.drain()
        new = self.runs()[before:]
        assert len(new) == 1 and new[0]["fail"] and not new[0]["ok"], new

    async def train_power(self):
        self.bfm.set_phy([4, 6], [0, 1], seed=3)
        gap = 1500
        before = len(self.runs())
        life = TrainSeq("train_power", at=[gap * k + 450 for k in range(1, 5)],
                        lowpower=[(gap + 300, "sr"), (gap * 3 + 200, "sr"),
                                  (gap * 2 + 300, "pd"), (gap * 4 + 250, "pd")])
        await self.together(self.hostseq("tp_req", 400, 5, 1.0, 12), life)
        await self.drain()
        assert len(self.runs()) - before >= 4, f"{len(self.runs()) - before} runs"

    async def train_power_req(self):
        """pd and sr requests that arrive just after a training request, so they meet a run that is
        waiting for the scheduler or already active."""
        self.bfm.set_phy([4, 6], [1, 0], seed=6)
        before = len(self.runs())
        await self.together(self.hostseq("tpr_req", 300, 7, 1.0, 40), TrainThenPowerSeq("tpr"))
        await self.drain()
        n = len(self.runs()) - before
        assert n >= 8, f"{n} runs for 8 training requests"

    async def train_retrain(self):
        """Every self-refresh exit is followed by a run, and no READ or WRITE comes before it ends."""
        self.bfm.set_phy([3, 7], [1, 1], seed=4)
        gap = 1800
        ck = self.env.checker
        before, n_exit = len(self.runs()), len(ck.sr_exits)
        life = TrainSeq("retrain", lowpower=[(gap * k + 200, "sr") for k in range(1, 4)])
        await self.together(self.hostseq("rt_req", 1000, 6), life)
        await self.drain()
        runs, exits = self.runs()[before:], ck.sr_exits[n_exit:]
        assert len(runs) == 3 and len(exits) == 3, f"{len(runs)} runs for {len(exits)} exits"
        for e in exits:
            r = [r for r in runs if r["enter"] > e][0]
            bad = [t for t in ck.data_times if e <= t <= r["done_at"]]
            assert not bad, f"data command at {bad[0]} before training after the exit at {e} ended"

    async def train_idle(self):
        self.bfm.set_phy([4, 5], [0, 0], seed=5)
        ck = self.env.checker
        start = self.bfm.cycle
        before = len(self.runs())
        ta = [200, 700]
        await self.together(None, TrainSeq("idle_train", at=ta))
        await self.cycles(300)
        runs = self.runs()[before:]
        assert len(runs) == 2, f"{len(runs)} runs"
        for r, t0 in zip(runs, ta):
            b = ck.busy_hist
            assert all(b[r["enter"]:r["done_at"] + 1]), "busy dropped inside a run"
            w = [i for i in range(start + t0 + 1, r["enter"]) if not b[i]]
            assert not w, f"busy low at {w[:5]} waiting to start (enter {r['enter']})"


class InitTest(LifeBase):
    HOLD = (0.15, 2)

    def scenarios(self):
        return [self.init]


class InitQuietTest(LifeBase):
    """Separate test: the controller starts power-up once, so this cannot follow another scenario."""

    def scenarios(self):
        return [self.init_quiet]


class PowerTest(LifeBase):
    def scenarios(self):
        return [self.power]


class PowerPdTest(LifeBase):
    def scenarios(self):
        return [self.power_pd]


class PowerSrTest(LifeBase):
    def scenarios(self):
        return [self.power_sr]


class PowerIdleTest(LifeBase):
    def scenarios(self):
        return [self.power_idle]


class TrainTest(LifeBase):
    def scenarios(self):
        return [self.train]


class TrainBusyTest(LifeBase):
    def scenarios(self):
        return [self.train_busy]


class TrainFailTest(LifeBase):
    def scenarios(self):
        return [self.train_fail]


class TrainPowerTest(LifeBase):
    def scenarios(self):
        return [self.train_power]


class TrainPowerReqTest(LifeBase):
    def scenarios(self):
        return [self.train_power_req]


class TrainRetrainTest(LifeBase):
    def scenarios(self):
        return [self.train_retrain]


class TrainIdleTest(LifeBase):
    def scenarios(self):
        return [self.train_idle]


class LifeClosureTest(LifeBase):
    """Every scenario that applies to the configuration; needs 100 % of the lifecycle bins."""
    HOLD = (0.0, 2)

    def scenarios(self):
        s = []
        if self.par("INIT_EN"):
            s.append(lambda: self.init(hold=(0.15, 2)))
        if self.par("POWER_EN"):
            s += [self.power, self.power_pd, self.power_sr, self.power_idle]
        if self.par("WCK_TRAIN_EN"):
            s += [self.train, self.train_busy, self.train_fail, self.train_idle]
            if self.par("POWER_EN"):
                s += [self.train_power, self.train_power_req]
                if self.par("PM_TRAIN_EN"):
                    s.append(self.train_retrain)
        return s

    def check_phase(self):
        pct = percent()
        if pct != 100.0:
            report(self.logger.info)
        assert pct == 100.0, f"functional coverage {pct:.1f} % (closure needs 100 %)"


TESTS = {"smoke": "SmokeTest", "random": "RandomTest", "linear": "LinearTest",
         "bank_sweep": "BankSweepTest", "conflict": "ConflictTest", "burst": "BurstTest",
         "sparse": "SparseTest", "closure": "ClosureTest", "mask": "MaskTest",
         "data_raw": "DataRawTest", "data_pattern": "DataPatternTest", "data_run": "DataRunTest",
         "data_mix": "DataMixTest", "data_closure": "DataClosureTest",
         "init": "InitTest", "init_quiet": "InitQuietTest", "power": "PowerTest", "power_pd": "PowerPdTest", "power_sr": "PowerSrTest",
         "power_idle": "PowerIdleTest", "train": "TrainTest", "train_fail": "TrainFailTest", "train_busy": "TrainBusyTest",
         "train_power": "TrainPowerTest", "train_power_req": "TrainPowerReqTest", "train_retrain": "TrainRetrainTest",
         "train_idle": "TrainIdleTest", "life_closure": "LifeClosureTest"}


# The simulation-time timeout is far above the longest run and stops a run that waits for
# something that never happens.
@cocotb.test(timeout_time=60_000_000, timeout_unit="ns")
async def run_uvm_test(dut):
    name = os.environ.get("UVM_TESTNAME", TESTS[os.environ.get("TEST", "smoke")])
    bfm = TopBfm(dut)
    if bfm.has_data:
        from dram_model import DramCore
        opt = {k: int(getattr(dut, "DATA_" + k.upper()).value)
               for k in ("wdbi", "rdbi", "crc_w", "crc_r", "crcwl", "crcrl")}
        bfm.device = DramCore(int(dut.DATA_WL.value), int(dut.DATA_CL.value), **opt)
        if opt["crc_w"] and opt["crc_r"] and not os.environ.get("NO_FAULTS"):
            bfm.device.faults = FAULTS
    await bfm.reset()
    ConfigDB().set(None, "uvm_test_top", "bfm", bfm)
    ConfigDB().set(None, "uvm_test_top.*", "bfm", bfm)
    cocotb.start_soon(bfm.run())
    await uvm_root().run_test(name, keep_set={ConfigDB})
