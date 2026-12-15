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

    async def put(self, write, addr, gap=0, data=None):
        item = HostItem("req", write, addr, gap, data)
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
