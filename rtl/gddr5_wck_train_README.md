# `gddr5_wck_train` — WCK2CK Training Sequencer

Microarchitecture specification for `rtl/gddr5_wck_train.v` and its per-channel helper `rtl/gddr5_wck_ch.v`.

| Field | Value |
|---|---|
| Modules | `gddr5_wck_train`, `gddr5_wck_ch` (two instances) |
| Language | Verilog-2005 |
| Reference | SK hynix H5GQ2H24AFR datasheet Rev 1.2, section 3.3 (Figures 10 to 12, Table 11, Example 1) |
| Status | Implemented and verified (Section 6). Not yet connected to `gddr5_ctrl_top` (Section 7) |

> Spec text is paraphrased, not copied.

## 1. Purpose

After initialization, a change of latency or frequency, or WCK restarting after self-refresh, the device's WCK clock must be re-aligned to CK. The device reports, on EDC0 (WCK01) and EDC2 (WCK23), whether each divided WCK is early or late against CK. This module runs the controller side: it enters training mode, moves each channel's WCK delay until the reading changes from early to late, optionally resets the PLL, and leaves training mode.

The delay lines and the capture of the EDC pins belong to the PHY. This module only needs a decoded early/late bit per channel and gives back a step pulse with a direction. The PHY is not modelled in this repository yet.

## 2. Sequence

1. On a rising edge of `start` (remembered until `all_idle` is high), send MRS to MR3 with A4 set (`ENTER_OPS`), pulse `wck_zero`, wait `TMRD`.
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
| `busy`, `done`, `ok`, `fail`, `inv01`, `inv23` | out | status |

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

## 7. Integration (open)

Not yet connected to `gddr5_ctrl_top`. The plan: share the external command port, hold the scheduler while running, start on `need_train` from `gddr5_power`, send `done` back as `train_done`, and expose the PHY-facing ports.
