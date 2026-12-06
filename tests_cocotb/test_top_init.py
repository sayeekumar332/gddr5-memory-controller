"""cocotb tests for the power-up sequence inside gddr5_ctrl_top and the Hynix wrapper.

The init schedule model of test_init predicts, from the parameters, every cycle of the
sequence. Here it is compared with what leaves the top level:

  * RESET# (reset_dev_n), init_done and the command on the bus (NOP included) match the
    model in every cycle, and busy is high while the sequence runs;
  * the device pins one cycle later equal the encoder reference, and CKE# follows the
    sequencer until it is done and the host input afterwards;
  * requests sent before the sequence is done are accepted into the FIFO but nothing of
    theirs reaches the bus before init_done;
  * refresh is paused during the sequence: no error flag, refresh debt zero; afterwards
    refresh runs (REFRESH commands appear) and the requests complete.
"""

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from test_cmd_enc import expected as pins_expected
from test_init import InitModel, NOP, MRS, PREALL, REF

NAME = {1: "NOP", 2: "MRS", 3: "ACT", 4: "RD", 5: "RDA", 6: "WOM", 7: "WOMA", 8: "WSM",
        9: "WSMA", 10: "WDM", 11: "WDMA", 14: "PRE", 15: "PREALL", 17: "REF"}


def top_of(dut):
    try:
        return dut.u_top
    except AttributeError:
        return dut


def init_params(dut):
    t = top_of(dut)
    g = lambda n: int(getattr(t, n).value)
    p = dict(T_RESET=g("INIT_T_RESET"), T_ATS=g("INIT_T_ATS"), T_ATH=g("INIT_T_ATH"),
             T_PWR=g("INIT_T_PWR"), CKE_AT_RESET=g("INIT_CKE_AT_RESET"),
             NOP_COUNT=g("INIT_NOP_COUNT"), TRP=g("TRP"), TMRD=g("INIT_TMRD"),
             WCK_WAIT=g("INIT_WCK_WAIT"), TRFC=g("TRFC"), N_MRS=g("INIT_N_MRS"),
             N_MRS_A=g("INIT_N_MRS_A"))
    bv, ov = g("INIT_MRS_BANKS"), g("INIT_MRS_OPS")
    banks = [(bv >> (4 * i)) & 0xF for i in range(16)]
    ops = [(ov >> (12 * i)) & 0xFFF for i in range(16)]
    return p, banks, ops, g("ABI_MAX_LOW")


async def reset(dut):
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


async def sequence(dut, start_cycle, n_req, after=400):
    p, banks, ops, abi_low = init_params(dut)
    model = InitModel(p, banks, ops)
    sch = model.schedule(start_cycle)
    sent = done_reqs = 0
    refs_after = 0
    prev = None
    prev_cke = None
    for c in range(sch["done"] + after):
        dut.init_start.value = int(c == start_cycle)
        # hold pulses: they must not disturb the sequence, and silence the scheduler after it
        hold = int(c % 7 in (3, 4)) if c < sch["done"] else int(sch["done"] + 5 <= c < sch["done"] + 15)
        dut.hold.value = hold
        # a request every other cycle, from the start of the run
        send = sent < n_req and c % 2 == 0
        dut.h_valid.value = int(send)
        dut.h_write.value = sent & 1
        dut.h_addr.value = (sent * 0x2A5) & ((1 << len(dut.h_addr)) - 1)
        await Timer(1, unit="ns")
        exp = model.outputs(c, sch)
        valid, code = int(dut.cmd_valid.value), int(dut.cmd.value)
        bank, addr = int(dut.cmd_bank.value), int(dut.cmd_addr.value)
        in_init = c < sch["done"]
        assert int(dut.reset_dev_n.value) == exp["reset_n"], f"cycle {c}: reset_dev_n"
        assert int(dut.init_done.value) == exp["done"], f"cycle {c}: init_done"
        assert int(dut.err_refresh.value) == 0, f"cycle {c}: err_refresh"
        for f in ("err_bank", "err_timing", "err_enc"):
            assert not int(getattr(dut, f).value), f"cycle {c}: {f}"
        if in_init:
            assert (valid, code) == (exp["valid"], exp["cmd"]), f"cycle {c}: bus {valid},{code}"
            if code == MRS:
                assert (bank, addr) == (exp["bank"], exp["addr"]), f"cycle {c}: MRS fields"
            if c > start_cycle:
                assert int(dut.busy.value), f"cycle {c}: busy low during the sequence"
            assert int(dut.ref_debt.value) == 0, f"cycle {c}: refresh debt during init"
            assert int(dut.req_done.value) == 0, f"cycle {c}: request done during init"
        else:
            if hold:
                assert not valid, f"cycle {c}: command issued during hold"
            if valid and code == REF:
                refs_after += 1
        # device pins: one cycle after the command
        pins = (int(dut.cs_n.value), int(dut.ras_n.value), int(dut.cas_n.value),
                int(dut.we_n.value), int(dut.addr_ph1.value), int(dut.addr_ph2.value),
                int(dut.abi_n_ph1.value), int(dut.abi_n_ph2.value))
        if prev is not None:
            assert pins == pins_expected(*prev, abi_max_low=abi_low), f"cycle {c}: pins"
            assert int(dut.cke_n.value) == prev_cke, f"cycle {c}: cke_n pin"
        prev = (NAME[code] if valid else "DES", bank if valid else 0, addr if valid else 0, 0)
        prev_cke = exp["cke"] if in_init else 0       # the host input cke_n_in is 0
        done_reqs += int(dut.req_done.value)
        if send and int(dut.h_ready.value):
            sent += 1
        await FallingEdge(dut.clk)
    assert sent == n_req, f"only {sent} of {n_req} requests accepted"
    assert done_reqs == n_req, f"{done_reqs} of {n_req} requests completed"
    assert refs_after >= 1, "no REFRESH after the sequence"
    return sch


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=900_000, timeout_unit="ns")
async def requests_during_init(dut):
    """Requests queue while the sequence runs; none reaches the bus before init_done."""
    await reset(dut)
    sch = await sequence(dut, 4, n_req=6)
    dut._log.info("init done in cycle %d", sch["done"])


@cocotb.test(timeout_time=900_000, timeout_unit="ns")
async def no_requests(dut):
    """With nothing queued, busy is high exactly while the sequence runs."""
    await reset(dut)
    await sequence(dut, 5, n_req=0)


@cocotb.test(timeout_time=900_000, timeout_unit="ns")
async def late_start(dut):
    """Start well after reset: the idle bus is NOP, refresh stays paused."""
    await reset(dut)
    await sequence(dut, 60, n_req=3)
