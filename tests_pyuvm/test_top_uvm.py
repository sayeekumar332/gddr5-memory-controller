"""pyuvm tests for gddr5_ctrl_top, run under cocotb (`make TEST=<name>`).

Tests: smoke, random, linear, bank_sweep, conflict, burst, sparse, closure. `closure` runs every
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
from uvm_seqs import (BankSweepSeq, BurstSeq, ConflictSeq, LinearSeq, RandomSeq, SparseSeq)

DRAIN_CYCLES = 200000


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
            if self.env.sb.idle() and not self.bfm.dut.busy.value:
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


class SparseTest(BaseTest):
    def sequences(self):
        return [SparseSeq("sparse")]


class ClosureTest(BaseTest):
    HOLD = (0.02, 8)

    def sequences(self):
        return [BankSweepSeq("sweep"), ConflictSeq("conflict"), BurstSeq("burst"),
                RandomSeq("random", seed=6, n=800), LinearSeq("linear", n=150),
                SparseSeq("sparse", n=6)]

    def check_phase(self):
        pct = percent()
        if pct != 100.0:
            report(self.logger.info)
        assert pct == 100.0, f"functional coverage {pct:.1f} % (closure needs 100 %)"


TESTS = {"smoke": "SmokeTest", "random": "RandomTest", "linear": "LinearTest",
         "bank_sweep": "BankSweepTest", "conflict": "ConflictTest", "burst": "BurstTest",
         "sparse": "SparseTest", "closure": "ClosureTest"}


# The simulation-time timeout is far above the longest run and stops a run that waits for
# something that never happens.
@cocotb.test(timeout_time=60_000_000, timeout_unit="ns")
async def run_uvm_test(dut):
    name = os.environ.get("UVM_TESTNAME", TESTS[os.environ.get("TEST", "smoke")])
    bfm = TopBfm(dut)
    await bfm.reset()
    ConfigDB().set(None, "uvm_test_top", "bfm", bfm)
    ConfigDB().set(None, "uvm_test_top.*", "bfm", bfm)
    cocotb.start_soon(bfm.run())
    await uvm_root().run_test(name, keep_set={ConfigDB})
