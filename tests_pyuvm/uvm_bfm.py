"""Pin-level access to gddr5_ctrl_top: one clocked loop that drives and samples every cycle.

Each cycle, at the falling edge, the loop drives the host request (if one is pending), `hold`
and `abi_enable`, waits 1 ns for the outputs to settle, samples them, and publishes one
`CycleTxn` to every registered listener. The driver and the monitor never touch the pins.
"""

import os, re
import random
from dataclasses import dataclass

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Event, FallingEdge, RisingEdge, Timer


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

    def subscribe(self, fn):
        self.listeners.append(fn)

    async def reset(self):
        d = self.dut
        cocotb.start_soon(Clock(d.clk, 10, unit="ns").start())
        for s in ("h_valid", "h_write", "h_addr", "hold", "abi_enable", "cke_n_in", "init_start",
                  "pd_req", "sr_req", "train_done"):
            getattr(d, s).value = 0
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
            item = self.pending
            d.h_valid.value = int(item is not None)
            if item is not None:
                d.h_write.value = item.write
                d.h_addr.value = item.addr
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
                errs=(int(d.err_bank.value), int(d.err_timing.value), int(d.err_enc.value)))
            for fn in self.listeners:
                fn(txn)
            if txn.accepted:
                self.pending = None
                self.accepted.set()
            self.cycle += 1
            await FallingEdge(d.clk)

    async def send(self, item):
        """Present `item` to the controller and return once it has been accepted."""
        self.accepted.clear()
        self.pending = item
        await self.accepted.wait()
