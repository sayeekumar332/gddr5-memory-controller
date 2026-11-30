"""cocotb tests for gddr5_ctrl_core with REFRESH_EN=1.

Three reference models run beside the RTL, all written from absolute cycle numbers:
the bank model (test_bank_fsm), the cross-bank model (test_timing) and the refresh
model (test_refresh). Every cycle is predicted from them:

  * hold high              -> no command at all
  * a refresh is due       -> the core issues exactly that REFPB (refresh has priority)
  * urgent, no bank ready  -> if the bank can be precharged, that PRE; else nothing
  * urgent otherwise       -> the scheduler is held, so no command
  * otherwise              -> a scheduler command, which must be the next step of the
                              oldest unfinished request for the bank state at that
                              moment, and legal for the bank, the cross-bank spacing
                              and the ACTIVE/REFPB spacing.

Also checked: the encoder pins one cycle later, the refresh debt every cycle, the
error flags, and that every request completes in order.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_bank_fsm import BankModel
from test_cmd_enc import expected as pins_expected
from test_ctrl_core import BANK_PARAMS, KIND, NAME
from test_refresh import RefreshModel, NAMES as REF_NAMES
from test_timing import PARAM_NAMES as TIMING_PARAMS, TimingModel


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.req_valid.value = 0
    dut.req_write.value = 0
    dut.req_bank.value = 0
    dut.req_row.value = 0
    dut.req_col.value = 0
    dut.hold.value = 0
    dut.abi_enable.value = 0
    dut.cke_n_in.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, requests, seed, p_send=0.5, p_hold_start=0.0, hold_len=6,
              min_cycles=0, max_cycles=200000):
    rng = random.Random(seed)
    ap_mode = int(dut.AUTO_PRECHARGE.value) != 0
    bank_p = {k: int(getattr(dut, k).value) for k in BANK_PARAMS}
    timing_p = {k: int(getattr(dut, k).value) for k in TIMING_PARAMS}
    ref_p = {k: int(getattr(dut, k).value) for k in REF_NAMES}
    trrdl, trrefd = timing_p["TRRDL"], ref_p["TRREFD"]
    bm = [BankModel(bank_p) for _ in range(16)]
    tm = TimingModel(timing_p)
    rm = RefreshModel(ref_p)

    accepted, done = [], 0
    next_req, hold_left, pending, prev = 0, 0, None, None
    last_act = last_refpb = -10**9
    st = dict(refpb=0, ref_pre=0, stall=0, sets=0, overdue=0, order_ok=True, max_debt=0)
    refpb_in_set = []

    # cycle 0 begins at the falling edge where start() released reset
    for now in range(max_cycles):
        if hold_left > 0:
            hold_left -= 1
            hold = 1
        elif rng.random() < p_hold_start:
            hold_left = rng.randint(1, hold_len)
            hold = 1
        else:
            hold = 0
        if pending is None and next_req < len(requests) and rng.random() < p_send:
            pending = requests[next_req]
        abi = rng.getrandbits(1)
        dut.hold.value = hold
        dut.abi_enable.value = abi
        dut.req_valid.value = int(pending is not None)
        if pending is not None:
            dut.req_write.value = int(pending[0])
            dut.req_bank.value = pending[1]
            dut.req_row.value = pending[2]
            dut.req_col.value = pending[3]
        await Timer(1, unit="ns")

        valid = int(dut.cmd_valid.value)
        code, bank, addr = int(dut.cmd.value), int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        ready = int(dut.req_ready.value)
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))
        name = NAME[code] if valid else None

        if prev is not None:
            assert pins == pins_expected(*prev), f"cycle {now}: pins {pins} for {prev}"
        for f in ("err_bank", "err_timing", "err_enc"):
            assert not int(getattr(dut, f).value), f"cycle {now}: {f}"

        F = [m.flags(now) for m in bm]
        tvec = tm.vectors(now)
        can_mask = sum(int(F[i]["can_refpb"]) << i for i in range(16))
        a2r_ok = now >= last_act + max(trrdl, 1)
        r2a_ok = now >= last_refpb + max(trrefd, 1)
        rx = rm.outputs(can_mask, a2r_ok)

        assert int(dut.ref_debt.value) == rx["debt"], \
            f"cycle {now}: ref_debt {int(dut.ref_debt.value)} != model {rx['debt']}"
        assert int(dut.err_refresh.value) == (rx["err_overdue"] | rx["err_ack"]), f"cycle {now}: err_refresh"
        st["max_debt"] = max(st["max_debt"], rx["debt"])

        kind, ap = None, 0
        is_refresh = False
        rb = rx["bank"]
        if hold:
            assert not valid, f"cycle {now}: command during hold"
        elif rx["valid"]:
            assert valid and name == "REFPB" and bank == rb and addr == 0, \
                f"cycle {now}: refresh due for bank {rb}, saw {(name, bank, addr)}"
            kind, is_refresh = "refpb", True
            st["refpb"] += 1
            refpb_in_set.append(bank)
            if len(refpb_in_set) == 16:
                assert sorted(refpb_in_set) == list(range(16)), f"cycle {now}: set {refpb_in_set}"
                st["sets"] += 1
                refpb_in_set = []
        elif rx["need_pre"] and F[rb]["can_pre"] and tvec[3]:
            assert valid and name == "PRE" and bank == rb and addr == 0, \
                f"cycle {now}: urgent precharge of bank {rb} expected, saw {(name, bank, addr)}"
            kind, is_refresh = "pre", True
            st["ref_pre"] += 1
        elif rx["urgent"]:
            assert not valid, f"cycle {now}: scheduler not held while urgent ({name})"
            st["stall"] += 1
        elif valid:
            # a scheduler command: next step of the oldest unfinished request
            assert name in KIND, f"cycle {now}: unexpected {name}"
            kind, ap = KIND[name]
            assert done < len(accepted), f"cycle {now}: {name} with no request"
            w, rb_, rrow, rcol = accepted[done]
            assert bank == rb_, f"cycle {now}: {name} to bank {bank}, head request is bank {rb_}"
            m = bm[rb_]
            if m.row_valid and m.open_row == rrow:
                want = (("WOMA" if ap_mode else "WOM") if w else ("RDA" if ap_mode else "RD"), rcol)
            elif m.row_valid:
                want = ("PRE", 0)
            else:
                want = ("ACT", rrow)
            assert (name, addr) == want, f"cycle {now}: issued {(name, addr)}, state needs {want}"
            assert F[bank]["can_" + kind], f"cycle {now}: {name} bank-illegal"
            ok = {"act": tvec[0][bank], "rd": tvec[1][bank], "wr": tvec[2][bank], "pre": tvec[3]}[kind]
            assert ok, f"cycle {now}: {name} violates a cross-bank spacing"
            if kind == "act":
                assert r2a_ok, f"cycle {now}: ACT within tRREFD of a REFPB"
            if kind in ("rd", "wr"):
                done += 1
        else:
            pass  # idle cycle

        if valid and kind == "act":
            last_act = now
        if kind == "refpb":
            last_refpb = now

        for b in range(16):
            if valid and b == bank:
                bm[b].step(now, kind, ap, addr)
            else:
                bm[b].step(now, None, 0, 0)
        tm.step(now, kind if kind in ("act", "rd", "wr", "pre") else None, bank, tvec)
        rm.step(can_mask, a2r_ok, int(kind == "refpb"), 0)
        prev = (name if valid else "DES", bank if valid else 0, addr if valid else 0, abi)

        if pending is not None and ready:
            accepted.append(pending)
            pending = None
            next_req += 1
        if (next_req == len(requests) and pending is None and done == len(requests)
                and not int(dut.busy.value) and now >= min_cycles):
            break
        await FallingEdge(dut.clk)
    else:
        raise AssertionError(f"timeout: {done} of {len(requests)} requests done")

    assert done == len(requests)
    st["overdue"] = int(rm.err_overdue)
    return st


def reqs(rng, n, banks=range(16), rows=(0x0010, 0x0011, 0x2000, 0x3FFF)):
    return [(rng.getrandbits(1), rng.choice(list(banks)), rng.choice(rows), rng.randrange(128))
            for _ in range(n)]


@cocotb.test()
async def refresh_only(dut):
    """No traffic: banks are refreshed in order, set after set, with no precharge."""
    await start(dut)
    st = await run(dut, [], seed=1, min_cycles=2500)
    dut._log.info("stats: %s", st)
    assert st["sets"] >= 2 and st["ref_pre"] == 0 and st["overdue"] == 0


@cocotb.test()
async def with_traffic(dut):
    """Random requests while refreshing: priority, spacing and policy all hold."""
    await start(dut)
    rng = random.Random(2)
    st = await run(dut, reqs(rng, 700), seed=2, p_send=0.4, min_cycles=2000)
    dut._log.info("stats: %s", st)
    assert st["refpb"] > 30 and st["sets"] >= 1


@cocotb.test()
async def open_rows_force_precharge(dut):
    """Row-hit traffic keeps banks open, so urgent refreshes must precharge them."""
    await start(dut)
    rng = random.Random(3)
    r = [(rng.getrandbits(1), rng.randrange(16), 0x0042, rng.randrange(128)) for _ in range(900)]
    st = await run(dut, r, seed=3, p_send=0.9, min_cycles=1500)
    dut._log.info("stats: %s", st)
    if int(dut.AUTO_PRECHARGE.value) == 0:
        assert st["ref_pre"] > 5
    if int(dut.AUTO_PRECHARGE.value) == 0:
        assert st["stall"] > 5       # with auto-precharge the banks close themselves


@cocotb.test()
async def host_holds(dut):
    """The host owns the bus in bursts: no command during hold, debt tracks the model."""
    await start(dut)
    rng = random.Random(4)
    st = await run(dut, reqs(rng, 400), seed=4, p_send=0.5, p_hold_start=0.08, hold_len=12,
                   min_cycles=1500)
    dut._log.info("stats: %s", st)
    assert st["refpb"] > 10
