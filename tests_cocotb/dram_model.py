"""Behavioural GDDR5 device model for the data-path tests (cycle level).

It reads the command pins, decodes them from the Table 17 / Table 6 tables of test_cmd_enc.py (not
from the RTL), keeps one open row per bank, stores one 256-bit word per (bank, row, column) and
drives the DQ bus.

Convention (same as rtl/gddr5_datapath.v): the pins of a command are on the device in cycle P.
Write data is sampled in cycles P+WL and P+WL+1 (low 128 bits first); read data is driven in cycles
P+CL and P+CL+1. A cycle is the time between two rising clock edges; this model reads the pins at a
rising edge (they are the values of the cycle that just ended) and drives new values right after it.

Optional (parameters wdbi, rdbi, crc_w, crc_r, crcwl, crcrl): data bus inversion on the DQ bus and
the EDC pins (tests_cocotb/gddr5_edc.py). The device decodes write data by DBI_n, encodes read
data, computes the CRC of the bus data and returns it on EDC WL+CRCWL (write) or CL+CRCRL (read)
cycles after the command pins, two cycles per burst. `faults` injects errors for the tests:
{"wdata": {n: bit}, "rdata": {n: bit}, "wedc": {n: bit}, "redc": {n: bit}} flips that bit of the
n-th write bus word / read bus word / write EDC / read EDC (n counts bursts from 0); a flipped
write word is stored as received and its CRC is computed from what was received.

Checks (each adds a line to `errors`): ACTIVE on an open bank, READ or WRITE with no open row,
Write masks (JESD212C.01 7.8): after a WDM / WDMA command the next cycle, after a WSM / WSMA
command the next two cycles, are mask cycles: NOP pins with the mask bits on the address pins
(Tables 19 and 22, pin lists from test_cmd_enc.MASK_PINS, ABI undone as for a command). A 1 inhibits
the write of that byte: the stored word keeps the old byte (the unwritten pattern if the word was
never written). WDM bit g*8+b covers the two bytes of DQ group g in beat b; WSM covers one byte per
group: the first mask cycle bytes 0 and 2, the second bytes 1 and 3. The device keeps the mask of
a write in host order, bit beat*4 + byte lane (= the byte index of the 256-bit word), and records
it in `mask_log`. The CRC and DBI of the bus are those of the data as sent, masks do not change
them. A command in a mask cycle is an error.

PRECHARGE and REFRESH rules for rows, write data absent or present in the wrong cycles, two
transfers on the DQ bus in the same cycle, unknown pin patterns. It does not check command timing
(tRCD and so on); the controller has its own checks for that.
"""

from cocotb.triggers import RisingEdge

from test_cmd_enc import MASK_PINS, PHASE1_ORDER, PHASE2_ORDER, PINS, WRITE_MASK
from gddr5_edc import ALL_ONES_DBI, burst_crc, dbi_decode, dbi_encode, edc_halves

UNWRITTEN = 0xDEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D_DEADBEEF_CAFEF00D
HALF = 128
HALF_MASK = (1 << HALF) - 1


def unpack(order, word):
    return {n: (word >> (len(order) - 1 - i)) & 1 for i, n in enumerate(order)}


def decode_mask(cs, ras, cas, we, ph1, ph2, abin1, abin2):
    """The 16 mask bits (bit g*8 + beat) on the address pins of a mask cycle."""
    if not abin1:
        ph1 ^= 0x1FF
    if not abin2:
        ph2 ^= 0x1FF
    v = unpack(PHASE1_ORDER, ph1)
    v.update(unpack(PHASE2_ORDER, ph2))
    return sum(v[pin] << (g * 8 + beat) for g in (0, 1) for beat, pin in enumerate(MASK_PINS[g]))


class MaskHold:
    """The mask of one write, collected from its mask cycles; `bits` is in host order."""

    def __init__(self, need, wide):
        self.need, self.wide, self.got, self.bits = need, wide, 0, 0

    def add(self, part, m):
        for g in (0, 1):
            for b in range(8):
                if (m >> (g * 8 + b)) & 1:
                    if self.wide:                       # WDM: both bytes of the group
                        self.bits |= 3 << (b * 4 + 2 * g)
                    else:                               # WSM: byte `part` of the group
                        self.bits |= 1 << (b * 4 + 2 * g + part)
        self.got += 1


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

    def __init__(self, wl, cl, wdbi=0, rdbi=0, crc_w=0, crc_r=0, crcwl=8, crcrl=3):
        self.wl, self.cl = wl, cl
        self.wdbi, self.rdbi, self.crc_w, self.crc_r = wdbi, rdbi, crc_w, crc_r
        self.crcwl, self.crcrl = crcwl, crcrl
        self.faults = {}
        self.edc = {}                 # cycle -> EDC pins (16 bits) to drive in that cycle
        self.edc_busy = {}            # cycle -> "r" or "w" (one EDC burst per cycle)
        self.wcount = self.rcount = 0
        self.low_dbi = {}
        self.mem = {}                 # (bank, row, col) -> 256-bit word
        self.open = {}                # bank -> row
        self.errors = []
        self.drive = {}               # cycle -> (valid, data) to drive in that cycle
        self.wr_first = {}            # cycle -> key of the write whose first half is due
        self.wr_second = {}           # cycle -> key of the write whose second half is due
        self.wr_hold = {}             # second-half cycle -> MaskHold of that write (None: no mask)
        self.mask_due = {}            # cycle -> (MaskHold, part) of a mask cycle expected then
        self.mask_log = []            # (key, host mask) of every masked write, in write order
        self.masked_writes = 0
        self.write_names = {}         # WOM / WDM / WSM (with or without A) -> count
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
                bus, dbi = dbi_encode(word) if self.rdbi else (word, ALL_ONES_DBI)
                crc = burst_crc(bus, dbi)               # of the correct data, as sent
                bit = self.faults.get("rdata", {}).get(self.rcount)
                if bit is not None:
                    bus ^= 1 << bit                      # corrupted on the way
                for k in (0, 1):
                    cycle = c + self.cl + k
                    self.bus(cycle, "r")
                    self.drive[cycle] = (1, (bus >> (HALF * k)) & HALF_MASK,
                                         (dbi >> (16 * k)) & 0xFFFF)
                if self.crc_r:
                    self.send_edc(c + self.cl + self.crcrl, crc, "r", self.rcount)
                self.rcount += 1
            else:
                self.writes += 1
                self.wr_first[c + self.wl] = key
                self.bus(c + self.wl, "w")
                self.bus(c + self.wl + 1, "w")
                self.wr_second[c + self.wl + 1] = key
                self.write_names[name] = self.write_names.get(name, 0) + 1
                hold = None
                if name.startswith(("WDM", "WSM")):
                    wide = name.startswith("WDM")
                    hold = MaskHold(1 if wide else 2, wide)
                    for part in range(hold.need):
                        if c + 1 + part in self.mask_due:
                            self.err(f"mask cycle {c + 1 + part} already taken")
                        self.mask_due[c + 1 + part] = (hold, part)
                self.wr_hold[c + self.wl + 1] = hold
            if name.endswith("A"):
                self.open.pop(bank, None)

    def send_edc(self, cycle, crc, kind, n):
        bit = self.faults.get("redc" if kind == "r" else "wedc", {}).get(n)
        if bit is not None:
            crc ^= 1 << bit
        for k, half in enumerate(edc_halves(crc)):
            if cycle + k in self.edc_busy:
                self.err(f"two EDC bursts in cycle {cycle + k}")
            self.edc_busy[cycle + k] = kind
            self.edc[cycle + k] = half

    def step(self, c, pins, wvalid, wdata, wdbi=0xFFFF):
        """One cycle c: `pins` is the 8-tuple (cs, ras, cas, we, ph1, ph2, abi_n1, abi_n2) on the
        device in that cycle, wvalid/wdata the DQ write bus in the same cycle."""
        self.cycle = c
        due = self.mask_due.pop(c, None)
        if due is not None:
            hold, part = due
            if pins[:4] != PINS["NOP"]:
                self.err("command or DESELECT in a mask cycle")
            else:
                hold.add(part, decode_mask(*pins))
        else:
            cmd = decode_pins(*pins)
            if cmd is None:
                self.err("unknown command pins")
            else:
                self.command(c, *cmd)
        if c in self.wr_first:
            key = self.wr_first.pop(c)
            if not wvalid:
                self.err("write data missing in the first cycle")
                self.low[key] = (0, 0xFFFF)
            else:
                self.low[key] = (wdata, wdbi)
        elif c in self.wr_second:
            key = self.wr_second.pop(c)
            if not wvalid:
                self.err("write data missing in the second cycle")
            else:
                lo, lodbi = self.low.pop(key, (0, 0xFFFF))
                bus = (wdata << HALF) | lo
                dbi = (wdbi << 16) | lodbi if self.wdbi else ALL_ONES_DBI
                n = self.wcount
                self.wcount += 1
                bit = self.faults.get("wdata", {}).get(n)
                if bit is not None:
                    bus ^= 1 << bit                  # corrupted on the way: stored as received
                new = dbi_decode(bus, dbi) if self.wdbi else bus
                hold = self.wr_hold.pop(c, None)
                if hold is not None:
                    if hold.got != hold.need:
                        self.err(f"write has {hold.got} of {hold.need} mask cycles at its data")
                    if hold.bits:
                        keep = sum(0xFF << (8 * i) for i in range(32) if (hold.bits >> i) & 1)
                        new = (new & ~keep) | (self.word(key) & keep)
                    self.mask_log.append((key, hold.bits))
                    self.masked_writes += 1
                self.mem[key] = new
                if self.crc_w:
                    # the second half arrives in cycle P+WL+1, so EDC starts at P+WL+CRCWL = c-1+CRCWL
                    self.send_edc(c - 1 + self.crcwl, burst_crc(bus, dbi), "w", n)
        elif wvalid:
            self.err("write data outside a write window")

    def drive_for(self, cycle):
        """(valid, data, dbi_n) to drive on the DQ read bus in `cycle`."""
        return self.drive.pop(cycle, (0, 0, 0xFFFF))

    def edc_for(self, cycle):
        """EDC pins in `cycle`: the CRC bits of a burst, otherwise the hold pattern 1111."""
        return self.edc.pop(cycle, 0xFFFF)


class DramModel(DramCore):
    """cocotb wrapper: reads the pins at each rising edge (the values of the cycle that just
    ended) and drives the read data right after it."""

    def __init__(self, dut, wl, cl, **kw):
        super().__init__(wl, cl, **kw)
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
            self.step(c, pins, wvalid, int(d.dq_wdata.value) if wvalid else 0,
                      int(d.dq_wdbi.value) if wvalid else 0xFFFF)
            valid, data, dbi = self.drive_for(self.edge)
            d.dq_rvalid.value = valid
            d.dq_rdata.value = data
            d.dq_rdbi.value = dbi
            d.edc.value = self.edc_for(self.edge)
