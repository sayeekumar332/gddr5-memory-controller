"""Scoreboard for gddr5_ctrl_top.

Everything it checks comes from models written outside the RTL (the cocotb bank and timing models,
the pin reference, the address map in uvm_items.py and the open-row policy in `plan`):

1. Mapping and order: the commands issued for the accepted requests, in host order, with the
   open-row policy deciding where an ACT or PRE is needed.
2. Legality: every command is legal for the per-bank and cross-bank reference models.
3. Pins: the encoder outputs one cycle later equal the encoder reference.
4. Flags: no error flag rises, `hold` silences the command bus, the FIFO level and `h_ready` agree
   with the requests accepted and completed, and `busy` is high while work is queued.
At the end every accepted request must have completed.
"""

import sys
from collections import namedtuple
from pathlib import Path

from pyuvm import uvm_analysis_port, uvm_subscriber

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tests_cocotb"))
from test_bank_fsm import BankModel                                   # noqa: E402
from test_cmd_enc import expected as pins_expected                    # noqa: E402
from test_ctrl_core import BANK_PARAMS, KIND, NAME, plan              # noqa: E402
from test_timing import PARAM_NAMES as TIMING_PARAMS, TimingModel     # noqa: E402

from uvm_items import decode                                          # noqa: E402
from uvm_mask import MaskTracker, norm                                # noqa: E402

# One accepted host request as the scoreboard saw it: state is "closed", "hit" or "miss".
ReqInfo = namedtuple("ReqInfo", "cycle write bank row col state level mask", defaults=(0,))


class TopScoreboard(uvm_subscriber):
    MAX_MESSAGES = 20

    def build_phase(self):
        from pyuvm import ConfigDB
        bfm = ConfigDB().get(self, "", "bfm")
        self.bfm = bfm
        self.req_ap = uvm_analysis_port("req_ap", self)
        _, self.col_w = int(bfm.param("DEV_ROW_W")), int(bfm.param("DEV_COL_W"))
        self.mode, self.xor = bfm.param("MAP_MODE"), bfm.param("MAP_XOR")
        self.depth = bfm.param("FIFO_DEPTH")
        self.abi_low = bfm.param("ABI_MAX_LOW")
        self.ap_mode = bfm.param("AUTO_PRECHARGE") != 0
        self.bmodels = [BankModel({k: bfm.param(k) for k in BANK_PARAMS}) for _ in range(16)]
        self.tmodel = TimingModel({k: bfm.param(k) for k in TIMING_PARAMS})
        self.open_rows = {}
        self.expected = []
        self.seen = self.done = self.accepted = 0
        self.prev = None
        self.messages = []
        self.n_errors = 0
        self.checked_cycles = 0
        self.masks = MaskTracker(bfm)

    def error(self, cycle, text):
        self.n_errors += 1
        if len(self.messages) < self.MAX_MESSAGES:
            self.messages.append(f"cycle {cycle}: {text}")
            self.logger.error("cycle %d: %s", cycle, text)

    def idle(self):
        return self.accepted == self.done and self.seen == len(self.expected) and self.masks.idle()

    def write(self, t):
        now = t.cycle
        self.checked_cycles += 1
        mask_exp = self.masks.step(t, NAME[t.code] if t.valid else None, self.error)
        if self.prev is not None:
            exp = mask_exp or pins_expected(*self.prev, abi_max_low=self.abi_low)
            if t.pins != exp:
                self.error(now, f"pins {t.pins} != {exp} for {self.prev}")
        for name, v in zip(("err_bank", "err_timing", "err_enc"), t.errs):
            if v:
                self.error(now, f"{name} high")
        if not 0 <= t.level <= self.depth:
            self.error(now, f"fifo level {t.level} outside 0..{self.depth}")
        if t.ready != int(t.level < self.depth):
            self.error(now, f"h_ready {t.ready} at level {t.level}")
        if t.level > self.accepted - self.done:
            self.error(now, f"level {t.level} above queued {self.accepted - self.done}")
        if self.accepted > self.done and not t.busy:
            self.error(now, f"busy low with {self.accepted - self.done} requests queued")
        if t.hold and t.valid:
            self.error(now, "command issued during hold")

        kind = None
        ap = 0
        if t.valid:
            name = NAME[t.code]
            if name not in KIND:
                self.error(now, f"unexpected command {name}")
            else:
                kind, ap = KIND[name]
                if self.seen >= len(self.expected):
                    self.error(now, f"{name} with no request outstanding")
                else:
                    if (norm(name), t.bank, t.addr) != self.expected[self.seen]:
                        self.error(now, f"issued {(name, t.bank, t.addr)}, "
                                        f"expected {self.expected[self.seen]}")
                    self.seen += 1
                tvec = self.tmodel.vectors(now)
                if not self.bmodels[t.bank].flags(now)["can_" + kind]:
                    self.error(now, f"{name} illegal for bank {t.bank}")
                ok = {"act": tvec[0][t.bank], "rd": tvec[1][t.bank], "wr": tvec[2][t.bank],
                      "pre": tvec[3]}[kind]
                if not ok:
                    self.error(now, f"{name} violates a cross-bank spacing")
                if kind in ("rd", "wr"):
                    self.done += 1
        if kind is None:
            tvec = self.tmodel.vectors(now)
        for b in range(16):
            if kind is not None and b == t.bank:
                self.bmodels[b].step(now, kind, ap, t.addr)
            else:
                self.bmodels[b].step(now, None, 0, 0)
        self.tmodel.step(now, kind, t.bank, tvec)
        self.prev = (NAME[t.code] if t.valid else "DES", t.bank if t.valid else 0,
                     t.addr if t.valid else 0, t.abi)

        if t.accepted:
            bank, row, col = decode(self.mode, self.xor, t.h_addr, self.col_w)
            cur = self.open_rows.get(bank)
            state = "closed" if cur is None else ("hit" if cur == row else "miss")
            self.expected.extend(plan((t.h_write, bank, row, col), self.open_rows, self.ap_mode))
            self.accepted += 1
            self.req_ap.write(ReqInfo(now, t.h_write, bank, row, col, state, t.level, t.wmask))

    def check_phase(self):
        if self.accepted != self.done:
            self.error(-1, f"{self.accepted} requests accepted, {self.done} completed")
        if self.seen != len(self.expected):
            self.error(-1, f"{len(self.expected)} commands expected, {self.seen} seen")
        assert self.n_errors == 0, (f"{self.n_errors} scoreboard errors; first:\n  "
                                    + "\n  ".join(self.messages))

    def report_phase(self):
        self.logger.info("scoreboard: %d cycles, %d requests accepted and completed, %d commands, "
                         "%d errors", self.checked_cycles, self.done, self.seen, self.n_errors)
        if self.masks.en:
            self.logger.info("write masks: %s", self.masks.counts)
