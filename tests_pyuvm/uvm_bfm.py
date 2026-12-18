"""Pin-level access to gddr5_ctrl_top: one clocked loop that drives and samples every cycle.

Each cycle, at the falling edge, the loop drives the host request (if one is pending), `hold`
and `abi_enable`, waits 1 ns for the outputs to settle, samples them, and publishes one
`CycleTxn` to every registered listener. The driver and the monitor never touch the pins.
"""

import os, re
import random
import sys
from pathlib import Path
from dataclasses import dataclass

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Event, FallingEdge, RisingEdge, Timer

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tests_cocotb"))
MRS_CODE = 2


@dataclass
class CycleTxn:
    cycle: int
    hold: int
    abi: int
    h_valid: int
    h_write: int
    h_addr: int
    ready: int
    level: int
    busy: int
    valid: int
    code: int
    bank: int
    addr: int
    pins: tuple
    errs: tuple          # (err_bank, err_timing, err_enc)
    # Lifecycle observation and control (init, low power, training); see uvm_life.py.
    ctl: tuple = (0, 0, 0, 0, 0)   # init_start, pd_req, sr_req, train_req, train_done as driven
    edc: tuple = (1, 1)            # edc01_early, edc23_early as driven
    init_done: int = 0
    reset_dev_n: int = 1
    cke_n: int = 0
    in_pd: int = 0
    in_sr: int = 0
    need_train: int = 0
    wck_zero: int = 0
    wck_steps: tuple = ((0, 0), (0, 0))   # (step, inc) of channel 01 and 23
    wck_ok: int = 0
    wck_fail: int = 0
    bank_idle: int = 0
    ref_debt: int = 0
    req_done: int = 0
    err_refresh: int = 0
    # Data path (gddr5_ctrl_data only); see uvm_data.py.
    wdata: int = 0                 # h_wdata as driven
    wmask: int = 0                 # h_wmask as driven (a write that is presented, else 0)
    mask_busy: int = 0
    r_valid: int = 0
    r_data: int = 0
    dq_w: tuple = (0, 0)           # (dq_wvalid, dq_wdata)
    dq_r: tuple = (0, 0)           # (dq_rvalid, dq_rdata) as driven by the device model
    wlevel: int = 0
    derrs: tuple = (0, 0, 0, 0)    # err_wunderflow, err_woverflow, err_rmissing, err_runexpected
    dq_wdbi: int = 0xFFFF          # DBI_n of the write half
    crc: tuple = (0, 0, 0)         # crc_werr, crc_rerr, err_edc_clash

    @property
    def accepted(self):
        return bool(self.h_valid and self.ready)


def _netlist_param(name):
    """Parameter value for a gate-level netlist, where the parameters are gone.

    The value is the default in rtl/gddr5_ctrl_top.v unless NETLIST_PARAMS ("NAME=value ...",
    decimal) overrides it; NETLIST_PARAMS must list every parameter the netlist was built with
    that differs from the default.
    """
    over = dict(p.split("=") for p in os.environ.get("NETLIST_PARAMS", "").split())
    if name in over:
        return int(over[name])
    rtl = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rtl", "gddr5_ctrl_top.v")
    m = re.search(r"parameter\s+%s\s*=\s*(\d+)" % re.escape(name), open(rtl).read())
    if not m:
        raise AttributeError("no value for parameter " + name)
    return int(m.group(1))


class TopBfm:
    def __init__(self, dut):
        self.dut = dut
        self.cp = self._params_module(dut)
        self.listeners = []
        self.pending = None
        self.accepted = Event()
        self.rng = random.Random(0)
        self.p_hold_start = 0.0
        self.hold_len = 8
        self.cycle = 0
        self.running = False
        # Lifecycle controls, set by the life driver; the BFM drives them every cycle.
        self.ctl = dict(init_start=0, pd_req=0, sr_req=0, train_req=0)
        self.p_train_done = 0.3
        self.phy = None              # WCK2CK phase-detector model, see set_phy()
        self.mr3 = None
        self.has_wmask = hasattr(dut, "h_wmask")
        self.wmask_en = self.has_wmask and self.param("WMASK_EN") != 0
        self.has_data = hasattr(dut, "dq_wvalid")      # gddr5_ctrl_data: data path present
        self.device = None                             # DramCore, see uvm_device.py
        self.data_rng = random.Random(77)

    @staticmethod
    def _params_module(dut):
        """The module that carries the parameters: the wrapper's inner top, or the top itself."""
        try:
            return dut.u_top
        except AttributeError:
            return dut

    def param(self, name):
        try:
            return int(getattr(self.cp, name).value)
        except AttributeError:
            return _netlist_param(name)      # a netlist has no parameters (see _netlist_param)

    def configure(self, seed=0, p_hold_start=0.0, hold_len=8):
        self.rng = random.Random(seed)
        self.p_hold_start = p_hold_start
        self.hold_len = hold_len

    def set_phy(self, f, phase, seed=0):
        """Attach a delay-line / phase-detector model: lock points f and phase, per channel."""
        from test_wck_train import Phy
        self.phy = Phy(list(f), list(phase), False, random.Random(seed))
        enter = [0x110 + i for i in range(4)]       # MR3 values of the top's enter and exit forms,
        exit_ = [0x200 + i for i in range(4)]       # as in tests_cocotb/test_top_train.py
        self.mr3 = (enter, exit_)

    def subscribe(self, fn):
        self.listeners.append(fn)

    async def reset(self):
        d = self.dut
        cocotb.start_soon(Clock(d.clk, 10, unit="ns").start())
        if hasattr(d, "h_wmask"):
            d.h_wmask.value = 0
        for s in ("h_valid", "h_write", "h_addr", "hold", "abi_enable", "cke_n_in", "init_start",
                  "pd_req", "sr_req", "train_done", "train_req"):
            getattr(d, s).value = 0
        if self.has_data:
            for s in ("h_wdata", "dq_rvalid", "dq_rdata"):
                getattr(d, s).value = 0
            d.dq_rdbi.value = 0xFFFF
            d.edc.value = 0xFFFF
        d.edc01_early.value = 1
        d.edc23_early.value = 1
        d.rst_n.value = 0
        for _ in range(3):
            await RisingEdge(d.clk)
        await FallingEdge(d.clk)
        d.rst_n.value = 1

    async def run(self):
        d = self.dut
        hold_left = 0
        self.running = True
        await FallingEdge(d.clk)
        while True:
            if hold_left > 0:
                hold_left -= 1
                hold = 1
            elif self.rng.random() < self.p_hold_start:
                hold_left = self.rng.randint(1, self.hold_len)
                hold = 1
            else:
                hold = 0
            abi = self.rng.getrandbits(1)
            d.hold.value = hold
            d.abi_enable.value = abi
            c = self.ctl
            tdone = int(self.rng.random() < self.p_train_done)
            d.init_start.value = c["init_start"]
            d.pd_req.value = c["pd_req"]
            d.sr_req.value = c["sr_req"]
            d.train_req.value = c["train_req"]
            d.train_done.value = tdone
            edc = (self.phy.read(0, self.cycle), self.phy.read(1, self.cycle)) if self.phy else (1, 1)
            d.edc01_early.value = edc[0]
            d.edc23_early.value = edc[1]
            item = self.pending
            d.h_valid.value = int(item is not None)
            if item is not None:
                d.h_write.value = item.write
                d.h_addr.value = item.addr
                if self.has_wmask:
                    d.h_wmask.value = item.wmask if item.write and self.wmask_en else 0
                if self.has_data:
                    if item.write and item.data is None:
                        item.data = self.data_rng.getrandbits(256)
                    d.h_wdata.value = item.data or 0
            dq_r = (0, 0, 0xFFFF)
            if self.has_data:
                edc = 0xFFFF
                if self.device is not None:
                    dq_r = self.device.drive_for(self.cycle)
                    edc = self.device.edc_for(self.cycle)
                d.dq_rvalid.value = dq_r[0]
                d.dq_rdata.value = dq_r[1]
                d.dq_rdbi.value = dq_r[2]
                d.edc.value = edc
            await Timer(1, unit="ns")
            txn = CycleTxn(
                cycle=self.cycle, hold=hold, abi=abi,
                h_valid=int(item is not None),
                h_write=item.write if item is not None else 0,
                h_addr=item.addr if item is not None else 0,
                ready=int(d.h_ready.value), level=int(d.fifo_level.value),
                busy=int(d.busy.value), valid=int(d.cmd_valid.value), code=int(d.cmd.value),
                bank=int(d.cmd_bank.value), addr=int(d.cmd_addr.value),
                pins=(int(d.cs_n.value), int(d.ras_n.value), int(d.cas_n.value),
                      int(d.we_n.value), int(d.addr_ph1.value), int(d.addr_ph2.value),
                      int(d.abi_n_ph1.value), int(d.abi_n_ph2.value)),
                errs=(int(d.err_bank.value), int(d.err_timing.value), int(d.err_enc.value)),
                ctl=(c["init_start"], c["pd_req"], c["sr_req"], c["train_req"], tdone), edc=edc,
                init_done=int(d.init_done.value), reset_dev_n=int(d.reset_dev_n.value),
                cke_n=int(d.cke_n.value), in_pd=int(d.in_pd.value), in_sr=int(d.in_sr.value),
                need_train=int(d.need_train.value), wck_zero=int(d.wck_zero.value),
                wck_steps=((int(d.wck01_step.value), int(d.wck01_inc.value)),
                           (int(d.wck23_step.value), int(d.wck23_inc.value))),
                wck_ok=int(d.wck_ok.value), wck_fail=int(d.wck_fail.value),
                bank_idle=int(d.bank_idle.value), ref_debt=int(d.ref_debt.value),
                req_done=int(d.req_done.value), err_refresh=int(d.err_refresh.value),
                wmask=(item.wmask if item.write and self.wmask_en else 0)
                if item is not None else 0,
                mask_busy=int(d.mask_busy.value) if self.has_wmask else 0)
            if self.has_data:
                self._sample_data(txn, item, dq_r)
            if self.phy is not None:
                self._update_phy(txn)
            for fn in self.listeners:
                fn(txn)
            if txn.accepted:
                self.pending = None
                self.accepted.set()
            self.cycle += 1
            await FallingEdge(d.clk)

    def _sample_data(self, t, item, dq_r):
        d = self.dut
        t.wdata = (item.data or 0) if (item is not None and item.write) else 0
        t.r_valid = int(d.r_valid.value)
        t.r_data = int(d.r_data.value) if t.r_valid else 0
        wv = int(d.dq_wvalid.value)
        t.dq_w = (wv, int(d.dq_wdata.value) if wv else 0)
        t.dq_wdbi = int(d.dq_wdbi.value) if wv else 0xFFFF
        t.dq_r = dq_r
        t.crc = (int(d.crc_werr.value), int(d.crc_rerr.value), int(d.err_edc_clash.value))
        t.wlevel = int(d.wlevel.value)
        t.derrs = (int(d.err_wunderflow.value), int(d.err_woverflow.value),
                   int(d.err_rmissing.value), int(d.err_runexpected.value))
        if self.device is not None:
            self.device.step(t.cycle, t.pins, *t.dq_w, t.dq_wdbi)

    def _update_phy(self, t):
        """Move the delay lines as the controller asks and note the MR3 inversion it writes."""
        phy = self.phy
        if t.wck_zero:
            phy.d = [0, 0]
        for ch, (step, inc) in enumerate(t.wck_steps):
            if step:
                phy.d[ch] += 1 if inc else -1
        if t.valid and t.code == MRS_CODE and t.bank == 3 and t.addr in sum(self.mr3, []):
            k = sum(self.mr3, []).index(t.addr) % 4
            phy.inv = [k & 1, (k >> 1) & 1]

    async def send(self, item):
        """Present `item` to the controller and return once it has been accepted."""
        self.accepted.clear()
        self.pending = item
        await self.accepted.wait()
