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
             "err_rmissing", "err_runexpected", "err_edc_clash")
CRC_FLAGS = ("crc_werr", "crc_rerr")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in ("h_valid", "h_write", "h_addr", "h_wdata", "h_wmask", "hold", "abi_enable", "cke_n_in",
              "init_start", "pd_req", "sr_req", "train_done", "train_req", "dq_rvalid", "dq_rdata"):
        getattr(dut, n).value = 0
    dut.dq_rdbi.value = 0xFFFF
    dut.edc.value = 0xFFFF
    dut.edc01_early.value = 1
    dut.edc23_early.value = 1
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


def merge(old, new, wmask):
    """The word after a write with `wmask` (bit i = byte i of the word, 1 = keep the old byte)."""
    keep = sum(0xFF << (8 * i) for i in range(32) if (wmask >> i) & 1)
    return (new & ~keep) | (old & keep)


def pair_mask(rng):
    """A random mask a WDM can carry: in every beat byte 0 = byte 1 and byte 2 = byte 3."""
    m = 0
    for beat in range(8):
        lo, hi = rng.getrandbits(1), rng.getrandbits(1)
        m |= (lo * 3 | hi * 12) << (beat * 4)
    return m


def is_pairs(m):
    """True when in every beat byte 0 = byte 1 and byte 2 = byte 3 (a WDM can carry the mask)."""
    for beat in range(8):
        n = (m >> (beat * 4)) & 0xF
        if (n & 1) != ((n >> 1) & 1) or ((n >> 2) & 1) != ((n >> 3) & 1):
            return False
    return True


def odd_mask(rng):
    """A random mask that needs a WSM."""
    while True:
        m = rng.getrandbits(32)
        if not is_pairs(m):
            return m


def any_mask(rng):
    """A mask of any class, with the edges (none, all, one byte, sparse, dense) well represented."""
    k = rng.randrange(8)
    if k == 0:
        return 0
    if k == 1:
        return 0xFFFFFFFF
    if k == 2:
        return 1 << rng.randrange(32)
    if k == 3:
        return pair_mask(rng)
    if k == 4:
        return odd_mask(rng)
    if k == 5:
        return rng.getrandbits(32) & rng.getrandbits(32) & rng.getrandbits(32)
    if k == 6:
        return rng.getrandbits(32) | rng.getrandbits(32) | rng.getrandbits(32)
    return rng.getrandbits(32)


class Env:
    def __init__(self, dut):
        p = core_params(dut)
        self.dut = dut
        self.wl, self.cl = int(dut.DATA_WL.value), int(dut.DATA_CL.value)
        opt = {k: int(getattr(dut, "DATA_" + k.upper()).value)
               for k in ("wdbi", "rdbi", "crc_w", "crc_r", "crcwl", "crcrl")}
        self.opt = opt
        self.dram = DramModel(dut, self.wl, self.cl, **opt)
        self.crc_pulses = {f: 0 for f in CRC_FLAGS}
        self.expect_crc = False        # a test that injects faults sets this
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
            for f in CRC_FLAGS:
                if int(getattr(d, f).value):
                    self.crc_pulses[f] += 1
                    if not self.expect_crc:
                        self.errors.append(f"cycle {self.cycle}: {f}")
            if int(d.r_valid.value):
                self.got.append(int(d.r_data.value))

    async def send(self, write, addr, data=0, wmask=0):
        d = self.dut
        await FallingEdge(d.clk)
        d.h_valid.value = 1
        d.h_write.value = write
        d.h_addr.value = addr
        d.h_wdata.value = data
        d.h_wmask.value = wmask
        while True:
            await RisingEdge(d.clk)
            if int(d.h_ready.value):
                break
        await FallingEdge(d.clk)
        d.h_valid.value = 0
        self.sent += 1
        if write:
            self.host[addr] = merge(self.host.get(addr, UNWRITTEN), data, wmask)
        else:
            self.expect.append((addr, self.host.get(addr, UNWRITTEN)))

    async def traffic(self, reqs, rng, p_gap=0.0, max_gap=3, masks=False):
        """reqs: (write, addr). Write data is random; reads of unwritten addresses expect the
        device's unwritten pattern."""
        for write, addr in reqs:
            if rng.random() < p_gap:
                for _ in range(rng.randint(1, max_gap)):
                    await RisingEdge(self.dut.clk)
            await self.send(write, addr, rng.getrandbits(256),
                            any_mask(rng) if (masks and write) else 0)

    async def finish(self, check_data=True):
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
        if check_data:
            for i, ((addr, want), got) in enumerate(zip(self.expect, self.got)):
                assert got == want, f"read {i} of address {addr:#x}: got {got:#x}, expected {want:#x}"
        assert not self.dram.mask_due and not any(self.dram.wr_hold.values()), "mask cycles left over"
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


# Words that exercise the DBI decision: bytes with 3, 4, 5 and 8 zeros, all zeros, all ones, and
# a word that mixes them so that some bytes are inverted and some are not.
def dbi_words(rng):
    def rep(b):
        return int.from_bytes(bytes([b] * 32), "little")
    words = [0, (1 << 256) - 1, rep(0x0F), rep(0xF0), rep(0x1F), rep(0xE0), rep(0x07), rep(0xF8),
             rep(0x7F), rep(0x01), rep(0x80), rep(0xAA), rep(0x55), rep(0xFE)]
    for _ in range(40):
        # each byte has a random number of zeros between 0 and 8
        w = 0
        for i in range(32):
            zeros = rng.randint(0, 8)
            bits = rng.sample(range(8), zeros)
            w |= (0xFF & ~sum(1 << b for b in bits)) << (8 * i)
        words.append(w)
    return words


@cocotb.test(timeout_time=1_000_000, timeout_unit="ns")
async def dbi_patterns(dut):
    """Write words that sit on both sides of the DBI threshold and read them back in reverse."""
    env = await setup(dut)
    rng = random.Random(54)
    words = dbi_words(rng)
    base = 0x1000
    for i, w in enumerate(words):
        await env.send(1, base + i, w)
    for i in reversed(range(len(words))):
        await env.send(0, base + i)
    await env.finish()
    for i, w in enumerate(reversed(words)):
        assert env.got[i] == w


@cocotb.test(timeout_time=1_000_000, timeout_unit="ns")
async def crc_faults(dut):
    """Errors on the way: a flipped bit in a write word, in a read word, in a write EDC and in a
    read EDC each give exactly one CRC error pulse of the right kind. Skipped when CRC is off."""
    env = await setup(dut)
    if not (env.opt["crc_w"] and env.opt["crc_r"]):
        dut._log.info("CRC off in this configuration: nothing to check")
        return
    env.expect_crc = True
    rng = random.Random(55)
    words = dbi_words(rng)[:24]
    env.dram.faults = {"wdata": {3: 77, 10: 255}, "wedc": {5: 12}, "rdata": {4: 130}, "redc": {7: 3, 8: 31}}
    base = 0x2000
    for i, w in enumerate(words):
        await env.send(1, base + i, w)
    for i in range(len(words)):
        await env.send(0, base + i)
    await env.finish(check_data=False)
    assert env.crc_pulses["crc_werr"] == 3, env.crc_pulses     # two corrupted words, one corrupted EDC
    assert env.crc_pulses["crc_rerr"] == 3 + 0, env.crc_pulses  # one corrupted word, two corrupted EDCs


# Write masks. Run when WMASK_EN is 1; the device model (dram_model.py) decodes the mask cycles from
# the pin tables and keeps the old bytes where the mask is 1; the host side merges the same way.
def masks_on(dut):
    return int(dut.WMASK_EN.value)


@cocotb.test(timeout_time=300_000, timeout_unit="ns")
async def masked_patterns(dut):
    """Fixed masks on a fully written word: none, all, one byte, each lane, a pair mask, an odd
    mask; each is read back after the write and the stored word equals the host's merge."""
    env = await setup(dut)
    if not masks_on(dut):
        dut._log.info("WMASK_EN is 0: nothing to check")
        return
    rng = random.Random(61)
    masks = [0, 0xFFFFFFFF, 1, 0x80000000, 0x0000000F, 0x33333333, 0x55555555, 0xAAAAAAAA,
             0x11111111, 0x22222222, 0x44444444, 0x88888888, 0x0000FFFF, 0xFFFF0000,
             0x03030303, 0x0C0C0C0C, 0x0F0F0F0F, 0xF0F0F0F0, 0x12345678]
    base = 0x300
    for i, m in enumerate(masks):
        await env.send(1, base + i, rng.getrandbits(256))        # old contents
        await env.send(1, base + i, rng.getrandbits(256), m)     # the masked write
        await env.send(0, base + i)
    await env.finish()
    assert env.dram.masked_writes == sum(1 for m in masks if m)
    names = env.dram.write_names
    assert any(k.startswith("WSM") for k in names)
    if not int(dut.MASK_FORCE_WSM.value):
        assert any(k.startswith("WDM") for k in names) and any(k.startswith("WOM") for k in names)
    else:
        assert not any(k.startswith("WDM") for k in names)
    for key, bits in env.dram.mask_log:
        assert bits in masks, hex(bits)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def masked_unwritten(dut):
    """A masked write to a word never written: inhibited bytes read back as the unwritten pattern."""
    env = await setup(dut)
    if not masks_on(dut):
        return
    rng = random.Random(62)
    base = 0x500
    for i in range(12):
        await env.send(1, base + i, rng.getrandbits(256), any_mask(rng) or 0xF0F0F0F0)
    for i in range(12):
        await env.send(0, base + i)
    await env.finish()


@cocotb.test(timeout_time=2_000_000, timeout_unit="ns")
async def masked_mix(dut):
    """Random reads and writes on a few rows; every write has a random mask (all classes), with and
    without gaps. Reads are compared with the host's merged words."""
    env = await setup(dut)
    if not masks_on(dut):
        return
    rng = random.Random(63)
    rw, cw = geometry(dut)
    pool = [a for _, a in addrs(rng, 48, rw, cw)]
    for p_gap in (0.0, 0.5):
        reqs = [(rng.getrandbits(1), rng.choice(pool)) for _ in range(500)]
        await env.traffic(reqs, rng, p_gap=p_gap, max_gap=4, masks=True)
    await env.finish()
    assert env.dram.masked_writes > 100
    assert len(env.expect) > 100 and len(env.host) > 10


@cocotb.test(timeout_time=1_000_000, timeout_unit="ns")
async def masked_burst(dut):
    """Back-to-back masked writes to one row (the mask cycles push the next column command), then
    back-to-back reads."""
    env = await setup(dut)
    if not masks_on(dut):
        return
    rng = random.Random(64)
    base = 0x900
    for _ in range(3):
        await env.traffic([(1, base + i) for i in range(24)], rng)
        await env.traffic([(1, base + i) for i in range(24)], rng, masks=True)
        await env.traffic([(0, base + i) for i in range(24)], rng)
    await env.finish()
    assert env.dram.masked_writes > 30
