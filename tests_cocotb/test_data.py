"""cocotb tests for the phase 1 data path (rtl/gddr5_ctrl_data.v).

The host writes and reads 256-bit words by flat address. A behavioural device (dram_model.py)
decodes the command pins, stores the written data and returns it. The host side keeps its own
dictionary of what it wrote, in request order, and every returned read word is compared with it.
So a word that is lost, misplaced, reordered or sent at the wrong cycle shows up here without any
reference to the controller's internals. Also checked: no error flag at any cycle and no error in
the device model (rows, data windows, shared DQ bus).
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from dram_model import DramModel, UNWRITTEN
from test_ctrl_top import addrs, core_params, geometry

ERR_FLAGS = ("err_bank", "err_timing", "err_enc", "err_wunderflow", "err_woverflow",
             "err_rmissing", "err_runexpected")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in ("h_valid", "h_write", "h_addr", "h_wdata", "hold", "abi_enable", "cke_n_in",
              "init_start", "pd_req", "sr_req", "train_done", "train_req", "dq_rvalid", "dq_rdata"):
        getattr(dut, n).value = 0
    dut.edc01_early.value = 1
    dut.edc23_early.value = 1
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


class Env:
    def __init__(self, dut):
        p = core_params(dut)
        self.dut = dut
        self.wl, self.cl = int(dut.DATA_WL.value), int(dut.DATA_CL.value)
        self.dram = DramModel(dut, self.wl, self.cl)
        self.host = {}                 # flat address -> last word written, in request order
        self.expect = []               # (address, word) per read, in request order
        self.got = []
        self.errors = []
        self.sent = 0
        self.cycle = 0

    async def monitor(self):
        d = self.dut
        while True:
            await RisingEdge(d.clk)
            self.cycle += 1
            for f in ERR_FLAGS:
                if int(getattr(d, f).value):
                    self.errors.append(f"cycle {self.cycle}: {f}")
            if int(d.r_valid.value):
                self.got.append(int(d.r_data.value))

    async def send(self, write, addr, data=0):
        d = self.dut
        await FallingEdge(d.clk)
        d.h_valid.value = 1
        d.h_write.value = write
        d.h_addr.value = addr
        d.h_wdata.value = data
        while True:
            await RisingEdge(d.clk)
            if int(d.h_ready.value):
                break
        await FallingEdge(d.clk)
        d.h_valid.value = 0
        self.sent += 1
        if write:
            self.host[addr] = data
        else:
            self.expect.append((addr, self.host.get(addr, UNWRITTEN)))

    async def traffic(self, reqs, rng, p_gap=0.0, max_gap=3):
        """reqs: (write, addr). Write data is random; reads of unwritten addresses expect the
        device's unwritten pattern."""
        for write, addr in reqs:
            if rng.random() < p_gap:
                for _ in range(rng.randint(1, max_gap)):
                    await RisingEdge(self.dut.clk)
            await self.send(write, addr, rng.getrandbits(256))

    async def finish(self):
        d = self.dut
        for _ in range(4000):
            if len(self.got) >= len(self.expect) and not int(d.busy.value):
                break
            await RisingEdge(d.clk)
        for _ in range(self.cl + 10):
            await RisingEdge(d.clk)
        assert not self.errors, "\n".join(self.errors[:10])
        assert not self.dram.errors, "\n".join(self.dram.errors[:10])
        assert len(self.got) == len(self.expect), \
            f"{len(self.got)} words returned for {len(self.expect)} reads"
        for i, ((addr, want), got) in enumerate(zip(self.expect, self.got)):
            assert got == want, f"read {i} of address {addr:#x}: got {got:#x}, expected {want:#x}"
        assert self.dram.reads == len(self.expect), \
            f"device saw {self.dram.reads} reads, host sent {len(self.expect)}"


async def setup(dut):
    await start(dut)
    env = Env(dut)
    cocotb.start_soon(env.monitor())
    cocotb.start_soon(env.dram.run())
    return env


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us.
@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def write_then_read(dut):
    """One write, then a read of the same address."""
    env = await setup(dut)
    await env.send(1, 0x123, 0x0123456789ABCDEF_FEDCBA9876543210_0F1E2D3C4B5A6978_8796A5B4C3D2E1F0)
    await env.send(0, 0x123)
    await env.finish()
    assert env.got[0] == 0x0123456789ABCDEF_FEDCBA9876543210_0F1E2D3C4B5A6978_8796A5B4C3D2E1F0


@cocotb.test(timeout_time=200_000, timeout_unit="ns")
async def fill_then_read(dut):
    """Write 64 consecutive addresses, read them back in the same and in reverse order."""
    env = await setup(dut)
    rng = random.Random(51)
    base = 0x4000
    await env.traffic([(1, base + i) for i in range(64)], rng)
    await env.traffic([(0, base + i) for i in range(64)], rng)
    await env.traffic([(0, base + 63 - i) for i in range(64)], rng)
    await env.finish()


@cocotb.test(timeout_time=2_000_000, timeout_unit="ns")
async def random_mix(dut):
    """Random reads and writes on a few rows (hits, misses, bank conflicts), with and without
    gaps; the address set is small so that reads often return recently written data."""
    env = await setup(dut)
    rng = random.Random(52)
    rw, cw = geometry(dut)
    pool = [a for _, a in addrs(rng, 48, rw, cw)]
    for p_gap in (0.0, 0.5):
        reqs = [(rng.getrandbits(1), rng.choice(pool)) for _ in range(500)]
        await env.traffic(reqs, rng, p_gap=p_gap, max_gap=4)
    await env.finish()
    assert len(env.expect) > 100 and len(env.host) > 10


@cocotb.test(timeout_time=1_000_000, timeout_unit="ns")
async def write_burst_then_read_burst(dut):
    """Back-to-back writes to one row followed by back-to-back reads: the write queue fills and
    the data windows are as close as the column-to-column spacing allows."""
    env = await setup(dut)
    rng = random.Random(53)
    base = 0x800
    for _ in range(3):
        await env.traffic([(1, base + i) for i in range(24)], rng)
        await env.traffic([(0, base + i) for i in range(24)], rng)
    await env.finish()
