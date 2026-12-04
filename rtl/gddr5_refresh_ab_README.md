# `gddr5_refresh_ab` — All-Bank REFRESH Scheduler

Microarchitecture specification for `rtl/gddr5_refresh_ab.v`.

| Field | Value |
|---|---|
| Module | `gddr5_refresh_ab` |
| Language | Verilog-2005 (`iverilog -g2005`, Verilator `--language 1364-2005`) |
| Clock domain | `clk` (the controller clock, CK) |
| Reference | SK hynix H5GQ2H24AFR datasheet Rev 1.2, section 5.15 and Table 44; JESD212C.01 §7.15 |
| Parent document | [`docs/microarchitecture.md`](../docs/microarchitecture.md), Section 6.6 |
| Status | Implemented and verified (Section 6). Used by `gddr5_ctrl_core` when `REFRESH_EN = 1` |

> Spec text is paraphrased, not copied. Section numbers refer to this document unless a standard is named.

---

## 1. Purpose

Some devices, such as the SK hynix H5GQ2H24AFR, have no per-bank refresh. They accept only the all-bank `REFRESH` command, and all banks must be precharged first. `gddr5_refresh_ab` decides when a `REFRESH` is due, tells its parent when the banks must be closed first, and holds off new access commands for tRFC afterwards.

It does not issue commands. The parent issues PRECHARGE ALL and REFRESH and answers with `pre_ack` and `ref_ack`. It complements `gddr5_refresh`, which schedules per-bank refresh for devices that support it.

## 2. Rules implemented

| Rule | Source |
|---|---|
| All banks must be precharged before REFRESH | datasheet 5.15 |
| tRFC between two REFRESH commands, and from REFRESH to any access command | datasheet 5.15 |
| Refreshes are due every tREFI on average; up to eight may be posted, so two REFRESH commands are at most 9 × tREFI apart | datasheet 5.15, Table 44 note |

## 3. Interface

| Port | Dir | Meaning |
|---|---|---|
| `all_idle` | in | Every bank precharged and no burst in progress |
| `ref_ack` | in | The parent issued REFRESH this cycle |
| `pre_ack` | in | The parent issued PRECHARGE ALL this cycle |
| `ref_sync` | in | Self-refresh exit: the device refreshed itself, so the debt is cleared and the interval restarts |
| `ref_valid` | out | REFRESH may be issued now |
| `ref_urgent` | out | Debt has reached `URGENT_DEBT`: stop starting new row work |
| `ref_need_pre` | out | Urgent and banks open: issue PRECHARGE ALL when it is legal |
| `ref_busy` | out | The tRFC gate is closed: issue no access command |
| `debt` | out | Refreshes owed |
| `err_overdue` | out | Sticky: the interval timer fired while debt was already `MAX_DEBT` |
| `err_ack` | out | Sticky: `ref_ack` while `ref_valid` was low |

## 4. Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `TREFI` | 2848 | Cycles between refresh obligations. Default is 1.9 µs at tCK = 667 ps, rounded down |
| `MAX_DEBT` | 8 | Posting limit |
| `URGENT_DEBT` | 6 | Debt at which `ref_urgent` rises |
| `TRFC` | 98 | REFRESH to the next REFRESH or access command (65 ns at 667 ps) |
| `TRP` | 18 | PRECHARGE ALL to REFRESH (12 ns at 667 ps) |

`gddr5_h5gq2h24afr` computes the matching cycle counts for other clock periods and supplies ([device profile](../docs/devices/sk-hynix-h5gq2h24afr.md)).

## 5. Behaviour

An interval timer adds one unit of debt every `TREFI` cycles. Each acknowledged REFRESH removes one. When a tick and an acknowledged REFRESH fall in the same cycle, the debt stays the same.

`ref_valid` is high when debt is above zero, `all_idle` is high, and both gates are open: the tRFC gate (closed after `ref_ack`) and the tRP gate (closed after `pre_ack`).

A spacing of N cycles loads N−1 into its counter, so the gate opens in cycle t+N after a command in cycle t. Values 0 and 1 both mean "next cycle".

If the interval timer fires while debt equals `MAX_DEBT`, a deadline was missed: `err_overdue` latches and the debt stays at `MAX_DEBT`.

`ref_sync` clears the debt and restarts the interval. It does not clear the gates or the error flags.

## 6. Verification

| Test | What it checks |
|---|---|
| `tb/tb_gddr5_refresh_ab.v` | 51 hand-computed checks in two instances: first obligation after `TREFI`, tRFC and tRP gates, urgency, missed deadline, tick with acknowledge, bad acknowledge, `ref_sync` |
| `tests_cocotb/test_refresh_ab.py` | Every output compared every cycle against a timestamp-based Python model, four tests, four parameter sets (including `TRFC = 0` and a very short `TREFI`) |

A mutation check on the RTL (22 mutants) was caught by these tests except for one mutant that changes nothing.

## 7. Open items

- Connected in `gddr5_ctrl_core` (see its README, Section 5.1). There `all_idle` is built from the bank state machines, and the banks' refreshing state blocks access commands for tRFC, so the core leaves `ref_busy` unconnected.
- The core acknowledges REFRESH only when `ref_valid` is high, so `err_ack` cannot rise there; and the tRP gate after `pre_ack` repeats what the bank state machines already enforce. Both stay in the module for standalone use.
- The datasheet allows WRTR, RDTR and LDFF during refresh after tREFTR when MR5 A2 is 0. This module does not model that.
- Self-refresh entry, exit timing (tXSNRW) and power-down are not covered; `ref_sync` is only the hook the later module will use.
