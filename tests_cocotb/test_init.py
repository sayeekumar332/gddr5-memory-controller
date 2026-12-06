"""cocotb tests for gddr5_init against a schedule model.

The model computes, from the parameters, the cycle of every step of the power-up
sequence (datasheet section 1.1) as a formula, then derives every output for every
cycle: RESET#, CKE#, the command on the bus (NOP included), busy and done. The RTL is a
state machine with counters; the two are compared in every cycle.

"Cycle n" is the state after n clock edges since reset was released; start high in
cycle k is seen by the edge that ends cycle k.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

NOP, MRS, PREALL, REF = 1, 2, 15, 17

NAMES = ("T_RESET", "T_ATS", "T_ATH", "T_PWR", "CKE_AT_RESET", "NOP_COUNT", "TRP", "TMRD",
         "WCK_WAIT", "TRFC", "N_MRS", "N_MRS_A")


def spacing(n):
    """A spacing of N cycles: next command N cycles later; 0 and 1 both mean the next cycle."""
    return max(n, 1)


class InitModel:
    def __init__(self, p, banks, ops):
        self.p, self.banks, self.ops = p, banks, ops

    def schedule(self, s):
        """Cycle numbers for a start in cycle s."""
        p = self.p
        a = s + p["T_RESET"] + 1                       # first cycle of the CKE# setup
        ath = a + p["T_ATS"]                           # RESET# rises
        pwr = ath + p["T_ATH"]                         # CKE# falls
        last_pwr = max(a + p["T_PWR"] - 1, pwr)
        nop0 = last_pwr + 1
        pre = nop0 + spacing(p["NOP_COUNT"])
        events = {pre: (PREALL, 0, 0)}
        t = pre + spacing(p["TRP"] + (p["WCK_WAIT"] if p["N_MRS_A"] == 0 else 0))
        for i in range(p["N_MRS"]):
            events[t] = (MRS, self.banks[i], self.ops[i])
            t += spacing(p["TMRD"] + (p["WCK_WAIT"] if i + 1 == p["N_MRS_A"] else 0))
        for _ in range(2):
            events[t] = (REF, 0, 0)
            t += spacing(p["TRFC"])
        return dict(start=s, a=a, ath=ath, pwr=pwr, events=events, done=t)

    def outputs(self, c, sch):
        p = self.p
        if c <= sch["start"]:                          # idle, before start has been seen
            return dict(reset_n=0, cke=p["CKE_AT_RESET"], valid=1, cmd=NOP, bank=0, addr=0,
                        busy=0, done=0)
        ev = sch["events"].get(c)
        if c >= sch["done"]:
            return dict(reset_n=1, cke=0, valid=0, cmd=NOP, bank=0, addr=0, busy=0, done=1)
        cmd, bank, addr = ev if ev else (NOP, 0, 0)
        return dict(reset_n=int(c >= sch["ath"]),
                    cke=p["CKE_AT_RESET"] if c < sch["pwr"] else 0,
                    valid=1, cmd=cmd, bank=bank, addr=addr, busy=1, done=0)


async def start_dut(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.start.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


def read_params(dut):
    p = {k: int(getattr(dut, k).value) for k in NAMES}
    banks_v, ops_v = int(dut.MRS_BANKS.value), int(dut.MRS_OPS.value)
    banks = [(banks_v >> (4 * i)) & 0xF for i in range(16)]
    ops = [(ops_v >> (12 * i)) & 0xFFF for i in range(16)]
    return p, banks, ops


async def run(dut, start_cycle, extra=20, restart_at=None, hold_start=1):
    p, banks, ops = read_params(dut)
    model = InitModel(p, banks, ops)
    sch = model.schedule(start_cycle)
    total = sch["done"] + extra
    for c in range(total):
        # start is high for `hold_start` cycles beginning at start_cycle
        dut.start.value = int(start_cycle <= c < start_cycle + hold_start)
        if restart_at is not None and c == restart_at:
            dut.start.value = 1                     # a second start must be ignored
        await Timer(1, unit="ns")
        exp = model.outputs(c, sch)
        got = dict(reset_n=int(dut.reset_dev_n.value), cke=int(dut.cke_n.value),
                   valid=int(dut.cmd_valid.value), cmd=int(dut.cmd.value),
                   bank=int(dut.cmd_bank.value), addr=int(dut.cmd_addr.value),
                   busy=int(dut.busy.value), done=int(dut.done.value))
        # the bank and address fields matter only when a command that uses them is issued
        if exp["cmd"] != MRS or not exp["valid"]:
            got["bank"], exp["bank"] = 0, 0
            got["addr"], exp["addr"] = 0, 0
        assert got == exp, f"cycle {c}: DUT {got} != model {exp}"
        await FallingEdge(dut.clk)
    return sch


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def start_immediately(dut):
    """Start in cycle 2, as in the directed testbench."""
    await start_dut(dut)
    await run(dut, 2)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def start_late(dut):
    """The sequencer sits in idle (NOP, RESET# low) until start."""
    await start_dut(dut)
    await run(dut, 37)


@cocotb.test(timeout_time=100_000, timeout_unit="ns")
async def start_held_and_repeated(dut):
    """A long start pulse and a second start during the sequence change nothing."""
    await start_dut(dut)
    sch = await run(dut, 3, hold_start=5, restart_at=40)
    dut._log.info("done in cycle %d", sch["done"])
