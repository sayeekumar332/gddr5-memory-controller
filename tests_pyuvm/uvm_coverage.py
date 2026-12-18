"""Functional coverage for gddr5_ctrl_top (cocotb-coverage).

Request coverage is sampled once per accepted host request, from the scoreboard's own view of the
open rows. Cycle coverage is sampled every cycle. Bins that cannot occur in a configuration are
left out (with auto-precharge no row is ever open, so there is no hit, no miss and no PRE).
Percentages are computed over the bins listed here and say nothing about anything else.
"""

from collections import namedtuple

from cocotb_coverage.coverage import CoverCross, CoverPoint, coverage_db, coverage_section
from pyuvm import ConfigDB, uvm_subscriber

from uvm_mask import mask_class
from uvm_scoreboard import NAME

Cyc = namedtuple("Cyc", "cmd level backpressure hold_busy abi_cmd")

COL_NAMES = {"RD", "RDA", "WOM", "WOMA"}


def cmd_class(name):
    if name == "ACT":
        return "ACT"
    if name == "PRE":
        return "PRE"
    return "READ" if name in ("RD", "RDA") else "WRITE"


class RequestCoverage(uvm_subscriber):
    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        self.ap_mode = bfm.param("AUTO_PRECHARGE") != 0
        depth = bfm.param("FIFO_DEPTH")
        states = ["closed"] if self.ap_mode else ["closed", "hit", "miss"]
        mbins = None
        if bfm.wmask_en:
            force = bfm.param("MASK_FORCE_WSM") != 0

            def mclass(r):
                return mask_class(r.mask, force)[1:] if r.write and r.mask else None

            mbins = ["SM"] if force else ["DM", "SM"]

        @coverage_section(
            CoverPoint("top.req.kind", xf=lambda r: r.write, bins=[0, 1]),
            CoverPoint("top.req.bank", xf=lambda r: r.bank, bins=list(range(16))),
            CoverPoint("top.req.state", xf=lambda r: r.state, bins=states),
            CoverPoint("top.req.level", xf=lambda r: r.level, bins=list(range(depth))),
            CoverCross("top.req.kind_x_state", items=["top.req.kind", "top.req.state"]),
            CoverCross("top.req.bank_x_kind", items=["top.req.bank", "top.req.kind"]),
            CoverCross("top.req.bank_x_state", items=["top.req.bank", "top.req.state"]),
        )
        def sample(r):
            pass

        self._sample = sample
        self._sample_mask = None
        if mbins:
            # a second section: the cross needs the state point of the first one to exist
            @coverage_section(
                CoverPoint("top.req.mask_class", xf=mclass, bins=mbins),
                CoverCross("top.req.mask_x_state", items=["top.req.mask_class", "top.req.state"]),
            )
            def sample_mask(r):
                pass

            self._sample_mask = sample_mask

    def write(self, r):
        self._sample(r)
        if self._sample_mask is not None:
            self._sample_mask(r)


class CycleCoverage(uvm_subscriber):
    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        ap_mode = bfm.param("AUTO_PRECHARGE") != 0
        depth = bfm.param("FIFO_DEPTH")
        classes = ["ACT", "READ", "WRITE"] + ([] if ap_mode else ["PRE"])

        @coverage_section(
            CoverPoint("top.cyc.cmd", xf=lambda c: c.cmd, bins=classes),
            CoverPoint("top.cyc.level", xf=lambda c: c.level, bins=list(range(depth + 1))),
            CoverPoint("top.cyc.backpressure", xf=lambda c: c.backpressure, bins=[True]),
            CoverPoint("top.cyc.hold_busy", xf=lambda c: c.hold_busy, bins=[True]),
            CoverPoint("top.cyc.abi", xf=lambda c: c.abi_cmd[1], bins=[0, 1]),
            CoverCross("top.cyc.abi_x_cmd", items=["top.cyc.abi", "top.cyc.cmd"]),
        )
        def sample(c):
            pass

        self._sample = sample

    def write(self, t):
        # Backpressure: a request is presented and the controller does not take it.
        # Hold with work: hold is high while the controller is busy.
        cmd = cmd_class(NAME[t.code]) if t.valid else None
        self._sample(Cyc(cmd, t.level, bool(t.h_valid and not t.ready), bool(t.hold and t.busy),
                         (cmd, t.abi)))


def percent():
    return coverage_db["top"].cover_percentage


def report(log):
    """Log one line per coverage item and write coverage_<TEST><TAG>.xml; return the total."""
    for name in sorted(coverage_db):
        item = coverage_db[name]
        if "." in name[len("top."):]:                 # points and crosses, not the groups
            log("  %-26s %3d / %-3d", name, item.coverage, item.size)
            if item.coverage < item.size and hasattr(item, "detailed_coverage"):
                log("    not hit: %s", [b for b, n in item.detailed_coverage.items() if not n])
    return percent()
