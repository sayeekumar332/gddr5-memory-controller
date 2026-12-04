# `gddr5_wck_train` — WCK2CK Training Sequencer

Microarchitecture specification for `rtl/gddr5_wck_train.v` and its per-channel helper `rtl/gddr5_wck_ch.v`.

| Field | Value |
|---|---|
| Modules | `gddr5_wck_train`, `gddr5_wck_ch` (two instances) |
| Language | Verilog-2005 |
| Reference | SK hynix H5GQ2H24AFR datasheet Rev 1.2, section 3.3 (Figures 10 to 12, Table 11, Example 1) |
| Status | Implemented and verified (Section 6). Connected in `gddr5_ctrl_top` and the Hynix wrapper (Section 7) |

> Spec text is paraphrased, not copied.

## 1. Purpose

After initialization, a change of latency or frequency, or WCK restarting after self-refresh, the device's WCK clock must be re-aligned to CK. The device reports, on EDC0 (WCK01) and EDC2 (WCK23), whether each divided WCK is early or late against CK. This module runs the controller side: it enters training mode, moves each channel's WCK delay until the reading changes from early to late, optionally resets the PLL, and leaves training mode.

The delay lines and the capture of the EDC pins belong to the PHY. This module only needs a decoded early/late bit per channel and gives back a step pulse with a direction. The PHY is not modelled in this repository yet.

## 2. Sequence

1. On a rising edge of `start` (remembered until `all_idle` is high in two consecutive cycles; `active` is high in the second one so the parent holds the scheduler and refresh), send MRS to MR3 with A4 set (`ENTER_OPS`), pulse `wck_zero`, wait `TMRD`.
2. Check the starting reading of each channel: `CONFIRM` consecutive "early" samples is good; `CONFIRM` consecutive "late" samples means the channel's divider is in the opposite phase. If any channel is late and both channels gave a clear reading, change that channel's inversion bit once (MRS to MR3 from `ENTER_OPS`), wait `TMRD`, and check again. A channel that is still late, or has no steady reading within `4*CONFIRM` samples, ends the run as failed.
3. Sweep both channels at the same time. Each step raises the delay by one, waits `SETTLE` cycles and samples. The sweep stops when `CONFIRM` consecutive samples read "late", then moves back `BACKOFF` steps. If `MAX_STEPS` steps are not enough the run fails.
4. With `PLL_ON = 1` and a good sweep: MRS to MR1 (`PLLRST_OP`), wait `max(TLK, TMRD)`.
5. MRS to MR3 with A4 clear (`EXIT_OPS`), wait `TMRD`, pulse `done`. `ok` or `fail` tells the result.

A failed run still exits training mode. The inversion bits stay as written; the module remembers them (`inv01`, `inv23`) so the next run starts with the matching opcodes.

## 3. Interface

| Port | Dir | Meaning |
|---|---|---|
| `start`, `all_idle` | in | request (rising edge) and all-banks-idle |
| `edc01_early`, `edc23_early` | in | decoded phase detectors: 1 early, 0 late |
| `cmd_valid`, `cmd`, `cmd_bank`, `cmd_addr` | out | single-cycle MRS strobe |
| `wck_zero` | out | one cycle: PHY sets the smallest delay |
| `wck01_step/inc`, `wck23_step/inc` | out | one delay step; `inc` 1 more delay, 0 less |
| `busy`, `active`, `done`, `ok`, `fail`, `inv01`, `inv23` | out | status: `busy` is high from the request, `active` from the recheck cycle to the end of the run |

Parameters: `TMRD`, `TLK` (placeholder: the datasheet text gives no number), `SETTLE`, `CONFIRM` (1 to 15), `MAX_STEPS` (1 to 255), `BACKOFF`, `PLL_ON`, `INV_FIX`, `ENTER_OPS` and `EXIT_OPS` (four 12-bit values, index `{inv23, inv01}`), `PLLRST_OP`. The caller generates the register values.

## 4. Timing

With no noise, a run is a fixed schedule: the first step comes `TMRD + 7 + 2*max(SETTLE,1) + CONFIRM` cycles after the enter MRS; steps are `max(SETTLE,1) + 2` cycles apart; after the last up-step the next MRS comes `max(SETTLE,1) + CONFIRM + BACKOFF + 3` cycles later. The test checks these numbers.

## 5. Assumptions and open items

- One shared delay step per channel; the PHY may implement it as it likes.
- The sweep starts from the smallest delay and expects "early" there; a late start is treated as an inverted divider.
- `TLK` has no datasheet value here. Set it from the datasheet for the PLL in use.
- The WCK-stop variant (Example 2) is not implemented.
- Address training, read training (LDFF, RDTR) and write training (WRTR) are separate and not built.

## 6. Verification

`tests_cocotb/test_wck_train.py` (`DUT=wck_train`, four parameter sets) uses a model of the delay lines and phase detectors, with a divider-phase flag and inversion decoded from the MRS opcodes. It checks: command order and spacings, exact step counts and spacings, final delay equal to the true alignment point minus `BACKOFF`, inversion state, the cycle-exact schedule of Section 4, single false "late" readings (ignored when `CONFIRM >= 2`), failure cases (never aligns, unresolved reading, stuck late, mixed), a second run with the inversion already set, and start handling (idle wait, held `start`). A mutation check of 36 mutants was caught except three equivalent ones.

## 7. Integration

Connected in `gddr5_ctrl_top` (`WCK_TRAIN_EN`, off by default; parameters `WT_*`) and the Hynix wrapper (`WCK_TRAIN_EN`, `WT_SETTLE`, `WT_CONFIRM`, `WT_MAX_STEPS`, `WT_BACKOFF`, `WT_INV_FIX`, `WT_TLK`).

- Start: `need_train` from `gddr5_power` (after a self-refresh exit with `PM_TRAIN_EN`, or a power-down exit with `PM_TRAIN_PD`) or a rising edge of the new `train_req` input, once init is done. `done` is the power manager's `train_done`; the external `train_done` port is ignored when `WCK_TRAIN_EN = 1`.
- While a request waits, the core's `drain` is set (PREALL and refresh continue) so the banks become idle. While a run is active the scheduler and refresh are held; refresh debt builds up and is paid after the run. The power manager gets no `pd_req` or `sr_req`, and the trainer starts only when the power manager is idle or itself waiting for training.
- MRS commands use the core's external command port (the init sequencer first, then the power manager, then this module).
- PHY-facing ports: `edc01_early`, `edc23_early` in; `wck_zero`, `wck01_step/inc`, `wck23_step/inc`, `wck_ok`, `wck_fail` out.
- The Hynix wrapper writes the MR3 values from the programmed MR3 with A4, A3 and A2 changed (`mr3t` in `gddr5_h5gq2h24afr_mr.vh`) and uses the programmed MR1 for the PLL reset. `WT_TLK` is still a placeholder.
- Verified by `tests_cocotb/test_top_train.py` (`DUT=top_train`, `DUT=hynix_train`; Section 6 of this document lists the unit tests): command order inside a run, nothing else on the bus, busy, CKE#, requests ignored during a run, waiting for the power manager, no READ or WRITE between a self-refresh exit and the end of its training run, alignment points reached, and every host request completed.
