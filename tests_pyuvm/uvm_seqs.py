"""Sequences. Each one builds HostItems; the address comes from `encode` so a sequence can aim at
a bank, row and column. Randomness comes from the sequence's own seeded generator."""

import random

from pyuvm import ConfigDB, uvm_sequence

from uvm_items import HostItem, encode


class HostSeq(uvm_sequence):
    def __init__(self, name, seed=0):
        super().__init__(name)
        self.rng = random.Random(seed)

    def geometry(self):
        bfm = ConfigDB().get(self.sequencer, "", "bfm")
        self.mode, self.xor = bfm.param("MAP_MODE"), bfm.param("MAP_XOR")
        self.row_w, self.col_w = bfm.param("DEV_ROW_W"), bfm.param("DEV_COL_W")
        self.depth = bfm.param("FIFO_DEPTH")

    def addr(self, bank, row, col):
        return encode(self.mode, self.xor, bank, row, col, self.col_w)

    async def put(self, write, addr, gap=0, data=None, wmask=0):
        item = HostItem("req", write, addr, gap, data, wmask)
        await self.start_item(item)
        await self.finish_item(item)


class RandomSeq(HostSeq):
    """Random reads and writes over a few rows, so that row hits and misses both occur."""

    def __init__(self, name="random_seq", seed=1, n=500, rows=4, p_gap=0.2, max_gap=3):
        super().__init__(name, seed)
        self.n, self.rows, self.p_gap, self.max_gap = n, rows, p_gap, max_gap

    async def body(self):
        self.geometry()
        base = [self.rng.randrange(1 << self.row_w) for _ in range(self.rows)]
        for _ in range(self.n):
            a = self.addr(self.rng.randrange(16), self.rng.choice(base),
                          self.rng.randrange(1 << self.col_w))
            gap = self.rng.randint(1, self.max_gap) if self.rng.random() < self.p_gap else 0
            await self.put(self.rng.getrandbits(1), a, gap)


class LinearSeq(HostSeq):
    """Sequential flat addresses, reads then writes, back to back."""

    def __init__(self, name="linear_seq", n=200):
        super().__init__(name)
        self.n = n

    async def body(self):
        self.geometry()
        for a in range(self.n):
            await self.put(0, a)
        for a in range(self.n):
            await self.put(1, 5000 + a)


class BankSweepSeq(HostSeq):
    """Every bank, read and write (the first kind alternates with the bank), on a fresh row (closed), then the same row (hit), then a
    different row (miss)."""

    def __init__(self, name="bank_sweep_seq", seed=2):
        super().__init__(name, seed)

    async def body(self):
        self.geometry()
        for bank in range(16):
            for write in (bank & 1, 1 - (bank & 1)):
                r1 = self.rng.randrange(1 << self.row_w)
                r2 = (r1 + 1 + self.rng.randrange((1 << self.row_w) - 1)) % (1 << self.row_w)
                for row in (r1, r1, r2):
                    col = self.rng.randrange(1 << self.col_w)
                    await self.put(write, self.addr(bank, row, col), gap=self.rng.randint(0, 2))


class ConflictSeq(HostSeq):
    """One bank, two rows in turn: every request is a row miss."""

    def __init__(self, name="conflict_seq", seed=3, n=60):
        super().__init__(name, seed)
        self.n = n

    async def body(self):
        self.geometry()
        rows = (7, 9)
        for i in range(self.n):
            await self.put(i & 1, self.addr(5, rows[i & 1], i % (1 << self.col_w)))


class BurstSeq(HostSeq):
    """Requests with no gaps, enough to fill the FIFO and hold it full."""

    def __init__(self, name="burst_seq", seed=4, n=120):
        super().__init__(name, seed)
        self.n = n

    async def body(self):
        self.geometry()
        for _ in range(self.n):
            await self.put(self.rng.getrandbits(1),
                           self.addr(self.rng.randrange(16), self.rng.randrange(8),
                                     self.rng.randrange(1 << self.col_w)))


class SparseSeq(HostSeq):
    """A few requests with long gaps, so the controller goes idle between them."""

    def __init__(self, name="sparse_seq", seed=5, n=20, gap=120):
        super().__init__(name, seed)
        self.n, self.gap = n, gap

    async def body(self):
        self.geometry()
        for _ in range(self.n):
            await self.put(self.rng.getrandbits(1),
                           self.addr(self.rng.randrange(16), self.rng.randrange(1 << self.row_w),
                                     self.rng.randrange(1 << self.col_w)), self.gap)


# ---- write masks (host mask: bit beat*4 + byte lane, 1 = inhibit) ---------------------------

def pair_mask(rng):
    """A random mask a WDM can carry: byte 0 = byte 1 and byte 2 = byte 3 in every beat."""
    m = 0
    for beat in range(8):
        m |= (rng.getrandbits(1) * 3 | rng.getrandbits(1) * 12) << (beat * 4)
    return m


def is_pairs(m):
    return all(((m >> (b * 4)) & 1) == ((m >> (b * 4 + 1)) & 1)
               and ((m >> (b * 4 + 2)) & 1) == ((m >> (b * 4 + 3)) & 1) for b in range(8))


def odd_mask(rng):
    """A random mask that needs a WSM."""
    while True:
        m = rng.getrandbits(32)
        if not is_pairs(m):
            return m


def any_mask(rng):
    """Any class; none, all, one byte, sparse and dense masks are all common."""
    k = rng.randrange(8)
    return (0, 0xFFFFFFFF, 1 << rng.randrange(32), pair_mask(rng), odd_mask(rng),
            rng.getrandbits(32) & rng.getrandbits(32) & rng.getrandbits(32),
            rng.getrandbits(32) | rng.getrandbits(32) | rng.getrandbits(32),
            rng.getrandbits(32))[k]


class MaskClosedSeq(HostSeq):
    """First access to banks 0 and 1 is a masked write (a WDM, a WSM) to a closed bank. Run it first:
    the banks that nothing has touched yet are closed."""

    async def body(self):
        self.geometry()
        await self.put(1, self.addr(0, 20, 0), wmask=pair_mask(self.rng) or 3)
        await self.put(1, self.addr(1, 20, 1), wmask=odd_mask(self.rng))


class MaskSeq(HostSeq):
    """Directed masks: each of the 32 bytes alone, pair masks (WDM), all bytes, no byte, masks that
    need a WSM, a masked write to a word never written, and masked writes back to back with reads
    and with other writes (row hit, miss and closed)."""

    async def body(self):
        self.geometry()
        n = 0
        for i in range(32):
            a = self.addr(i % 16, 5 + i // 16, i % 8)
            await self.put(1, a)
            await self.put(1, a, wmask=1 << i)
            await self.put(0, a)
            n += 1
        for k in range(10):
            a = self.addr(k % 16, 9, k)
            await self.put(1, a)
            await self.put(1, a, wmask=pair_mask(self.rng) or 3)
            await self.put(0, a)
        for m in (0xFFFFFFFF, 0, 0x0000FFFF, 0xFFFF0000, 0x55555555, 0xAAAAAAAA, 0x0F0F0F0F, 0x03030303):
            a = self.addr(2, 11, 3)
            await self.put(1, a)
            await self.put(1, a, wmask=m)
            await self.put(0, a)
        for k in range(8):                                  # never-written words
            a = self.addr(k, 13, k)
            await self.put(1, a, wmask=odd_mask(self.rng) if k % 2 else pair_mask(self.rng) or 12)
            await self.put(0, a)
        for k in range(6):                                  # back to back, one row, then a miss
            for j in range(6):
                await self.put(1, self.addr(1, 14, j), wmask=any_mask(self.rng))
            await self.put(0, self.addr(1, 14, k))
            await self.put(1, self.addr(1, 15 + k, 0), wmask=any_mask(self.rng))
            await self.put(0, self.addr(1, 14, 0))


class MaskMixSeq(HostSeq):
    """Random reads and writes over a small pool; every write has a random mask."""

    def __init__(self, name="mask_mix", seed=1, n=600, p_gap=0.3):
        super().__init__(name, seed)
        self.n, self.p_gap = n, p_gap

    async def body(self):
        self.geometry()
        pool = [self.addr(self.rng.randrange(16), self.rng.choice((1, 2, 3)), self.rng.randrange(8))
                for _ in range(24)]
        for _ in range(self.n):
            gap = self.rng.randint(1, 3) if self.rng.random() < self.p_gap else 0
            w = self.rng.getrandbits(1)
            await self.put(w, self.rng.choice(pool), gap, wmask=any_mask(self.rng) if w else 0)
