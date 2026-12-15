"""Behavioural GDDR5 device model for the data-path tests (cycle level).

It reads the command pins, decodes them from the Table 17 / Table 6 tables of test_cmd_enc.py (not
from the RTL), keeps one open row per bank, stores one 256-bit word per (bank, row, column) and
drives the DQ bus.

Convention (same as rtl/gddr5_datapath.v): the pins of a command are on the device in cycle P.
Write data is sampled in cycles P+WL and P+WL+1 (low 128 bits first); read data is driven in cycles
P+CL and P+CL+1. A cycle is the time between two rising clock edges; this model reads the pins at a
rising edge (they are the values of the cycle that just ended) and drives new values right after it.

Checks (each adds a line to `errors`): ACTIVE on an open bank, READ or WRITE with no open row,
PRECHARGE and REFRESH rules for rows, write data absent or present in the wrong cycles, two
transfers on the DQ bus in the same cycle, unknown pin patterns. It does not check command timing
(tRCD and so on); the controller has its own checks for that.
"""

from cocotb.triggers import RisingEdge

from test_cmd_enc import PHASE1_ORDER, PHASE2_ORDER, PINS, WRITE_MASK

UNWRITTEN = 0xDEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D
HALF = 128
HALF_MASK = (1 << HALF) - 1


def unpack(order, word):
    return {n: (word >> (len(order) - 1 - i)) & 1 for i, n in enumerate(order)}


def decode_pins(cs, ras, cas, we, ph1, ph2, abin1, abin2):
    """Return (name, bank, addr) for the pins, or None if the pattern is not a known command."""
    if not abin1:
        ph1 ^= 0x1FF
    if not abin2:
        ph2 ^= 0x1FF
    v = unpack(PHASE1_ORDER, ph1)
    v.update(unpack(PHASE2_ORDER, ph2))
    bank = sum(v[f"BA{i}"] << i for i in range(4))
    pins = (cs, ras, cas, we)
    if pins == PINS["DES"]:
        return ("DES", 0, 0)
    if pins == PINS["NOP"]:
        return ("NOP", 0, 0)
    col = sum(v[f"A{i}"] << i for i in range(8))
    if pins == PINS["ACT"]:
        return ("ACT", bank, sum(v[f"A{i}"] << i for i in range(14)))
    if pins == PINS["MRS"]:
        return ("MRS", bank, sum(v[f"A{i}"] << i for i in range(12)))
    if pins == (0, 1, 0, 1):                       # READ family
        if (v["A11"], v["A10"], v["A8"]) == (1, 1, 0):
            return ("RDTR", 0, 0)
        if v["A11"] == 0 and v["A10"] == 0:
            return ("RDA" if v["A8"] else "RD", bank, col)
        return None
    if pins == (0, 1, 0, 0):                       # WRITE family
        if (v["A11"], v["A10"], v["A8"]) == (1, 1, 0):
            return ("WRTR", 0, 0)
        for name, key in WRITE_MASK.items():
            if (v["A11"], v["A10"], v["A8"]) == key:
                return (name, bank, col)
        return None
    if pins == (0, 0, 1, 0):                       # PRECHARGE
        return ("PREALL", 0, 0) if v["A8"] else ("PRE", bank, 0)
    if pins == (0, 0, 0, 1):                       # REFRESH family
        return ("REF", 0, 0) if v["A8"] else ("REFPB", bank, 0)
    return None


class DramCore:
    """The device state machine, with no simulator access: `step` takes the pins and the DQ write
    bus of one cycle, `drive_for` gives the read data to put on the DQ bus in a cycle. The cocotb
    wrapper `DramModel` below and the pyuvm environment (tests_pyuvm/uvm_device.py) both use it."""

    def __init__(self, wl, cl):
        self.wl, self.cl = wl, cl
        self.mem = {}                 # (bank, row, col) -> 256-bit word
        self.open = {}                # bank -> row
        self.errors = []
        self.drive = {}               # cycle -> (valid, data) to drive in that cycle
        self.wr_first = {}            # cycle -> key of the write whose first half is due
        self.wr_second = {}           # cycle -> key of the write whose second half is due
        self.low = {}                 # key -> first half, while the second half is awaited
        self.reads = self.writes = 0
        self.last_bus = {}            # cycle -> "r" or "w" (for the one-transfer-per-cycle check)
        self.cycle = 0

    def err(self, text):
        if len(self.errors) < 20:
            self.errors.append(f"cycle {self.cycle}: {text}")

    def word(self, key):
        return self.mem.get(key, UNWRITTEN)

    def bus(self, cycle, kind):
        if cycle in self.last_bus and self.last_bus[cycle] != kind:
            self.err(f"DQ bus used for a {kind}-transfer and a {self.last_bus[cycle]}-transfer in cycle {cycle}")
        self.last_bus[cycle] = kind

    def command(self, c, name, bank, addr):
        """c: the cycle the pins were on the device."""
        if name == "ACT":
            if bank in self.open:
                self.err(f"ACTIVE bank {bank} while row {self.open[bank]} is open")
            self.open[bank] = addr
        elif name in ("PRE",):
            self.open.pop(bank, None)
        elif name == "PREALL":
            self.open.clear()
        elif name in ("REF", "REFPB"):
            if (name == "REF" and self.open) or (name == "REFPB" and bank in self.open):
                self.err(f"{name} with open rows {sorted(self.open)}")
        elif name in ("RD", "RDA") or name in WRITE_MASK:
            if bank not in self.open:
                self.err(f"{name} bank {bank} with no open row")
                return
            key = (bank, self.open[bank], addr)
            if name in ("RD", "RDA"):
                self.reads += 1
                word = self.word(key)
                for k in (0, 1):
                    cycle = c + self.cl + k
                    self.bus(cycle, "r")
                    self.drive[cycle] = (1, (word >> (HALF * k)) & HALF_MASK)
            else:
                self.writes += 1
                self.wr_first[c + self.wl] = key
                self.bus(c + self.wl, "w")
                self.bus(c + self.wl + 1, "w")
                self.wr_second[c + self.wl + 1] = key
            if name.endswith("A"):
                self.open.pop(bank, None)

    def step(self, c, pins, wvalid, wdata):
        """One cycle c: `pins` is the 8-tuple (cs, ras, cas, we, ph1, ph2, abi_n1, abi_n2) on the
        device in that cycle, wvalid/wdata the DQ write bus in the same cycle."""
        self.cycle = c
        cmd = decode_pins(*pins)
        if cmd is None:
            self.err("unknown command pins")
        else:
            self.command(c, *cmd)
        if c in self.wr_first:
            key = self.wr_first.pop(c)
            if not wvalid:
                self.err("write data missing in the first cycle")
                self.low[key] = 0
            else:
                self.low[key] = wdata
        elif c in self.wr_second:
            key = self.wr_second.pop(c)
            if not wvalid:
                self.err("write data missing in the second cycle")
            else:
                self.mem[key] = (wdata << HALF) | self.low.pop(key, 0)
        elif wvalid:
            self.err("write data outside a write window")

    def drive_for(self, cycle):
        return self.drive.pop(cycle, (0, 0))


class DramModel(DramCore):
    """cocotb wrapper: reads the pins at each rising edge (the values of the cycle that just
    ended) and drives the read data right after it."""

    def __init__(self, dut, wl, cl):
        super().__init__(wl, cl)
        self.dut = dut
        self.edge = 0

    async def run(self):
        d = self.dut
        while True:
            await RisingEdge(d.clk)
            self.edge += 1
            c = self.edge - 1
            pins = (int(d.cs_n.value), int(d.ras_n.value), int(d.cas_n.value), int(d.we_n.value),
                    int(d.addr_ph1.value), int(d.addr_ph2.value),
                    int(d.abi_n_ph1.value), int(d.abi_n_ph2.value))
            wvalid = int(d.dq_wvalid.value)
            self.step(c, pins, wvalid, int(d.dq_wdata.value) if wvalid else 0)
            valid, data = self.drive_for(self.edge)
            d.dq_rvalid.value = valid
            d.dq_rdata.value = data
