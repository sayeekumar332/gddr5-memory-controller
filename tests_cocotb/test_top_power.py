"""cocotb system tests for power-down and self-refresh in gddr5_ctrl_top / the Hynix wrapper.

Random host traffic with random power-down and self-refresh requests, real core and
refresh scheduler. The protocol is checked on the bus and on the device pins (the CKE#
pin shows the CKE# value of the previous cycle, the same as the command pins):

  * entry: CKE# rises with DESELECT (power-down) or with the SRE command (self-refresh);
    every bank is idle; no READ for tRDSRE and no WRITE for tWRSRE before it;
  * while CKE# is high nothing is issued;
  * CKE# stays high at least the dwell (tPD, or the self-refresh minimum) and, once low,
    at least tCKE before the next entry;
  * exit: CKE# falls with no command; after power-down the first command comes at least
    tXPN later; after self-refresh the first command is one REFRESH at least tXSNRW
    later and nothing follows for tRFC;
  * busy is high from the entry until the exit sequence is over;
  * refresh is never overdue (no error flag), power-down is left when a refresh is due,
    and every host request completes.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_cmd_enc import expected as pins_expected

RD = (4, 5, 12)
WR = (6, 7, 8, 9, 10, 11, 13)
REF, SRE = 17, 18
NAMES = {1: "NOP", 3: "ACT", 4: "RD", 5: "RDA", 6: "WOM", 7: "WOMA", 8: "WSM", 9: "WSMA",
         10: "WDM", 11: "WDMA", 12: "RDTR", 13: "WRTR", 14: "PRE", 15: "PREALL", 17: "REF",
         18: "SRE"}


def top_of(dut):
    try:
        return dut.u_top
    except AttributeError:
        return dut


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    for n in ("h_valid", "h_write", "h_addr", "hold", "abi_enable", "cke_n_in", "init_start",
              "pd_req", "sr_req", "train_done"):
        getattr(dut, n).value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_req, p_send=0.4, bias_sr=0.4):
    t = top_of(dut)
    g = lambda n: int(getattr(t, n).value)
    tcke, tcksre, tcksrx, tpd = g("PM_TCKE"), g("PM_TCKSRE"), g("PM_TCKSRX"), g("PM_TPD")
    txpn, txsnrw, trfc, trdsre, twrsre = (g("PM_TXPN"), g("PM_TXSNRW"), g("TRFC"),
                                           g("PM_TRDSRE"), g("PM_TWRSRE"))
    d_pd, d_sr = max(tpd, tcke), max(tcke, tcksre + tcksrx)
    w_xpn, w_xsr = max(txpn, tcke), max(txsnrw, tcke)
    abi_low, max_debt = g("ABI_MAX_LOW"), g("MAX_DEBT")
    addr_w = len(dut.h_addr)
    rng = random.Random(seed)
    due = g("PM_DUE_DEBT")

    pd = sr = 0
    pending = None
    accepted = done = 0
    prev_pins_cmd = None
    ck_prev = None
    last_rd = last_wr = -10**9
    entry_u = exit_u = -10**9
    mode = None                 # "PD" / "SR" while CKE# is high
    last_mode = None
    post = None                 # exit bookkeeping: (kind, exit cycle, ref cycle or None)
    stats = dict(pd=0, sr=0, sr_ref=0, pd_ended_by_refresh=0, requests=0)
    hist = []
    for now in range(cycles + 3000):
        sending = now < cycles
        if sending and rng.random() < p_req:
            r = rng.random()
            pd, sr = (0, 0) if r < 0.3 else ((0, 1) if r < 0.3 + bias_sr else (1, 0))
        if not sending:
            pd = sr = 0
        if pending is None and sending and rng.random() < p_send:
            pending = (rng.getrandbits(1), rng.getrandbits(addr_w))
        abi = rng.getrandbits(1)
        dut.pd_req.value = pd
        dut.sr_req.value = sr
        dut.abi_enable.value = abi
        dut.train_done.value = int(rng.random() < 0.3)
        dut.h_valid.value = int(pending is not None)
        if pending:
            dut.h_write.value, dut.h_addr.value = pending
        await Timer(1, unit="ns")

        valid, code = int(dut.cmd_valid.value), int(dut.cmd.value)
        bank, addr = int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        idle_all = int(dut.bank_idle.value) == 0xFFFF
        ck_pin = int(dut.cke_n.value)
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))
        if prev_pins_cmd is not None:
            assert pins == pins_expected(*prev_pins_cmd, abi_max_low=abi_low), f"cycle {now}: pins"
        prev_pins_cmd = (NAMES.get(code, "NOP") if valid else "DES", bank if valid else 0,
                         addr if valid else 0, abi)
        hist.append((valid, code, idle_all, int(dut.ref_debt.value), int(dut.busy.value), pd, sr))

        for f in ("err_bank", "err_timing", "err_enc", "err_refresh"):
            assert not int(getattr(dut, f).value), f"cycle {now}: {f}"
        assert hist[-1][3] <= max_debt

        # The pin shows CKE# of the cycle before: process cycle u = now - 1.
        u = now - 1
        if u >= 4:
            ck_u, ck_p = ck_pin, ck_prev
            v_u, c_u, idle_u, debt_u, busy_u, _, _ = hist[u]
            if ck_u and not ck_p:                              # entry
                assert not v_u or c_u == SRE, f"cycle {u}: entry with {NAMES.get(c_u, c_u)}"
                assert idle_u, f"cycle {u}: entry with a bank not idle"
                assert u - last_rd >= trdsre, f"cycle {u}: entry {u - last_rd} after a READ"
                assert u - last_wr >= twrsre, f"cycle {u}: entry {u - last_wr} after a WRITE"
                assert u - exit_u >= tcke, f"cycle {u}: CKE# low only {u - exit_u} cycles"
                mode = "SR" if v_u else "PD"
                entry_u = u
                stats["sr" if v_u else "pd"] += 1
                post = None
            elif ck_u and ck_p:
                assert not v_u, f"cycle {u}: command {NAMES.get(c_u, c_u)} while CKE# is high"
            elif not ck_u and ck_p:                            # exit
                assert not v_u, f"cycle {u}: command during exit"
                dwell = d_sr if mode == "SR" else d_pd
                assert u - entry_u >= dwell, f"cycle {u}: {mode} for {u - entry_u} < {dwell}"
                _, _, _, dbg, _, pd_d, sr_d = hist[u - 1]
                if mode == "PD" and pd_d and not sr_d:
                    assert dbg >= due, f"cycle {u}: power-down left with debt {dbg} < {due}"
                    stats["pd_ended_by_refresh"] += 1
                exit_u = u
                last_mode = mode
                post = [mode, u, None]
            elif post is not None and v_u:                     # first commands after exit
                kind, x, r = post
                if kind == "PD":
                    assert u >= x + w_xpn, f"cycle {u}: command {u - x} after power-down exit"
                    post = None
                elif r is None:
                    assert u >= x + w_xsr, f"cycle {u}: command {u - x} after self-refresh exit"
                    assert c_u == REF, f"cycle {u}: {NAMES.get(c_u, c_u)} before the exit REFRESH"
                    post[2] = u
                    stats["sr_ref"] += 1
                else:
                    assert u >= r + trfc, f"cycle {u}: command {u - r} after the exit REFRESH"
                    post = None
            if mode == "SR" and ck_u and u - entry_u >= 3:
                assert debt_u == 0, f"cycle {u}: refresh debt {debt_u} in self-refresh"
            if mode == "PD" and ck_u and ck_p and u - entry_u >= d_pd + 2:
                assert debt_u <= due, f"cycle {u}: power-down with debt {debt_u} > {due}"
            # busy covers CKE# high and the exit sequence
            if ck_u:
                assert busy_u, f"cycle {u}: busy low with CKE# high"
            elif exit_u >= 0 and last_mode is not None:
                end = exit_u + (w_xpn - 1 if last_mode == "PD" else w_xsr + trfc)
                if exit_u <= u <= end:
                    assert busy_u, f"cycle {u}: busy low {u - exit_u} cycles after the exit"
            if v_u and c_u in RD:
                last_rd = u
            if v_u and c_u in WR:
                last_wr = u
        ck_prev = ck_pin

        done += int(dut.req_done.value)
        if pending is not None and int(dut.h_ready.value):
            accepted += 1
            pending = None
        await FallingEdge(dut.clk)
    assert pending is None
    assert done == accepted, f"{done} of {accepted} requests completed"
    stats["requests"] = accepted
    return stats


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=12_400_000, timeout_unit="ns")
async def random_requests(dut):
    """Random pd_req / sr_req levels against random traffic."""
    await reset(dut)
    trefi = int(top_of(dut).TREFI.value)
    cycles = 30000 if trefi <= 100 else 120000
    st = await run(dut, cycles, seed=1, p_req=0.02 if trefi <= 100 else 0.0008)
    dut._log.info("stats: %s", st)
    assert st["pd"] >= 3 and st["sr"] >= 3 and st["sr_ref"] >= 3 and st["requests"] > 100


@cocotb.test(timeout_time=10_400_000, timeout_unit="ns")
async def mostly_power_down(dut):
    """Power-down requests dominate: it must end when a refresh is due, and re-enter."""
    await reset(dut)
    trefi = int(top_of(dut).TREFI.value)
    cycles = 20000 if trefi <= 100 else 100000
    st = await run(dut, cycles, seed=2, p_req=0.005 if trefi <= 100 else 0.0003, bias_sr=0.05)
    dut._log.info("stats: %s", st)
    assert st["pd"] >= 3 and st["pd_ended_by_refresh"] >= 1


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def wrapper_times(dut):
    """On the Hynix wrapper the power times equal the datasheet numbers (written out here)."""
    if not hasattr(dut, "TCK_PS"):
        return
    g = lambda n: int(getattr(dut, n).value)
    t = dut.u_top
    tck, v135 = g("TCK_PS"), g("VDD_135")
    grade = 6 if tck <= 700 else (5 if tck <= 900 else 4)
    tcke = {6: 16, 5: 13 if v135 else 12, 4: 10}[grade]
    tpd = {6: 16, 5: 12, 4: 11 if v135 else 10}[grade]
    txpn = {6: 17, 5: 13, 4: 10}[grade]
    rfc_ps = 120000 if v135 else 65000
    trfc = -(-rfc_ps // tck)
    wr = g("WR") or max(4, -(-(16000 if v135 else 12000) // tck))
    trp = -(-(16000 if v135 else 12000) // tck)
    tdal = wr + trp
    exp = dict(PM_TCKE=tcke, PM_TCKSRE=tcke, PM_TCKSRX=tcke, PM_TPD=tpd, PM_TXPN=txpn,
               PM_TXSNRW=trfc, PM_TRDSRE=g("CL") + 2,
               PM_TWRSRE=g("WL") + 2 + 1 + max(tdal, g("CRCWL") + 2))
    got = {k: int(getattr(t, k).value) for k in exp}
    assert got == exp, f"{got} != {exp}"


@cocotb.test(timeout_time=15_400_000, timeout_unit="ns")
async def long_self_refresh(dut):
    """Self-refresh for many refresh intervals: the debt must not build up."""
    await reset(dut)
    trefi = int(top_of(dut).TREFI.value)
    p_req = 1.0 / (12 * trefi)
    st = await run(dut, int(60 * 12 * trefi) if trefi <= 100 else 150000, seed=4, p_req=p_req,
                   bias_sr=0.9)
    dut._log.info("stats: %s", st)
    assert st["sr"] >= (2 if trefi <= 100 else 1)


@cocotb.test(timeout_time=6_400_000, timeout_unit="ns")
async def no_traffic(dut):
    """Without requests the module is the only thing that is busy."""
    await reset(dut)
    trefi = int(top_of(dut).TREFI.value)
    st = await run(dut, 20000 if trefi <= 100 else 60000, seed=5,
                   p_req=0.02 if trefi <= 100 else 0.001, p_send=0.0)
    dut._log.info("stats: %s", st)
    assert st["pd"] >= 2 and st["sr"] >= 2
