"""End-to-end cocotb tests for gddr5_ctrl_top (flat host address in, device pins out).

Checks, every cycle:

1. Mapping and order. The flat address is decoded in Python (written from the map
   definition, not from the RTL). The expected command sequence for each accepted
   host request comes from an open-row tracker, in host order.
2. Legality. Every issued command is legal for the bank and cross-bank reference
   models (absolute cycle numbers).
3. Pins. The encoder outputs one cycle later equal the encoder reference.
4. Flags. No error flag rises, `hold` silences the command bus, the FIFO level and
   `h_ready` agree with the number of requests accepted and completed, and every
   request completes.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_bank_fsm import BankModel
from test_cmd_enc import expected as pins_expected, expected_mask_cycle
from test_ctrl_core import BANK_PARAMS, KIND, NAME, plan
from test_timing import PARAM_NAMES as TIMING_PARAMS, TimingModel

def mask_class(mask, force_wsm=False):
    """Write command for a host mask (bit beat*4 + byte, 1 = inhibit), from the rules in
    docs/write-mask-design.md: no bit set -> WOM; byte pairs 0/1 and 2/3 equal in every beat ->
    WDM; otherwise WSM."""
    if mask == 0:
        return "WOM"
    equal = all(((mask >> (b * 4)) & 1) == ((mask >> (b * 4 + 1)) & 1) and
                ((mask >> (b * 4 + 2)) & 1) == ((mask >> (b * 4 + 3)) & 1) for b in range(8))
    return "WDM" if equal and not force_wsm else "WSM"


def mask_payloads(name, mask):
    """The 16-bit mask word of each mask cycle after a WDM / WSM (JESD212C.01 Tables 19 and 22):
    group 0 in bits 7:0, group 1 in bits 15:8, bit b = beat b."""
    def byte(n):
        return sum(((mask >> (b * 4 + n)) & 1) << b for b in range(8))
    if name.startswith("WDM"):
        return [byte(2) << 8 | byte(0)]
    return [byte(2) << 8 | byte(0), byte(3) << 8 | byte(1)]


def core_params(dut):
    """The module that carries the parameters: the wrapper's inner top, or the top itself."""
    try:
        return dut.u_top
    except AttributeError:
        return dut


def geometry(dut):
    p = core_params(dut)
    return int(p.DEV_ROW_W.value), int(p.DEV_COL_W.value)


def decode(mode, xor, addr, col_w):
    """Flat address -> (bank, row, col), from the map definition."""
    COL_W = col_w
    row = addr >> (COL_W + 4)
    low = addr & ((1 << (COL_W + 4)) - 1)
    if mode == 0:
        col, bank = low & ((1 << COL_W) - 1), low >> COL_W
    else:
        col = ((low >> 6) << 2) | (low & 3)
        b = (low >> 2) & 15                       # bank field as it sits in the address
        bank = ((b & 3) << 2) | (b >> 2)          # group from the low bits
    if xor:
        bank ^= row & 3
    return bank, row, col


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.h_valid.value = 0
    dut.h_write.value = 0
    dut.h_addr.value = 0
    dut.hold.value = 0
    dut.abi_enable.value = 0
    dut.cke_n_in.value = 0
    dut.init_start.value = 0
    dut.pd_req.value = 0
    dut.sr_req.value = 0
    dut.train_done.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run_traffic(dut, host_reqs, seed, p_send=0.7, p_hold_start=0.0, hold_len=8,
                      max_cycles=300000):
    rng = random.Random(seed)
    cp = core_params(dut)
    _, col_w = geometry(dut)
    mode, xor = int(cp.MAP_MODE.value), int(cp.MAP_XOR.value)
    depth = int(cp.FIFO_DEPTH.value)
    abi_low = int(cp.ABI_MAX_LOW.value)
    ap_mode = int(cp.AUTO_PRECHARGE.value) != 0
    bank_p = {k: int(getattr(cp, k).value) for k in BANK_PARAMS}
    timing_p = {k: int(getattr(cp, k).value) for k in TIMING_PARAMS}
    bmodels = [BankModel(bank_p) for _ in range(16)]
    tmodel = TimingModel(timing_p)

    wmask_en = int(getattr(cp, "WMASK_EN").value) if hasattr(cp, "WMASK_EN") else 0
    force_wsm = int(cp.MASK_FORCE_WSM.value) != 0 if wmask_en else False
    expected_mask = []          # parallel to expected_cmds: the host mask of a column write, else None
    mask_left = []              # payloads of the mask cycles still to come
    open_rows, expected_cmds = {}, []
    seen = done = accepted = hold_left = next_req = 0
    pending = None
    prev = None
    stats = {"full_cycles": 0, "max_level": 0, "held_with_work": 0, "ACT": 0, "PRE": 0}

    await FallingEdge(dut.clk)
    for now in range(max_cycles):
        if hold_left > 0:
            hold_left -= 1
            hold = 1
        elif rng.random() < p_hold_start:
            hold_left = rng.randint(1, hold_len)
            hold = 1
        else:
            hold = 0
        if pending is None and next_req < len(host_reqs) and rng.random() < p_send:
            pending = host_reqs[next_req]
        abi = rng.getrandbits(1)
        dut.hold.value = hold
        dut.abi_enable.value = abi
        dut.h_valid.value = int(pending is not None)
        if pending is not None:
            dut.h_write.value = int(pending[0])
            dut.h_addr.value = pending[1]
            if wmask_en:
                dut.h_wmask.value = pending[2] if len(pending) > 2 else 0
        await Timer(1, unit="ns")

        valid = int(dut.cmd_valid.value)
        code, bank, addr = int(dut.cmd.value), int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        ready = int(dut.h_ready.value)
        level = int(dut.fifo_level.value)
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))

        if prev is not None:
            if prev[0] == "MASK":
                exp = expected_mask_cycle(prev[1], prev[2], abi_max_low=abi_low)
            else:
                exp = pins_expected(*prev, abi_max_low=abi_low)
            assert pins == exp, f"cycle {now}: pins {pins} != {exp} for {prev}"
        mbusy = int(dut.mask_busy.value) if wmask_en else 0
        if mbusy:
            assert mask_left, f"cycle {now}: mask_busy with no mask pending"
            assert not valid, f"cycle {now}: command issued in a mask cycle"
        for f in ("err_bank", "err_timing", "err_enc"):
            assert not int(getattr(dut, f).value), f"cycle {now}: {f}"
        assert 0 <= level <= depth, f"cycle {now}: level {level}"
        assert ready == int(level < depth), f"cycle {now}: h_ready {ready} at level {level}"
        assert level <= accepted - done, f"cycle {now}: level {level} > queued {accepted - done}"
        if accepted > done:
            assert int(dut.busy.value), f"cycle {now}: busy low with {accepted - done} requests queued"
        stats["full_cycles"] += level == depth
        stats["max_level"] = max(stats["max_level"], level)
        if hold and valid:
            raise AssertionError(f"cycle {now}: command issued during hold")
        if hold and int(dut.busy.value):
            stats["held_with_work"] += 1

        kind = None
        if valid:
            name = NAME[code]
            assert name in KIND, f"cycle {now}: unexpected {name}"
            kind, ap = KIND[name]
            assert seen < len(expected_cmds), f"cycle {now}: {name} with no request"
            assert (name, bank, addr) == expected_cmds[seen], (
                f"cycle {now}: issued {(name, bank, addr)}, expected {expected_cmds[seen]}")
            assert not mask_left, f"cycle {now}: {name} before the mask cycles ended"
            if name[:3] in ("WSM", "WDM"):
                mask_left = mask_payloads(name, expected_mask[seen])
            seen += 1
            key = name if name in ("ACT", "PRE") else "col"
            stats[key] = stats.get(key, 0) + 1
            tvec = tmodel.vectors(now)
            assert bmodels[bank].flags(now)["can_" + kind], f"cycle {now}: {name} bank-illegal"
            ok = {"act": tvec[0][bank], "rd": tvec[1][bank], "wr": tvec[2][bank],
                  "pre": tvec[3]}[kind]
            assert ok, f"cycle {now}: {name} violates a cross-bank spacing"
            if kind in ("rd", "wr"):
                done += 1
        else:
            tvec = tmodel.vectors(now)
            ap = 0
        for b in range(16):
            if valid and b == bank:
                bmodels[b].step(now, kind, ap, addr)
            else:
                bmodels[b].step(now, None, 0, 0)
        tmodel.step(now, kind, bank, tvec)
        if mbusy:
            prev = ("MASK", mask_left.pop(0), abi)
            stats["mask_cycles"] = stats.get("mask_cycles", 0) + 1
        else:
            prev = (NAME[code] if valid else "DES", bank if valid else 0, addr if valid else 0, abi)

        if pending is not None and ready:
            b, r, c = decode(mode, xor, pending[1], col_w)
            seq = plan((pending[0], b, r, c), open_rows, ap_mode)
            msk = pending[2] if (wmask_en and len(pending) > 2 and pending[0]) else None
            if msk:
                cls = mask_class(msk, force_wsm)
                if cls != "WOM":
                    n, bk, cl = seq[-1]
                    seq[-1] = (cls + n[3:], bk, cl)     # WOM -> WSM/WDM, WOMA -> WSMA/WDMA
            expected_cmds.extend(seq)
            expected_mask.extend([None] * (len(seq) - 1) + [msk])
            accepted += 1
            next_req += 1
            pending = None

        if next_req == len(host_reqs) and pending is None and done == len(host_reqs) \
                and seen == len(expected_cmds) and not int(dut.busy.value) and not mask_left:
            break
        await FallingEdge(dut.clk)
    else:
        raise AssertionError(f"timeout: {done} of {len(host_reqs)} requests complete")

    assert done == len(host_reqs)
    return stats


def addrs(rng, n, row_w, col_w, rows=4):
    """Random addresses concentrated on a few rows so that hits and misses both occur."""
    ROW_W, COL_W = row_w, col_w
    base_rows = [rng.randrange(1 << ROW_W) for _ in range(rows)]
    out = []
    for _ in range(n):
        row = rng.choice(base_rows)
        low = rng.randrange(1 << (COL_W + 4))
        out.append((rng.getrandbits(1), (row << (COL_W + 4)) | low))
    return out


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=3_200_000, timeout_unit="ns")
async def linear_stream(dut):
    """Sequential addresses, reads then writes."""
    await start(dut)
    reqs = [(0, a) for a in range(300)] + [(1, 5000 + a) for a in range(300)]
    stats = await run_traffic(dut, reqs, seed=1, p_send=1.0)
    dut._log.info("stats: %s", stats)


@cocotb.test(timeout_time=4_800_000, timeout_unit="ns")
async def random_addresses(dut):
    """Random flat addresses over a few rows, with hold bursts."""
    await start(dut)
    rng = random.Random(2)
    stats = await run_traffic(dut, addrs(rng, 1500, *geometry(dut)), seed=2, p_send=0.8, p_hold_start=0.02)
    dut._log.info("stats: %s", stats)
    assert stats["held_with_work"] > 50
    assert stats["full_cycles"] > 50 or int(core_params(dut).FIFO_DEPTH.value) > 16


@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def burst_then_idle(dut):
    """Fill the FIFO with a burst, then let it drain."""
    await start(dut)
    rng = random.Random(3)
    stats = await run_traffic(dut, addrs(rng, 200, *geometry(dut)), seed=3, p_send=1.0)
    assert stats["max_level"] == int(core_params(dut).FIFO_DEPTH.value)


@cocotb.test(timeout_time=10_500_000, timeout_unit="ns")
async def sparse(dut):
    """Few requests with long gaps."""
    await start(dut)
    rng = random.Random(4)
    cp = core_params(dut)
    # A row miss costs about tRAS + tRP + tRCD cycles; keep arrivals well apart from that.
    service = sum(int(getattr(cp, k).value) for k in ("TRAS", "TRP", "TRCDRD"))
    p_send = min(0.01, 0.1 / service)
    stats = await run_traffic(dut, addrs(rng, 120, *geometry(dut), rows=16), seed=4,
                              p_send=p_send, max_cycles=2000000)
    assert stats["max_level"] <= 2


def masked_requests(rng, n, row_w, col_w):
    """Host requests (write, addr, mask): writes with no mask, a pair-equal mask (WDM), an all-ones
    mask, a one-bit mask and a random mask, mixed with reads."""
    out = []
    for write, addr in addrs(rng, n, row_w, col_w, rows=3):
        mask = 0
        if write:
            kind = rng.randrange(6)
            if kind == 1:                       # byte pairs equal in every beat -> WDM
                mask = 0
                for b in range(8):
                    mask |= (rng.getrandbits(1) * 0x3 | rng.getrandbits(1) * 0xC) << (b * 4)
            elif kind == 2:
                mask = 0xFFFFFFFF
            elif kind == 3:
                mask = 1 << rng.randrange(32)
            elif kind == 4:
                mask = rng.getrandbits(32)
            elif kind == 5:                     # pairs equal except in one beat -> WSM
                mask = 0x33333333 ^ (1 << (rng.randrange(8) * 4 + rng.randrange(4)))
        out.append((write, addr, mask))
    return out


@cocotb.test(timeout_time=800_000, timeout_unit="ns")
async def masked_writes(dut):
    """Writes with masks: WOM / WDM / WSM chosen by the mask, mask cycles on the pins, nothing issued meanwhile."""
    await start(dut)
    if not int(core_params(dut).WMASK_EN.value):
        dut._log.info("WMASK_EN = 0: nothing to check")
        return
    rng = random.Random(21)
    stats = await run_traffic(dut, masked_requests(rng, 400, *geometry(dut)), seed=21, p_send=1.0)
    assert stats["mask_cycles"] > 50, stats
    dut._log.info("stats: %s", stats)


@cocotb.test(timeout_time=700_000, timeout_unit="ns")
async def masked_writes_hold(dut):
    """The same with random gaps and hold bursts."""
    await start(dut)
    if not int(core_params(dut).WMASK_EN.value):
        dut._log.info("WMASK_EN = 0: nothing to check")
        return
    rng = random.Random(22)
    stats = await run_traffic(dut, masked_requests(rng, 300, *geometry(dut)), seed=22,
                              p_send=0.6, p_hold_start=0.03)
    assert stats["mask_cycles"] > 30, stats
