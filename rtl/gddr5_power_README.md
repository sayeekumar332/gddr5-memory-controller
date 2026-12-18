# `gddr5_power` — Power-Down and Self-Refresh Manager

Microarchitecture specification for `rtl/gddr5_power.v`.

| Field | Value |
|---|---|
| Module | `gddr5_power` |
| Language | Verilog-2005 (`iverilog -g2005`, Verilator `--language 1364-2005`) |
| Clock domain | `clk` (the controller clock, CK) |
| Reference | SK hynix H5GQ2H24AFR datasheet Rev 1.2, sections 5.16 and 5.17, Tables 27 to 29, Table 44 |
| Parent document | [`docs/microarchitecture.md`](../docs/microarchitecture.md), Section 6.6 |
| Status | Implemented and verified (Section 6). Connected in `gddr5_ctrl_top` and the Hynix wrapper (`POWER_EN`, Section 7) |

> Spec text is paraphrased, not copied. Section numbers refer to this document unless a datasheet is named.

---

## 1. Purpose

The module takes two level requests, `req_pd` (power-down) and `req_sr` (self-refresh), and walks the device into and out of the state, meeting the datasheet's entry and exit conditions. It drives CKE#, the SRE and REFRESH commands, the core's `drain` and `hold`, and the refresh pause `ref_sync`. It does not decide when to ask for a low-power state: that is the caller's policy.

Power-down here is precharge power-down: the banks are closed first. Active power-down (rows left open) is not used.

## 2. Sequence

| State | What happens | Leaves when |
|---|---|---|
| `ACT` | Normal operation | A request is present (`req_sr`, or `req_pd` with no refresh due) |
| `DRAIN` | `drain` high: the core starts nothing new and precharges all; refresh continues | The last READ and WRITE have had `TRDSRE` and `TWRSRE`, every bank is idle (`all_idle`), nothing is on the bus, and for power-down no refresh is due. Goes back to `ACT` if the request drops, and a `req_sr` during a power-down drain upgrades it |
| `ENTRY` | One cycle: CKE# high; for self-refresh the SRE command goes out | Always |
| `PD` / `SR` | CKE# high, `hold` high | At least `TPD` (or `TCKE`) for power-down, and `TCKE` or `TCKSRE + TCKSRX` for self-refresh, from the entry, and the request has dropped (power-down also ends when a refresh is due or self-refresh is requested) |
| `XPD` / `XSR` | CKE# low, NOP/DES | `TXPN` (power-down) or `TXSNRW` (self-refresh), at least `TCKE` |
| `REF` | Self-refresh exit only: one REFRESH for the impedance update (datasheet Figure 74) | Always |
| `RFC` | `TRFC` wait | Elapsed |
| `TRAIN` | Optional: wait for `train_done` (WCK2CK training before any READ or WRITE) | `train_done` |

`ref_sync` is high from the self-refresh entry until release, so the core's refresh timer and debt restart when the device has refreshed itself. In power-down it is low: the device is not refreshed, so `ref_due` ends the power-down in time and the refresh runs before it is entered again.

The datasheet's `tCPDED` (NOP/DES after the entry command) is met by construction: `hold` is high, so the bus carries only DESELECT.

## 3. Interface

| Port | Dir | Meaning |
|---|---|---|
| `en` | in | Initialization is done (`init_done`) |
| `req_pd`, `req_sr` | in | Wanted state, as levels; `req_sr` wins |
| `ref_due` | in | A refresh is due: leave, or do not enter, power-down |
| `train_done` | in | Training finished (pulse), used when `TRAIN_EN = 1` |
| `all_idle`, `obs_valid`, `obs_cmd` | in | From the core: every bank idle with tRP and tRC elapsed; the command on the bus |
| `cke_n` | out | To the encoder's `cke_n_in` |
| `pm_valid`, `pm_cmd` | out | SRE or REFRESH, for the core's external command port |
| `drain`, `hold`, `ref_sync` | out | To the core |
| `in_pd`, `in_sr`, `need_train`, `busy` | out | Status |

## 4. Parameters

Cycles. Defaults are for the 6.0 Gbps grade at 1.5 V (tCK = 667 ps, CL 17, WL 5). The AC table gives the other grades' values in cycles: 5.0 Gbps `TCKE`, `TCKSRE`, `TCKSRX` and `TPD` 12 and `TXPN` 13; 4.0 Gbps 10 and 10; the 1.35 V table differs slightly, so check it before using the 1.35 V timings.

| Parameter | Default | Meaning |
|---|---|---|
| `TCKE` | 16 | CKE# minimum high and low pulse |
| `TCKSRE`, `TCKSRX` | 16, 16 | Valid CK after entry and before exit |
| `TPD` | 16 | Power-down entry to exit |
| `TXPN` | 17 | Power-down exit to next command |
| `TXSNRW` | 98 | Self-refresh exit to a non-READ/WRITE command (tRFC) |
| `TRFC` | 98 | REFRESH time |
| `TRDSRE` | 19 | READ to entry: CL + 2 |
| `TWRSRE` | 44 | WRITE to entry: WL + BL/4 + 1 + max(tDAL, CRCWL + 2), with tDAL = WR + tRP |
| `TRAIN_EN` | 0 | 1: wait for `train_done` after self-refresh exit |
| `TRAIN_PD` | 0 | 1: also after power-down exit |

A spacing of N means at least N cycles; entry, the dwell and `TRFC` waits are one cycle longer than the minimum. `TRAIN_EN` defaults to 0 because no training module exists yet; the datasheet requires WCK2CK training after self-refresh exit before any READ or WRITE, so a system without it must not issue them.

## 5. Behaviour

```
on req_sr | (req_pd & !ref_due):
    mode_sr ← req_sr
    drain ← 1
    while drain:
        if mode_sr = 0 & req_sr: mode_sr ← 1
        if (mode_sr ? !req_sr : !req_pd): drain ← 0, stop
        if rd_t = 0 & wr_t = 0 & all_idle & !obs_valid & (mode_sr | !ref_due):
            drain ← 0
            cke_n ← 1
            if mode_sr: issue SRE; ref_sync ← 1
            hold ← 1
            wait dwell
            while !((mode_sr ? !req_sr : (!req_pd | ref_due | req_sr))): wait
            cke_n ← 0
            wait TXPN (power-down) or TXSNRW (self-refresh)
            if mode_sr:
                issue REFRESH; wait TRFC; ref_sync ← 0
            if TRAIN_EN & (mode_sr | TRAIN_PD): wait train_done
            hold ← 0
            stop
```

## 6. Verification

| Test | What it checks |
|---|---|
| `tests_cocotb/test_power.py` (`DUT=power`) | Every output compared every cycle against a time-stamp reference model, with random requests, refresh-due, idle status, bus commands and training pulses; three tests (mixed, mostly self-refresh, busy bus) over six parameter sets, including every wait equal to 0 or 1 and `TCKE` larger than the other times |
| `tests_cocotb/test_core_drain.py` (`DUT=core_drain`) | The core's `drain` input: only PRECHARGE ALL and REFRESH on the bus while it is high, PRECHARGE ALL only while a bank is open, every bank idle within 150 cycles, encoder pins, refresh debt, no error flag, and every queued request completes |

A mutation check on `gddr5_power.v` (28 mutants) was caught except for one equivalent (`n > 0` for `n > 1` in the counter load). Five mutants of the core's `drain` and `all_idle` were all caught.

## 7. Integration

- Connected in `gddr5_ctrl_top` (`POWER_EN`, off by default) and the Hynix wrapper. The module is enabled by `init_done`; its `drain`, `hold` and `ref_sync` are ORed with the top level's own; `pm_valid`/`pm_cmd` use the external command port (the init sequencer has priority); `ref_due` is `ref_debt >= PM_DUE_DEBT`; it observes the command bus for READ/WRITE spacing; `busy` includes its busy output.
- With `POWER_EN = 1` the CKE# pin comes from this module and `cke_n_in` is ignored after init. Ports `pd_req`, `sr_req`, `train_done`, `in_pd`, `in_sr`, `need_train` are new.
- The wrapper derives `TCKE`, `TPD`, `TXPN` from the speed grade (the 1.35 V table is ambiguous; the larger reading is used), `TRDSRE` = CL+2, `TWRSRE` = WL+2+1+max(tDAL, CRCWL+2) and `TXSNRW` = tRFC.
- Verified by `tests_cocotb/test_top_power.py` (bus and pin protocol checker; `DUT=top_power`, `DUT=hynix_power`).
- WCK2CK training after self-refresh exit is done by `gddr5_wck_train` when `WCK_TRAIN_EN = 1` in the top level (`need_train` starts it, its `done` is `train_done`); without it `need_train` and `train_done` are open hooks.
- Active power-down, the PLL-off power-down option and the LP2 bit (MR5) are not used.
- The clock may be stopped after `TCKSRE` in self-refresh; stopping and restarting it is outside the controller.
- The datasheet text and Figure 74 differ in naming (tXS, tXSNRW, tXSRW); the AC table's tXSNRW (= tRFC) is used for the wait before the exit REFRESH, and the total before the first command that can be READ or WRITE is `TXSNRW + TRFC`, which is at least tXSRW (tRFC + tRCD) when `TRFC` is at least tRCD.
