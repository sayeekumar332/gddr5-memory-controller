"""Data path of gddr5_ctrl_data: device attachment, scoreboard, coverage and sequences.

The scoreboard keeps its own picture of the host side: a dictionary of the last word written to
each flat address (in request order) and a queue of requests that have been accepted but whose
column command has not yet been seen. It does not use the device model for the expected values.

For every column command it expects, at fixed cycles counted from the command (T = the cycle the
command is on `cmd`; see rtl/gddr5_datapath_README.md):
  write: dq_wvalid with the low 128 bits of the host word in T+1+WL and the high 128 bits in T+2+WL
  read:  r_valid with the host word in T+3+CL (the halves arrive in T+1+CL and T+2+CL and the
         assembled word is registered once)
With DBI on (DATA_WDBI) the write halves are the DBI-encoded bytes and dq_wdbi carries the DBI_n
bits of the same cycle (all ones otherwise). With both CRCs on, the device model may inject
errors (`device.faults`); the scoreboard then expects the matching CRC error pulse at its exact
cycle (write: T+4+WL+CRCWL, read: T+4+CL+CRCRL), and no pulse otherwise; a flipped read bit
changes the returned word as the DBI decode maps it.
It also checks that no data appears in any other cycle, that the write queue level equals the number
of accepted writes whose column command has not issued, that no data-path error flag rises, and
(at the end) that every word the host wrote sits in the device model at the (bank, row, column) the
address map gives for it.
"""

from collections import deque, namedtuple

from cocotb_coverage.coverage import CoverPoint, coverage_section
from pyuvm import ConfigDB, uvm_analysis_port, uvm_subscriber

from dram_model import HALF, HALF_MASK, UNWRITTEN
from gddr5_edc import ALL_ONES_DBI, dbi_decode, dbi_encode
from uvm_items import decode
from uvm_mask import mask_class
from uvm_seqs import HostSeq

BYTE_ONES = [0xFF << (8 * i) for i in range(32)]


def merge(old, new, wmask):
    """The word after a write with `wmask` (bit i = byte i of the word, 1 = keep the old byte)."""
    keep = sum(BYTE_ONES[i] for i in range(32) if (wmask >> i) & 1)
    return (new & ~keep) | (old & keep)

WRITE_CODES = (6, 7, 8, 9, 10, 11)
READ_CODES = (4, 5)

Req = namedtuple("Req", "write addr word")


class DataScoreboard(uvm_subscriber):
    MAX_MESSAGES = 20

    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        self.bfm = bfm
        self.wl, self.cl = int(bfm.dut.DATA_WL.value), int(bfm.dut.DATA_CL.value)
        self.mode, self.xor = bfm.param("MAP_MODE"), bfm.param("MAP_XOR")
        self.col_w = bfm.param("DEV_COL_W")
        self.depth = bfm.param("FIFO_DEPTH")
        self.wdbi, self.rdbi = int(bfm.dut.DATA_WDBI.value), int(bfm.dut.DATA_RDBI.value)
        self.crc_w, self.crc_r = int(bfm.dut.DATA_CRC_W.value), int(bfm.dut.DATA_CRC_R.value)
        self.crcwl, self.crcrl = int(bfm.dut.DATA_CRCWL.value), int(bfm.dut.DATA_CRCRL.value)
        self.bfm = bfm
        self.exp_wdbi = {}             # cycle -> expected DBI_n of the write half
        self.exp_cw, self.exp_cr = set(), set()    # cycles with an expected CRC error pulse
        self.nw = self.nr = 0          # column commands seen so far, by kind
        self.ev_ap = uvm_analysis_port("ev_ap", self)
        self.host = {}                 # flat address -> last word written
        self.pending = deque()         # accepted, column command not yet seen
        self.exp_w = {}                # cycle -> expected 128-bit half on dq_wdata
        self.exp_r = {}                # cycle -> expected 256-bit word on r_data
        self.level = 0
        self.n_errors, self.messages = 0, []
        self.reads_acc = self.reads_ret = self.writes_acc = 0
        self.last = None               # previous accepted request kind and address
        self.run = (None, 0)           # kind of the current run of equal requests and its length
        self.max_level = 0
        self.last_masked = False
        self.wmask_exp = []            # (bank, row, col, mask) of each masked write, in order

    def error(self, cycle, text):
        self.n_errors += 1
        if len(self.messages) < self.MAX_MESSAGES:
            self.messages.append(f"cycle {cycle}: {text}")
            self.logger.error("cycle %d: %s", cycle, text)

    def idle(self):
        return not self.pending and not self.exp_r and not self.exp_w and not self.exp_cw and not self.exp_cr

    def write(self, t):
        now = t.cycle
        for name, v in zip(("err_wunderflow", "err_woverflow", "err_rmissing", "err_runexpected"),
                           t.derrs):
            if v:
                self.error(now, f"{name} high")
        if t.crc[2]:
            self.error(now, "err_edc_clash high")
        if bool(t.crc[0]) != (now in self.exp_cw):
            self.error(now, "crc_werr high with no write fault" if t.crc[0]
                       else "crc_werr missing for an injected write EDC fault")
        if bool(t.crc[1]) != (now in self.exp_cr):
            self.error(now, "crc_rerr high with no read fault" if t.crc[1]
                       else "crc_rerr missing for an injected read fault")
        self.exp_cw.discard(now)
        self.exp_cr.discard(now)
        if t.wlevel != self.level:
            self.error(now, f"wlevel {t.wlevel}, expected {self.level}")

        # host side: an accepted request
        if t.accepted:
            if t.h_write:
                old = self.host.get(t.h_addr)
                self.host[t.h_addr] = merge(UNWRITTEN if old is None else old, t.wdata, t.wmask)
                if t.wmask:
                    self.wmask_exp.append(decode(self.mode, self.xor, t.h_addr, self.col_w) + (t.wmask,))
                    self.ev_ap.write(("mask", t.wmask, old is not None))
                    for i in range(32):
                        if (t.wmask >> i) & 1:
                            self.ev_ap.write(("masklane", i))
                self.writes_acc += 1
                self.pending.append(Req(1, t.h_addr, t.wdata))
                self.level += 1
                self.max_level = max(self.max_level, self.level)
                self.ev_ap.write(("write", t.h_addr, t.wdata, self.level))
            else:
                word = self.host.get(t.h_addr, UNWRITTEN)
                self.reads_acc += 1
                self.pending.append(Req(0, t.h_addr, word))
                self.ev_ap.write(("read", t.h_addr, word, self.level))
            if self.last_masked:
                self.ev_ap.write(("after_mask", "wr" if t.h_write else "rd"))
            self.last_masked = bool(t.h_write and t.wmask)
            kind = t.h_write
            self.run = (kind, self.run[1] + 1 if self.run[0] == kind else 1)
            self.ev_ap.write(("run", kind, self.run[1]))
            if self.last is not None and self.last[0] != kind:
                self.ev_ap.write(("turn", self.last[0], kind))
            self.last = (kind, t.h_addr)

        # a column command: pair it with the oldest accepted request
        if t.valid and (t.code in WRITE_CODES or t.code in READ_CODES):
            is_write = t.code in WRITE_CODES
            if not self.pending:
                self.error(now, "column command with no accepted request")
            else:
                req = self.pending.popleft()
                if req.write != int(is_write):
                    self.error(now, f"{'write' if is_write else 'read'} command for a "
                                    f"{'write' if req.write else 'read'} request")
                elif is_write:
                    self.level -= 1
                    bus, dbi = dbi_encode(req.word) if self.wdbi else (req.word, ALL_ONES_DBI)
                    self.exp_w[now + 1 + self.wl] = bus & HALF_MASK
                    self.exp_w[now + 2 + self.wl] = bus >> HALF
                    self.exp_wdbi[now + 1 + self.wl] = dbi & 0xFFFF
                    self.exp_wdbi[now + 2 + self.wl] = dbi >> 16
                    dev = self.bfm.device
                    fl = dev.faults if dev is not None else {}
                    if self.nw in fl.get("wdata", {}):
                        self.error(now, "write data faults are not supported by this scoreboard")
                    if self.crc_w and self.nw in fl.get("wedc", {}):
                        self.exp_cw.add(now + 4 + self.wl + self.crcwl)
                        self.ev_ap.write(("fault", "wedc"))
                    self.nw += 1
                else:
                    word = req.word
                    dev = self.bfm.device
                    fl = dev.faults if dev is not None else {}
                    if self.nr in fl.get("rdata", {}):
                        bus, dbi = dbi_encode(word) if self.rdbi else (word, ALL_ONES_DBI)
                        bus ^= 1 << fl["rdata"][self.nr]
                        word = dbi_decode(bus, dbi) if self.rdbi else bus
                        if self.crc_r:
                            self.exp_cr.add(now + 4 + self.cl + self.crcrl)
                        self.ev_ap.write(("fault", "rdata"))
                    if self.crc_r and self.nr in fl.get("redc", {}):
                        self.exp_cr.add(now + 4 + self.cl + self.crcrl)
                        self.ev_ap.write(("fault", "redc"))
                    self.nr += 1
                    self.exp_r[now + 3 + self.cl] = (req.addr, word)

        # data cycles
        wv, wd = t.dq_w
        wdbi_want = self.exp_wdbi.pop(now, None)
        if now in self.exp_w:
            want = self.exp_w.pop(now)
            if not wv:
                self.error(now, "dq_wvalid low in a write data cycle")
            elif wd != want:
                self.error(now, f"dq_wdata {wd:#x}, expected {want:#x}")
            elif t.dq_wdbi != wdbi_want:
                self.error(now, f"dq_wdbi {t.dq_wdbi:#06x}, expected {wdbi_want:#06x}")
        elif wv:
            self.error(now, "dq_wvalid outside a write data window")
        if now in self.exp_r:
            addr, want = self.exp_r.pop(now)
            if not t.r_valid:
                self.error(now, f"r_valid low where the read of address {addr:#x} returns")
            else:
                self.reads_ret += 1
                if t.r_data != want:
                    self.error(now, f"read of address {addr:#x}: {t.r_data:#x}, expected {want:#x}")
        elif t.r_valid:
            self.error(now, "r_valid with no read due")

    def check_phase(self):
        if self.pending:
            self.error(-1, f"{len(self.pending)} accepted requests never issued")
        if self.exp_w or self.exp_r:
            self.error(-1, f"data still due: {len(self.exp_w)} write halves, {len(self.exp_r)} reads")
        if self.reads_ret != self.reads_acc:
            self.error(-1, f"{self.reads_ret} reads returned for {self.reads_acc} accepted")
        dev = self.bfm.device
        if dev is not None:
            for addr, word in self.host.items():
                bank, row, col = decode(self.mode, self.xor, addr, self.col_w)
                got = dev.mem.get((bank, row, col))
                if got != word:
                    self.error(-1, f"device holds {got if got is None else hex(got)} for address "
                                   f"{addr:#x} (bank {bank} row {row} col {col}), host wrote {word:#x}")
                    break
            got_masks = [k + (m,) for k, m in dev.mask_log]
            if got_masks != self.wmask_exp:
                self.error(-1, f"device saw {len(got_masks)} masked writes {got_masks[:3]}, "
                               f"host sent {len(self.wmask_exp)} {self.wmask_exp[:3]}")
            if dev.errors:
                for e in dev.errors[:5]:
                    self.error(-1, "device model: " + e)
        assert self.n_errors == 0, (f"{self.n_errors} data errors; first:\n  "
                                    + "\n  ".join(self.messages))

    def report_phase(self):
        self.logger.info("data: %d writes, %d reads returned, queue level up to %d, %d errors",
                         self.writes_acc, self.reads_ret, self.max_level, self.n_errors)


class DataCoverage(uvm_subscriber):
    """Bins over the events the scoreboard emits. Percentages are over these bins only."""

    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        mode, xor, col_w = bfm.param("MAP_MODE"), bfm.param("MAP_XOR"), bfm.param("DEV_COL_W")
        depth = bfm.param("FIFO_DEPTH")
        self.written = {}              # flat address -> number of writes so far
        self.last_kind_addr = None

        def bank(e):
            return decode(mode, xor, e[1], col_w)[0]

        def word_class(e):
            if e[0] != "write":
                return None
            w = e[2]
            return "zero" if w == 0 else "ones" if w == (1 << 256) - 1 else "other"

        def raw(e):
            return e[0] == "read" and self.written.get(e[1], 0) > 0

        def dbi_inv(e):
            if e[0] != "write":
                return None
            n = sum(1 for i in range(32) if bin((e[2] >> (8 * i)) & 0xFF).count("1") < 4)
            return "none" if n == 0 else "all" if n == 32 else "some"

        def has_zeros(k):
            def f(e):
                if e[0] != "write":
                    return None
                return True if any(bin((e[2] >> (8 * i)) & 0xFF).count("1") == 8 - k
                                   for i in range(32)) else None
            return f

        crc_on = bool(int(bfm.dut.DATA_CRC_W.value) and int(bfm.dut.DATA_CRC_R.value))
        extra = [CoverPoint("top.data.fault", xf=lambda e: e[1] if e[0] == "fault" else None,
                            bins=["rdata", "wedc", "redc"])] if crc_on else []
        if bfm.wmask_en:
            force = bfm.param("MASK_FORCE_WSM") != 0

            def mask_size(e):
                if e[0] != "mask":
                    return None
                n = bin(e[1]).count("1")
                return "one" if n == 1 else "few" if n <= 8 else "many" if n < 32 else "all"

            extra += [
                CoverPoint("top.data.mask_class",
                           xf=lambda e: mask_class(e[1], force)[1:] if e[0] == "mask" else None,
                           bins=["SM"] if force else ["DM", "SM"]),
                CoverPoint("top.data.mask_size", xf=mask_size, bins=["one", "few", "many", "all"]),
                CoverPoint("top.data.mask_lane", xf=lambda e: e[1] if e[0] == "masklane" else None,
                           bins=list(range(32))),
                CoverPoint("top.data.mask_target",
                           xf=lambda e: ("written" if e[2] else "unwritten") if e[0] == "mask" else None,
                           bins=["written", "unwritten"]),
                CoverPoint("top.data.mask_then", xf=lambda e: e[1] if e[0] == "after_mask" else None,
                           bins=["wr", "rd"]),
            ]

        @coverage_section(
            CoverPoint("top.data.dbi_inv", xf=dbi_inv, bins=["none", "some", "all"]),
            CoverPoint("top.data.dbi_four_zeros", xf=has_zeros(4), bins=[True]),
            CoverPoint("top.data.dbi_five_zeros", xf=has_zeros(5), bins=[True]),
            *extra,
            CoverPoint("top.data.bank_w", xf=lambda e: bank(e) if e[0] == "write" else None,
                       bins=list(range(16))),
            CoverPoint("top.data.bank_r", xf=lambda e: bank(e) if e[0] == "read" else None,
                       bins=list(range(16))),
            CoverPoint("top.data.word", xf=word_class, bins=["zero", "ones", "other"]),
            CoverPoint("top.data.read_of", xf=self.read_of, bins=["written_once", "rewritten",
                                                                 "unwritten", "adjacent"]),
            CoverPoint("top.data.run", xf=lambda e: ("w" if e[1] else "r") + "4"
                       if e[0] == "run" and e[2] >= 4 else None, bins=["w4", "r4"]),
            CoverPoint("top.data.turn", xf=lambda e: ("rd_to_wr" if e[2] else "wr_to_rd")
                       if e[0] == "turn" else None, bins=["rd_to_wr", "wr_to_rd"]),
            CoverPoint("top.data.queue", xf=lambda e: ("full" if e[3] >= depth else "two")
                       if e[0] == "write" and e[3] >= 2 else None, bins=["two", "full"]),
        )
        def sample(e):
            pass

        self._sample = sample

    def read_of(self, e):
        if e[0] != "read":
            return None
        n = self.written.get(e[1], 0)
        if n == 0:
            return "unwritten"
        if self.last_kind_addr == (1, e[1]):
            return "adjacent"
        return "written_once" if n == 1 else "rewritten"

    def write(self, e):
        self._sample(e)
        if e[0] == "write":
            self.written[e[1]] = self.written.get(e[1], 0) + 1
            self.last_kind_addr = (1, e[1])
        elif e[0] == "read":
            self.last_kind_addr = (0, e[1])


# ---- sequences ------------------------------------------------------------------------------

class DataSeq(HostSeq):
    """Base: a few addresses on one row, so that reads find what was written."""

    def a(self, bank=0, row=1, col=0):
        return self.addr(bank, row, col)


class RawSeq(DataSeq):
    """Write, then read the same address after 0, 1, 2 and 5 other requests."""

    async def body(self):
        self.geometry()
        for k, dist in enumerate((0, 1, 2, 5)):
            a = self.a(bank=k, col=3)
            await self.put(1, a, data=self.rng.getrandbits(256))
            for j in range(dist):
                await self.put(0, self.a(bank=k + 4, col=j))
            await self.put(0, a)


class WawSeq(DataSeq):
    """Write twice to one address, then read: the last word wins."""

    async def body(self):
        self.geometry()
        for k in range(3):
            a = self.a(bank=k, col=5)
            await self.put(1, a, data=self.rng.getrandbits(256))
            await self.put(1, a, data=self.rng.getrandbits(256))
            await self.put(0, a)
            await self.put(0, a)


class UnwrittenSeq(DataSeq):
    async def body(self):
        self.geometry()
        for k in range(4):
            await self.put(0, self.a(bank=k, row=9, col=k))


class PatternSeq(DataSeq):
    """All zero, all ones, alternating bits and one set bit at a time (every 5th position)."""

    async def body(self):
        self.geometry()
        words = [0, (1 << 256) - 1, int("A" * 64, 16), int("5" * 64, 16)]
        words += [1 << b for b in range(0, 256, 5)]
        for i, w in enumerate(words):
            await self.put(1, self.a(bank=i % 16, row=2 + i // 16, col=i % 4), data=w)
        for i in range(len(words)):
            await self.put(0, self.a(bank=i % 16, row=2 + i // 16, col=i % 4))


class DbiSeq(DataSeq):
    """Words on both sides of the DBI threshold: bytes with 3, 4 and 5 zeros, all zeros and all
    ones, and words that mix inverted and plain bytes."""

    async def body(self):
        self.geometry()

        def rep(b):
            return int.from_bytes(bytes([b] * 32), "little")

        words = [rep(0x0F), rep(0xF0), rep(0x1F), rep(0xE0), rep(0x07), rep(0x7F), rep(0xFE), rep(0x00)]
        for _ in range(12):
            w = 0
            for i in range(32):
                bits = self.rng.sample(range(8), self.rng.randint(0, 8))
                w |= (0xFF & ~sum(1 << b for b in bits)) << (8 * i)
            words.append(w)
        for i, w in enumerate(words):
            await self.put(1, self.a(bank=i % 8, row=6 + i // 16, col=i % 4), data=w)
        for i in range(len(words)):
            await self.put(0, self.a(bank=i % 8, row=6 + i // 16, col=i % 4))


class BankDataSeq(DataSeq):
    """Every bank written and read."""

    async def body(self):
        self.geometry()
        for b in range(16):
            await self.put(1, self.a(bank=b, row=3, col=1), data=self.rng.getrandbits(256))
        for b in range(16):
            await self.put(0, self.a(bank=b, row=3, col=1))


class RunDataSeq(DataSeq):
    """Long runs of writes then reads, back to back: fills the write queue and keeps the data
    windows as close as the column spacing allows."""

    async def body(self):
        self.geometry()
        n = self.depth + 6
        for rep in range(2):
            for i in range(n):
                await self.put(1, self.a(bank=i % 4, row=4, col=i), data=self.rng.getrandbits(256))
            for i in range(n):
                await self.put(0, self.a(bank=i % 4, row=4, col=i))


class MixDataSeq(DataSeq):
    """Random reads and writes over a small address pool, with gaps."""

    def __init__(self, name="mix", seed=1, n=600, p_gap=0.3):
        super().__init__(name, seed)
        self.n, self.p_gap = n, p_gap

    async def body(self):
        self.geometry()
        pool = [self.a(bank=self.rng.randrange(16), row=self.rng.choice((1, 2, 3)),
                       col=self.rng.randrange(8)) for _ in range(24)]
        for _ in range(self.n):
            gap = self.rng.randint(1, 3) if self.rng.random() < self.p_gap else 0
            await self.put(self.rng.getrandbits(1), self.rng.choice(pool), gap)
