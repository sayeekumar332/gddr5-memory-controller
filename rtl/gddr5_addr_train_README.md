# `gddr5_addr_train` — Address Training Sequencer

Microarchitecture specification for `rtl/gddr5_addr_train.v` and the `ADTRD` command of `rtl/gddr5_cmd_enc.v`.

| Field | Value |
|---|---|
| Module | `gddr5_addr_train` |
| Language | Verilog-2005 |
| Reference | JESD212C.01 5.2 (Figure 11, Tables 10 and 11) and 4.10 (MR15); SK hynix H5GQ2H24AFR datasheet Rev 1.2, 3.2 and 4.10 |
| Status | Implemented and verified alone (Section 6). Not yet connected to `gddr5_ctrl_top` or the Hynix wrapper: that is the next step (Section 7) |

> Spec text is paraphrased, not copied.

## 1. Purpose

The address pins are double data rate and their timing against CK is a PHY matter. Address training lets the controller find the delay at which every address pin is captured correctly. With the ADT bit of MR15 set, the device turns its address inputs into an echo: a special READ (READ pins only, address values not interpreted) latches the address pins of both phases and drives them back on DQ/DBI_n. The controller sends known patterns, compares the echo and moves its address delay.

This module is the controller side. The delay line belongs to the PHY, which is not part of this repository, so the module has two outputs for it: `adt_zero` (smallest delay) and `adt_step` (one step more).

## 2. Sequence

1. On a rising edge of `start` (remembered until `all_idle` is high in two consecutive cycles; `active` is high in the second one so the parent holds the scheduler and refresh), send MRS to MR15 with `ENTER_OP` (ADT = 1), pulse `adt_zero`, wait `TMRD`. The MRS to MR15 is single data rate and works without training (datasheet 4.10).
2. At each tap, for patterns 0 to `NPAT`-1: send the special READ (`ADTRD`) with the pattern, wait `SAMPLE_DLY` cycles, compare the echo. The first mismatch ends the tap as failed. After the last pattern the tap has passed. Consecutive READs are at least three cycles apart (the standard needs two).
3. After the tap: record it in the longest run of passing taps (a longer run replaces the stored one, an equal one does not), then `adt_step`, wait `SETTLE`, next tap. `NTAP` taps are tried.
4. If the longest run is at least `MIN_WIDTH` taps wide: `ok`, `adt_zero`, then `adt_step` up to the middle of the run, `win_start + (win_len - 1) / 2`. Otherwise: `fail`, `adt_zero`, tap 0.
5. MRS to MR15 with `EXIT_OP` (ADT = 0), wait `TMRD + TADZ`, pulse `done`.

A failed run still leaves the mode. `win_start`, `win_len` and `tap` stay valid until the next run.

## 3. Patterns

The patterns have 18 bits, `{BA3..BA0, A13..A0}`. `NPAT` patterns of this list, from index `PAT_FIRST`, are used (default all 38):

| Index | Pattern |
|---|---|
| 0 to 17 | one bit set, walking from bit 0 (A0) to bit 17 (BA3) |
| 18 to 35 | one bit clear, walking the same way |
| 36, 37 | alternating bits, both phases |

Walking ones and zeros find a stuck pin and a pin that follows another one; each of them fails on a pattern that depends on the pin. A pin that is only late is found by the sweep, because it leaves the passing window at its own tap.

## 4. Echo mapping

The echo is read from DQ and DBI_n as in Table 11 of the standard (bytes 0 and 2; the copies on bytes 1 and 3 are optional in x32 and are not used). Rising CK_t phase: A10 on DQ0, A9 DQ2, BA0 DQ4, BA3 DQ6, BA2 DQ16, BA1 DQ18, A11 DQ20, A8 DQ22, A12 DBI0_n. Rising CK_c phase: A0 on DQ1, A1 DQ3, A2 DQ5, A3 DQ7, A4 DQ17, A5 DQ19, A6 DQ21, A7 DQ23, A13 DBI2_n. With `HAS_A12A13 = 0` the device drives DBI_n high and those two bits are not compared.

## 5. Interface

| Port | Dir | Meaning |
|---|---|---|
| `start`, `all_idle` | in | request (rising edge) and all-banks-idle |
| `dq[31:0]`, `dbi_n[3:0]` | in | echo, sampled `SAMPLE_DLY` cycles after the READ cycle |
| `cmd_valid`, `cmd`, `cmd_bank`, `cmd_addr` | out | single-cycle command: MRS (bank 15) or `ADTRD` (bank and address are the pattern) |
| `adt_zero`, `adt_step` | out | one cycle each: smallest address delay; one more step |
| `busy`, `active`, `done`, `ok`, `fail` | out | status, as in `gddr5_wck_train` |
| `tap`, `win_start`, `win_len` | out | current tap; longest passing run of the last sweep |

Parameters: `TMRD` (6), `TADZ` (4), `SAMPLE_DLY` (3), `SETTLE` (2), `NTAP` (32), `NPAT` (38), `PAT_FIRST` (0; first pattern index used, so that a short list can reach other pins, as the proofs do), `MIN_WIDTH` (3), `HAS_A12A13` (1), `ENTER_OP` (`12'h400`), `EXIT_OP` (`12'h000`). `SAMPLE_DLY` must cover the encoder's output stage, the PHY and tADR (datasheet Table 9: 0.5 tCK to 0.5 tCK + 10 ns after the READ); `TADZ` covers tADZ (up to 0.5 tCK + 10 ns). Both are cycle counts the integrator sets for the clock in use; the defaults are not derived from a speed grade.

## 6. Verification

- cocotb `tests_cocotb/test_addr_train.py`, three parameter sets (`make cocotb`). The device model keeps a delay tap and a passing window for every address pin, with stuck, swapped, glitching and late-echo cases. It checks the command sequence, every pattern sent, the exact READ count, step and zero pulses, the final tap, the window and `ok`/`fail`. Its expected values come from its own longest-run search and its own copy of Table 11.
- Formal `formal/addr_train` (bounded model checking, see `formal/README.md`): the interface rules (command order and spacing, step and zero rules, `done` timing) with a free echo, and the whole outcome of a run against a device model with a free window. Bounded: a run of the small configurations is covered, not every length of sweep.
- The encoder command is covered in the cmd_enc testbench, cocotb test and formal proof.

## 7. Open items

| # | Item | Status |
|---|---|---|
| 1 | Connect to `gddr5_ctrl_top` and the Hynix wrapper (external command port, scheduler hold, host start) | next step |
| 2 | ABI during training: the standard says ABI is effective and suggests training ABI_n with the address pins. Not done: run with ABI off | open |
| 3 | `ENTER_OP` and `EXIT_OP` set only A10; MR15 A9/A8 (access to MR0 to MR14) are left to the caller | open |
| 4 | The delay line (`adt_zero`, `adt_step`) has no PHY behind it | open |
| 5 | Real tADR and tADZ in cycles for a chosen clock | open (integrator) |
