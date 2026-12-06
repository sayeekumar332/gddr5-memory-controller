"""System test of all-bank refresh in gddr5_ctrl_core and the H5GQ2H24AFR wrapper.

Random requests (and random external hold bursts) run while an independent monitor
watches the command stream. The monitor keeps absolute timestamps per bank and checks:
  - ACTIVE: bank closed, tRP since its precharge, tRC since its last ACTIVE;
  - READ/WRITE: bank open, tRCD since ACTIVE;
  - PRECHARGE and PRECHARGE ALL: tRAS since ACTIVE, tRTP / write recovery since the last
    column command, and PRECHARGE ALL only with some bank open;
  - REFRESH: every bank closed, tRP since each precharge, tRC since each ACTIVE;
  - tPPD between any two PRECHARGE / PRECHARGE ALL commands;
  - while refresh is urgent, the scheduler issues no ACTIVE, column or single-bank
    PRECHARGE command (only PRECHARGE ALL and REFRESH);
  - PRECHARGE ALL only when a refresh is owed, and either refresh is urgent or the
    scheduler has no request (the policy of the core);
  - when a refresh is owed and nothing is waiting, the refresh is issued within a bound;
  - no command at all within tRFC after a REFRESH;
  - no command while the external hold is high;
  - at most eight refreshes owed at any time (the 9 x tREFI rule), and ref_debt equals
    the number owed.
The DUT's own error flags must stay low and every accepted request must complete.
With auto-precharge the monitor uses lower bounds for when a bank has closed.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

ACT, RD, RDA, WOM, WOMA, PRE, PREALL, REF = 3, 4, 5, 6, 7, 14, 15, 17
NEVER = -10**9


def core_of(dut):
    return dut if hasattr(dut, "TREFI") else dut.u_top.u_core


def uses_preall(dut):
    """With auto-precharge the banks close themselves, so PRECHARGE ALL is not needed."""
    return int(core_of(dut).AUTO_PRECHARGE.value) == 0


class Monitor:
    def __init__(self, p):
        self.p = p
        self.open = [False] * 16
        self.t_act = [NEVER] * 16
        self.t_col = [NEVER] * 16        # earliest PRECHARGE allowed by column commands
        self.t_pre = [NEVER] * 16        # when the bank's precharge started (or a lower bound)
        self.last_ref = NEVER
        self.last_pre_cmd = NEVER
        self.refs = 0
        self.preall = 0
        self.refs_with_work = 0

    def _need_closed(self, now, b, what):
        assert not self.open[b], f"cycle {now}: {what} with bank {b} open"
        assert now >= self.t_pre[b] + self.p["TRP"], f"cycle {now}: {what} within tRP of bank {b}"

    def _pre_ok(self, now, b, what):
        assert now >= self.t_act[b] + self.p["TRAS"], f"cycle {now}: {what} bank {b} within tRAS"
        assert now >= self.t_col[b], f"cycle {now}: {what} bank {b} before column recovery"

    def command(self, now, cmd, bank, busy, debt=0):
        p = self.p
        if cmd in (ACT, RD, RDA, WOM, WOMA, PRE):
            assert debt < p["URGENT_DEBT"], f"cycle {now}: scheduler command {cmd} while refresh is urgent"
        if cmd in (PRE, PREALL):
            assert now >= self.last_pre_cmd + max(p["TPPD"], 1), f"cycle {now}: precharge within tPPD"
            self.last_pre_cmd = now
        assert now >= self.last_ref + max(p["TRFC"], 1) or cmd == 0, \
            f"cycle {now}: command {cmd} within tRFC of a REFRESH"
        if cmd == ACT:
            self._need_closed(now, bank, "ACTIVE")
            assert now >= self.t_act[bank] + p["TRC"], f"cycle {now}: ACTIVE bank {bank} within tRC"
            self.open[bank] = True
            self.t_act[bank] = now
            self.t_col[bank] = NEVER
        elif cmd in (RD, RDA, WOM, WOMA):
            wr = cmd in (WOM, WOMA)
            assert self.open[bank], f"cycle {now}: column command to closed bank {bank}"
            rcd = p["TRCDWR"] if wr else p["TRCDRD"]
            assert now >= self.t_act[bank] + rcd, f"cycle {now}: column command bank {bank} within tRCD"
            self.t_col[bank] = max(self.t_col[bank], now + (p["TW2PRE"] if wr else p["TRTP"]))
            if cmd in (RDA, WOMA):       # closes by itself: lower bound for the precharge start
                self.open[bank] = False
                self.t_pre[bank] = max(self.t_act[bank] + p["TRAS"], self.t_col[bank])
        elif cmd == PRE:
            assert self.open[bank], f"cycle {now}: PRECHARGE to closed bank {bank}"
            self._pre_ok(now, bank, "PRECHARGE")
            self.open[bank] = False
            self.t_pre[bank] = now
        elif cmd == PREALL:
            assert any(self.open), f"cycle {now}: PRECHARGE ALL with every bank closed"
            assert debt != 0, f"cycle {now}: PRECHARGE ALL with no refresh owed"
            assert debt >= p["URGENT_DEBT"] or not busy, \
                f"cycle {now}: PRECHARGE ALL while a request waits and refresh is not urgent"
            for b in range(16):
                if self.open[b]:
                    self._pre_ok(now, b, "PRECHARGE ALL")
                    self.open[b] = False
                    self.t_pre[b] = now
            self.preall += 1
        elif cmd == REF:
            for b in range(16):
                self._need_closed(now, b, "REFRESH")
                assert now >= self.t_act[b] + p["TRC"], f"cycle {now}: REFRESH within tRC of bank {b}"
            self.last_ref = now
            self.refs += 1
            self.refs_with_work += int(busy)
        else:
            raise AssertionError(f"cycle {now}: unexpected command {cmd}")


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.hold.value = 0
    if hasattr(dut, "ext_valid"):      # the core has an external command port; the top does not (yet)
        dut.ext_valid.value = 0
        dut.ref_sync.value = 0
        dut.drain.value = 0
        dut.ext_cmd.value = 0
        dut.ext_bank.value = 0
        dut.ext_addr.value = 0
    dut.abi_enable.value = 0
    dut.cke_n_in.value = 0
    if hasattr(dut, "init_start"):
        dut.init_start.value = 0
        dut.pd_req.value = 0
        dut.sr_req.value = 0
        dut.train_done.value = 0
    wrapper = hasattr(dut, "h_valid")
    if wrapper:
        dut.h_valid.value = 0
        dut.h_write.value = 0
        dut.h_addr.value = 0
    else:
        dut.req_valid.value = 0
        dut.req_write.value = 0
        dut.req_bank.value = 0
        dut.req_row.value = 0
        dut.req_col.value = 0
    dut.rst_n.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


async def run(dut, cycles, seed, p_send=0.7, p_hold_start=0.0, hold_len=10, drain=True, rows=6):
    rng = random.Random(seed)
    core = core_of(dut)
    p = {k: int(getattr(core, k).value) for k in
         ("TREFI", "TRFC", "TRP", "TRAS", "TRC", "TRCDRD", "TRCDWR", "TRTP", "TW2PRE",
          "TPPD", "URGENT_DEBT")}
    mon = Monitor(p)
    wrapper = hasattr(dut, "h_valid")
    addr_w = len(dut.h_addr) if wrapper else 0
    row_pool = [rng.randrange(1 << 13) for _ in range(rows)]
    accepted = done = hold_left = idle_wait = 0
    wait_bound = p["TRFC"] + p["TRAS"] + p["TRC"] + p["TRP"] + p["TW2PRE"] + 16
    max_debt = 0

    def new_request():
        row = rng.choice(row_pool)
        bank = rng.randrange(16)
        col = rng.randrange(64)
        if wrapper:      # flat address, mode 1: {row, col, bank-bits} order is the DUT's business
            return (rng.getrandbits(1), rng.getrandbits(addr_w))
        return (rng.getrandbits(1), bank, row, col)

    pending = None
    total = cycles + (30 * p["TREFI"] if drain else 0)
    sending = True
    for now in range(total):
        if now >= cycles:
            sending = False
        if hold_left > 0:
            hold_left -= 1
            hold = 1
        elif sending and rng.random() < p_hold_start:
            hold_left = rng.randint(1, hold_len)
            hold = 1
        else:
            hold = 0
        if pending is None and sending and rng.random() < p_send:
            pending = new_request()
        dut.hold.value = hold
        valid = int(pending is not None)
        if wrapper:
            dut.h_valid.value = valid
            if pending:
                dut.h_write.value, dut.h_addr.value = pending
        else:
            dut.req_valid.value = valid
            if pending:
                dut.req_write.value, dut.req_bank.value, dut.req_row.value, dut.req_col.value = pending
        await Timer(1, unit="ns")

        ready = int(dut.h_ready.value if wrapper else dut.req_ready.value)
        cmd_valid = int(dut.cmd_valid.value)
        if hold:
            assert not cmd_valid, f"cycle {now}: command issued during hold"
        busy = int(core.busy.value)           # the scheduler has a request (core level)
        debt = int(dut.ref_debt.value)
        owed = now // p["TREFI"] - mon.refs      # refreshes issued in earlier cycles
        assert debt == owed, f"cycle {now}: ref_debt {debt} but {owed} refreshes owed"
        assert owed <= 8, f"cycle {now}: {owed} refreshes owed"
        max_debt = max(max_debt, debt)
        # a refresh is owed, nothing is waiting, nothing holds the bus: it must come soon
        if debt and not busy and not hold:
            idle_wait += 1
            assert idle_wait <= wait_bound, f"cycle {now}: refresh owed but not issued for {idle_wait} cycles"
        else:
            idle_wait = 0
        if cmd_valid:
            if int(dut.cmd.value) == REF:
                idle_wait = 0
            mon.command(now, int(dut.cmd.value), int(dut.cmd_bank.value), busy, debt)
        for f in ("err_bank", "err_timing", "err_enc", "err_refresh"):
            assert not int(getattr(dut, f).value), f"cycle {now}: {f}"
        done += int(dut.req_done.value)
        if valid and ready:
            accepted += 1
            pending = None
        await FallingEdge(dut.clk)
    assert pending is None
    assert done == accepted, f"{done} of {accepted} requests completed"
    return dict(accepted=accepted, refs=mon.refs, preall=mon.preall, max_debt=max_debt,
                refs_with_work=mon.refs_with_work, p=p)


# Every test has a simulation-time timeout (timeout_time, in ns): ten times the longest simulated
# time it took in any make-all configuration, rounded up to 100 us, never below 100 us. A test
# that waits for something that never happens fails with a timeout instead of hanging.
@cocotb.test(timeout_time=9_200_000, timeout_unit="ns")
async def saturated(dut):
    """Requests arrive every cycle: refresh must still get the bus (urgent hold)."""
    await start(dut)
    st = await run(dut, 6000, 1, p_send=1.0)
    dut._log.info("stats: %s", st)
    assert st["refs"] >= 6000 // st["p"]["TREFI"] - 8 and st["max_debt"] >= 1
    assert st["preall"] > 0 or not uses_preall(dut)


@cocotb.test(timeout_time=9_200_000, timeout_unit="ns")
async def sparse(dut):
    """Few requests: PRECHARGE ALL and REFRESH are issued opportunistically."""
    await start(dut)
    st = await run(dut, 6000, 2, p_send=0.02)
    dut._log.info("stats: %s", st)
    assert st["refs"] >= 6000 // st["p"]["TREFI"]
    assert st["preall"] > 0 or not uses_preall(dut)


@cocotb.test(timeout_time=9_200_000, timeout_unit="ns")
async def with_holds(dut):
    """External hold bursts: nothing issues while held, deadlines are still met."""
    await start(dut)
    st = await run(dut, 6000, 3, p_send=0.5, p_hold_start=0.02, hold_len=12)
    dut._log.info("stats: %s", st)
    assert st["refs"] >= 5


@cocotb.test(timeout_time=8_600_000, timeout_unit="ns")
async def idle_only(dut):
    """No traffic at all: refresh continues on its own (nothing open, so no PRECHARGE ALL)."""
    await start(dut)
    st = await run(dut, 0, 4, p_send=0.0)
    dut._log.info("stats: %s", st)
    assert st["refs"] >= 20 and st["preall"] == 0
