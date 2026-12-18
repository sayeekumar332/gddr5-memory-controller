# Formal verification

Proofs of the RTL with [SymbiYosys](https://github.com/YosysHQ/sby). The RTL is
not edited: each proof wraps the module, drives its inputs freely and checks its
ports against a small specification model.

| Module | Wrapper | Proof file |
|--------|---------|------------|
| `gddr5_refresh_ab` | `refresh_ab/gddr5_refresh_ab_formal.v` | `refresh_ab/refresh_ab.sby` |
| `gddr5_bank_fsm` | `bank_fsm/gddr5_bank_fsm_formal.v` | `bank_fsm/bank_fsm.sby` |
| `gddr5_act_window` | `act_window/gddr5_act_window_formal.v` | `act_window/act_window.sby` |
| `gddr5_timing` | `timing/gddr5_timing_formal.v` | `timing/timing.sby` |
| `gddr5_req_fifo` | `req_fifo/gddr5_req_fifo_formal.v` | `req_fifo/req_fifo.sby` |
| `gddr5_cmd_enc` | `cmd_enc/gddr5_cmd_enc_formal.v` | `cmd_enc/cmd_enc.sby` |
| `gddr5_wck_ch` | `wck_ch/gddr5_wck_ch_formal.v` | `wck_ch/wck_ch.sby` |
| `gddr5_addr_map` | `addr_map/gddr5_addr_map_formal.v` | `addr_map/addr_map.sby` |
| `gddr5_refresh` | `refresh_pb/gddr5_refresh_formal.v` | `refresh_pb/refresh_pb.sby` |
| `gddr5_wck_train` | `wck_train/gddr5_wck_train_formal.v` | `wck_train/wck_train.sby` |
| `gddr5_addr_train` | `addr_train/gddr5_addr_train_formal.v` | `addr_train/addr_train.sby` |
| `gddr5_power` | `power/gddr5_power_formal.v` | `power/power.sby` |
| `gddr5_init` | `init/gddr5_init_formal.v` | `init/init.sby` |
| `gddr5_sched` | `sched/gddr5_sched_formal.v` | `sched/sched.sby` |
| `gddr5_ctrl_core` | `ctrl_core/gddr5_ctrl_core_formal.v` | `ctrl_core/ctrl_core.sby` |
| `gddr5_ctrl_top` | `ctrl_top/gddr5_ctrl_top_formal.v` | `ctrl_top/ctrl_top.sby` |

## Run

```
make formal-fast     # every module proof except ctrl_core and ctrl_top, about 20 minutes on one core
make formal          # all proof tasks, including ctrl_core and ctrl_top (hours)
make formal-mutate   # the mutation check of the proofs (hours)
```

Needs `sby`, `yosys`, `yosys-smtbmc`, `yosys-abc` and `z3` on the PATH. The
SymbiYosys version must match the Yosys version: the runs recorded here used
Yosys 0.33 with the `yosys-0.33` tag of SymbiYosys and z3 5.5. A newer SymbiYosys
with Yosys 0.33 stops with a `KeyError: 'asserts'` after the PDR engine returns.
Yosys 0.52 is not used: its AIGER export rejects the undefined bits that indexed part-selects leave behind.

CI (`.github/workflows/formal-ci.yml`) runs `make formal-fast` on Ubuntu 24.04 (apt Yosys 0.33, the matching
SymbiYosys tag, z3-solver 5.5.0), one job per module, on every pull request. `ctrl_core` and `ctrl_top` are not
in CI because they take hours.

## What is proved: `gddr5_refresh_ab`

The inputs `all_idle`, `ref_ack`, `pre_ack` and `ref_sync` are free, so the
parent may acknowledge a REFRESH that was never offered. The only assumption is
that the first cycle is a reset.

- `debt` never exceeds `MAX_DEBT`.
- `ref_valid` is high exactly when debt is owed, `all_idle` is high, and the tRFC
  and tRP gates are open. The gates are checked against two "cycles since"
  counters in the wrapper, not against the RTL's down-counters.
- `ref_busy` is high exactly while the tRFC gate is closed.
- `ref_urgent` and `ref_need_pre` follow `URGENT_DEBT` and `all_idle`.
- Every change of `debt` matches an interval counter in the wrapper: plus one on
  the interval tick, minus one on an accepted REFRESH, cleared by `ref_sync`, and
  unchanged when the tick is missed at the limit.
- `err_overdue` and `err_ack` are sticky, rise only for their cause, and always
  rise for it.
- With a cooperative parent (`-DCOOP`: banks idle, no PRECHARGE ALL, REFRESH
  acknowledged as soon as it is offered), `err_overdue` never sets and `debt`
  stays at 0 or 1.
- Cover points (`cover_a`) show that each condition above can occur, so the
  proofs are not vacuous.

| Task | Engine | Parameters (tREFI / MAX_DEBT / URGENT_DEBT / tRFC / tRP) | Result |
|------|--------|-----------------------------|--------|
| `bmc_a`, `bmc_b` | smtbmc + z3, 40 steps | 7/3/2/3/2 and 3/2/2/1/0 | pass |
| `prove_a`, `prove_b` | abc pdr (unbounded) | same | pass |
| `coop` | abc pdr (unbounded) | 12/4/3/4/2 | pass |
| `cover_a` | smtbmc + z3, 60 steps | 7/3/2/3/2 | all 9 covers reached |

## What is proved: `gddr5_bank_fsm`

The command strobes and `row` are free. The assumptions are a reset in the first
cycle and at most one command strobe (`act`, `rd`, `wr`, `pre`, `refpb`) per
cycle. Illegal strobes are allowed; the RTL must ignore them and raise `cmd_err`.

Every output is compared, every cycle, with a model that keeps one "cycles since"
counter per command and an open/closed flag, written separately from the RTL:

- `can_act`, `can_rd`, `can_wr`, `can_pre`, `can_refpb` and `idle` equal the
  model's legality rules (tRCD for reads and writes, tRAS, tRTP, write-to-precharge
  spacing, tRC, tRP, tRFCPB, and no column or PRECHARGE command while an
  auto-precharge is pending).
- `state` equals the model's state (idle, activating, active, precharge, refresh).
- `row_valid`, `row_hit` and `open_row` follow the last accepted ACT and the
  precharge that closed it, including auto-precharge.
- `cmd_err` is high exactly in the cycle after an illegal strobe.
- Cover points (`cover_a`) show that every command, auto-precharge firing, each
  state and `cmd_err` can occur.

| Task | Engine | Parameters (tRCDRD / tRCDWR / tRAS / tRC / tRP / tRTP / tW2PRE / tRFCPB) | Result |
|------|--------|-----------------------------|--------|
| `bmc_a`..`bmc_d` | smtbmc + z3, 30 steps | a: 3/2/5/8/3/2/4/4, b: all 1, c: 4/3/2/3/2/5/3/3, d: 2/2/3/10/2/2/3/3 | pass |
| `prove_a`..`prove_d` | abc pdr (unbounded) | same | pass |
| `cover_a` | smtbmc + z3, 40 steps | a | all 15 covers reached |

Config d has tRC larger than tRAS plus tRP. The first mutation run showed why it
is needed: with the other configs the tRC gate never binds, so three tRC mutants
survived. The SK hynix profile has tRC equal to tRAS plus tRP.

The one-command-per-cycle assumption is needed: without it, bounded checking
finds an `act` and a `refpb` strobed in the same idle cycle, both accepted, and
the bank ends in the refresh state with a row marked open. The parent (the
scheduler and core) issues one command per cycle.

## What is proved: `gddr5_act_window`

This is the rolling limiter behind tFAW (4 activates) and t32AW (32 activates).
`push` is free, so pushes while `full` is high, which the module must ignore, are
included. The only assumption is a reset in the first cycle. The model is a shift
register of the activates the module let through (a push while `full` is low).

- The rule: among any WIN consecutive cycles there are at most SLOTS accepted
  activates.
- No needless blocking: `full` is high exactly when SLOTS accepted activates fall
  in the previous WIN-1 cycles, so the (SLOTS+1)th activate is allowed exactly WIN
  cycles after the first.

| Task | Engine | SLOTS / WIN | Result |
|------|--------|-------------|--------|
| `bmc_a`..`bmc_d` | smtbmc + z3, 14 steps (8 for `bmc_b`) | a: 2/5, b: 4/6, c: 1/3, d: 3/2 | pass |
| `prove_a`..`prove_d` | abc pdr (unbounded) | same | pass |
| `cover_a` | smtbmc + z3, 20 steps | a | all 5 covers reached |

Not proved: the real tFAW and t32AW sizes (for example 4 slots over 23 cycles, or
32 slots). The bounded run for the 4-slot configuration is slow with z3, so its
depth is 8.

## What is proved: `gddr5_timing`

The cross-bank tracker, with `gddr5_act_window` inside it. The strobes and the
bank number are free; the assumptions are a reset in the first cycle and at most
one command strobe per cycle. Illegal strobes are allowed and must be ignored.

`act_ok` (all 16 banks), `rd_ok`, `wr_ok`, `pre_ok` and `cmd_err` are compared,
every cycle, with a model of "cycles since the last accepted command", kept for
all banks and per bank group, written separately from the RTL:

- ACT: tRRDS since any ACT, tRRDL since an ACT in the same group, fewer than four
  ACTs in the previous tFAW-1 cycles, fewer than 32 in the previous t32AW-1 cycles.
- RD: tCCDS since any RD, tCCDL since an RD in the same group, tW2RS since any WR,
  tW2RL since a WR in the same group.
- WR: tCCDS since any WR, tCCDL since a WR in the same group, tRTW since any RD.
- PRE: tPPD since any PRE.
- With bank groups off only the "S" spacings apply; the group number comes from
  `bank[3:2]` or `bank[2:1]` according to `GROUP_LSB`.
- Separately from the model, the RTL's own accepted ACTIVEs never exceed four in
  any tFAW cycles.

| Task | Engine | Parameters | Result |
|------|--------|------------|--------|
| `bmc_a`..`bmc_e` | abc bmc3, 25 steps | a: groups on, tRRDS 2, tFAW 11; b: groups off; c: group from `bank[2:1]`; d: spacings 1 or 0; e: tCCDS 4 with tRTW 2 and tW2RS 1, tFAW 6 | pass |
| `prove_a`..`prove_e` | abc pdr (unbounded) | same | pass |
| `bmc_f` | abc bmc3, 40 steps | groups off, tRRDS 1, t32AW 34 | pass |
| `reach_1`..`reach_11` | abc bmc3, expected to fail | a (11: f) | all 11 conditions reachable |

Each `reach_K` task asserts that condition K never happens and is expected to
fail; the failure shows the condition can occur. The conditions are: an accepted
ACT, RD, WR and PRE; `cmd_err`; the tFAW window full; an ACT blocked only by the
group spacing; a read after earlier reads and writes; a write blocked by
read-to-write; a read blocked by write-to-read; and the t32AW window full.

Not proved: the 32-activate window at its real size (t32AW 34 is checked to 40
steps by `bmc_f`; an unbounded run of that configuration did not finish in
280 s), and the SK hynix values (tRRDS, tFAW 23, t32AW 184). The 32-activate
window itself is proved separately at small sizes in `gddr5_act_window`.

## What is proved: `gddr5_req_fifo`

`in_valid`, `in_data`, `out_ready` and, after the first cycle, `rst_n` are free.
No handshake rule is assumed: the inputs may change at any time, so a push while
full and a pop while empty are both offered. The only assumption is a reset in
the first cycle.

Every output is compared, every cycle, with a shift-queue model (the oldest entry
is always in slot 0; a pop shifts every entry down), which is a different
structure from the RTL's ring buffer:

- `in_ready`, `out_valid` and `level` follow the model's entry count.
- `out_data` is the oldest accepted word whenever `out_valid` is high, so words
  leave in the order they went in and none is changed or lost.
- A push while full and a pop while empty have no effect, and a push and a pop in
  the same cycle are both taken.
- A reset empties the FIFO, also in the middle of a run.

| Task | Engine | WIDTH / DEPTH | Result |
|------|--------|---------------|--------|
| `prove_a`..`prove_e` | abc pdr (unbounded) | a: 2/1, b: 2/2, c: 3/3, d: 3/5, e: 4/8 | pass |
| `cover_a` | smtbmc + z3, 24 steps | d | all 7 covers reached |

Depths 3 and 5 are not powers of two. Depth 8 is the controller's default. The
word is narrower than the real request word (3 or 4 bits, not 26); the checks do
not depend on the width. There are no bounded runs for this module: z3 needed
about 200 s for a two-entry FIFO at 24 steps and abc bmc3 did not finish for five
entries, while the unbounded proofs finish in 0 to 21 s.

## What is proved: `gddr5_cmd_enc`

`cmd_valid`, `cmd` (all 32 values), `bank`, `addr`, `abi_enable`, `cke_n_in` and,
after the first cycle, `rst_n` are free. The only assumption is a reset in the
first cycle.

The outputs are registered, so each cycle's outputs are checked against the
previous cycle's inputs. The wrapper reads the pins back instead of encoding the
inputs again: it undoes the inversion of each address phase using `abi_n_ph1` and
`abi_n_ph2`, unpacks the pins into logical `BA` and `A` bits using the pin order
in the encoder header, and compares them with the command truth table of the
SK hynix datasheet (Table 16):

- the `CS#`, `RAS#`, `CAS#`, `WE#` pins of DES, NOP, MRS, ACT, RD, RDA, WOM, WOMA,
  WSM, WSMA, WDM, WDMA, ADTRD, RDTR, WRTR, PRE, PREALL, REF, REFPB and SRE;
- the `A11`, `A10` and `A8` values that tell the column commands apart, the bank,
  column, row and mode-register fields where the command uses them, and the
  upper row bits `A12`/`A13` when the part has that pin;
- `cmd_err` is high with DESELECT pins for every undefined code, including the
  reserved LDFF code, and low for every defined code; `cmd_valid` low gives
  DESELECT;
- `cke_n` follows `cke_n_in` one cycle later;
- address bus inversion: with `abi_enable` low neither phase is inverted; with it
  high no phase has more than `ABI_MAX_LOW` pins low, and a phase is inverted
  exactly when the un-inverted phase would have more than `ABI_MAX_LOW` low pins;
- after a reset cycle every pin is high, `abi_n` is high and `cmd_err` is low.
- mask cycles (`mask_valid`, JESD212C.01 7.8, Tables 19 and 22): NOP pins, the 16
  `mask` bits on the address pins those tables list (the wrapper reads them back
  from the de-inverted pins), `A12`/`A13` high, and DESELECT with `cmd_err` when
  `mask_valid` and `cmd_valid` are both high. `mask_valid` and `mask` are free
  inputs. Nothing issues mask cycles yet (the core ties them low).

- the special READ of address training (`ADTRD`, JESD212C.01 5.2): READ pins, and
  the bank and the 14 address bits go out as given (no fixed bits).

Pins the table marks "don't care" are not checked. REFPB is not in the SK hynix
table; it is checked as the REFRESH pins with `A8` low and a bank address, which is
what the encoder header states for JESD212C.01. The pin-to-phase order is taken
from that header and is not re-derived from the datasheet.

| Task | Engine | HAS_A12A13 / ABI_MAX_LOW | Result |
|------|--------|--------------------------|--------|
| `prove_a`..`prove_d` | abc pdr (unbounded) | a: 1/5, b: 0/4, c: 1/4, d: 0/5 | pass |
| `cover_a` | smtbmc + z3, 6 steps | a | all 26 covers reached |

Each proof finishes in about two seconds. There are no bounded tasks, since the
module has no memory beyond one cycle of registered outputs.

## What is proved: `gddr5_wck_ch`

`go_chk`, `go_sweep`, `edc_early` and, after the first cycle, `rst_n` are free. A go
while a job runs, and both go inputs in one cycle, are offered. The only assumption
is a reset in the first cycle.

Every output (`step`, `inc`, `fin`, `r_ok`, `r_late`) is compared, every cycle, with
a model written from the contract in the module header. The model waits with an age
counter that counts up, and counts the sample budget, the run lengths still needed
and the step budget down to zero, which is a different bookkeeping from the RTL's.
It covers:

- check job: the wait, one sample per cycle, CONFIRM early samples in a row give
  `r_ok`, CONFIRM late samples in a row give `r_late`, 4*CONFIRM samples with neither
  end the job with both low; `fin` is high the cycle after the last sample;
- sweep job: late samples count towards CONFIRM; an early sample gives a step pulse
  with `inc` high and a new wait, or ends the job with `r_ok` low when MAX_STEPS steps
  were taken; BACKOFF step pulses with `inc` low follow when BACKOFF is not zero;
- a go is taken only when idle or in the `fin` cycle, and `go_chk` wins over
  `go_sweep`;
- `r_ok` and `r_late` are cleared when a job starts and hold until the next job;
- without the model: `inc` implies `step`, `step` and `fin` are never high together,
  `r_ok` and `r_late` are never both high, a sweep never sets `r_late`, and a check
  never gives a step pulse.

| Task | Engine | SETTLE / CONFIRM / MAX_STEPS / BACKOFF | Result |
|------|--------|----------------------------------------|--------|
| `prove_a`..`prove_e` | abc pdr (unbounded) | a: 0/1/1/0, b: 1/2/2/1, c: 2/3/3/2, d: 3/2/4/0, e: 4/3/6/3 | pass |
| `cover_a` | smtbmc + z3, 40 steps | b | all 9 covers reached |

Each proof finishes in 2 to 4 s. The default MAX_STEPS of 64 was not proved; the
largest tried is 6. The step and sample counters are 8 bits in the RTL and the
proofs do not reach their limits.

## What is proved: `gddr5_addr_map`

The module has no state, so one step covers every input. The address is free. The
bank, row and column are each compared with a bit-by-bit formula taken from the
module header (row-major, or bank-interleaved with group = `addr[3:2]` and in-group
= `addr[5:4]`, with or without the XOR of `bank[1:0]` with `row[1:0]`). The address
is also rebuilt from the three outputs and compared with the input, which shows that
the map is one to one: no two addresses give the same bank, row and column.

| Task | Engine | MODE / XOR_BANK / ROW_W / COL_W | Result |
|------|--------|---------------------------------|--------|
| `prove_a` | abc pdr | 0 / 0 / 14 / 7 | pass |
| `prove_b` | abc pdr | 1 / 0 / 14 / 7 | pass |
| `prove_c` | abc pdr | 1 / 1 / 14 / 7 | pass |
| `prove_d` | abc pdr | 0 / 1 / 14 / 7 | pass |
| `prove_e` | abc pdr | 1 / 1 / 2 / 3 | pass |
| `prove_f` | abc pdr | 0 / 0 / 3 / 3 | pass |

The proofs hold at the controller's real sizes (14 row bits, 7 column bits), each in
about one second. Interleaved mode needs COL_W of at least 3: the RTL header says 2,
but with 2 the select `addr[COL_W+3:6]` is reversed and the column is wrong (see
`docs/verification-log.md`, section 11). The RTL is not changed here.

## What is proved: `gddr5_refresh` (per-bank refresh)

`bank_can_refpb` (16 bits), `cmd_ok`, `ref_ack`, `ref_sync` and, after the first
cycle, `rst_n` are free. A `ref_ack` with no valid request is offered. The
assumptions are a reset in the first cycle and that `ref_ack` and `ref_sync` are not
high in the same cycle (two different commands, and one command strobe per cycle is
the contract). What the module does when both come together is not specified and not
proved.

Every output (`ref_valid`, `ref_bank`, `ref_urgent`, `ref_need_pre`, `debt`,
`pending`, `err_overdue`, `err_ack`) is compared, every cycle, with a model written
from the module header that counts differently from the RTL: the interval is an up
counter, the set is kept as the banks already refreshed, the two spacing gates are
"cycles since" counters, and the bank is picked by isolating the lowest set bit. The
checks also state, without the model, that a REFPB is offered only for a bank that
is still to do in the set and is precharged, and that the debt never exceeds
MAX_DEBT.

| Task | Engine | TREFIPB / MAX_DEBT / URGENT_DEBT / TRFCPB / TRREFD | Result |
|------|--------|-----------------------------------------------------|--------|
| `prove_a`..`prove_e` | abc pdr (unbounded) | a: 3/2/1/2/1, b: 4/3/2/3/2, c: 5/2/2/4/3, d: 6/4/3/2/1, e: 7/3/3/5/2 | pass |
| `cover_a` | smtbmc + z3, 30 steps | a | all 7 covers reached |
| `reach_1`..`reach_3` | abc pdr, expected to fail | a | reached: a full 16-bank set, the first REFPB of the next set in the cycle the tRFCPB gate opens, a REFPB in the cycle the interval ends |

The `reach` tasks assert that the condition never happens and are expected to fail;
the failure shows the condition can be reached, so the proofs are not vacuous there.
A z3 cover run for the full set did not finish in 280 s; the PDR engine finds it in
3 s. The proofs run in 2 to 4 s each. The default parameters (TREFIPB 244, TRFCPB 60)
were not proved.

## What is proved: `gddr5_wck_train`

`start`, `all_idle` and, after the first cycle, `rst_n` are free. The two real channel
modules (`gddr5_wck_ch`) are inside the DUT. The mode-register tables are distinct
constants so that a wrong table index shows. The only assumption is a reset in the
first cycle.

Two modes:

- **Free detectors** (`PLANT = 0`, configs e and f): `edc01_early` and `edc23_early`
  are free inputs. Only rules on the interface are checked.
- **Detector model** (`PLANT = 1`, configs a to d): the phase detectors come from a
  small model of the two WCK delay lines, driven by the step pulses. Each channel has a
  constant threshold for each inversion state (free, in 0 to MAX_STEPS+2); the reading
  is early while the delay position is below the threshold, and `wck_zero` sets the
  position to zero. With that the outcome of a run is known in advance. This model is a
  test bench for the sequencer, not a model of the device.

Interface rules, both modes:

- the command is MRS with bank 3 (bank 1 for the PLL reset), and the address field
  comes from the enter or exit table at the index {inv23, inv01}, or from the PLL value;
- the enter command is the only one with `wck_zero`; it comes two cycles after a pending
  request met `all_idle`, which still held one cycle later (otherwise the module goes
  back to idle), and `ok`, `fail` are low then;
- a command follows the previous one by at least max(TMRD,1) cycles; the exit command
  follows the PLL reset after exactly max(TLK,TMRD,1) cycles; `done` comes exactly
  max(TMRD,1) cycles after the exit command, lasts one cycle, and `active` falls after it;
- the inversion command comes only straight after the enter command, at most once per
  run, only with INV_FIX; the inversion bits change only with it;
- the PLL reset only with PLL_ON, once, after `ok`; the exit command after `ok` or
  `fail` (never both), and after the PLL reset when PLL_ON and `ok`;
- `ok` and `fail` change only at those commands; at `done` exactly one is set;
- delay steps only between the enter command and the PLL or exit command, not in a
  command cycle; `busy` is a pending request or an active run, and requests while one is
  pending count as one; after a reset every output is idle and the inversion bits are low.

Outcome rules, detector model, checked at `done`: the number of inversion commands, which
channels were inverted, `ok` and `fail`, whether the PLL reset was sent, the step and
back-off pulse count of each channel, and the final delay position of each channel.

| Task | Engine | PLANT / TMRD / TLK / SETTLE / CONFIRM / MAX_STEPS / BACKOFF / PLL_ON / INV_FIX | Depth | Result |
|------|--------|---------------------------------------------------------------------------------|-------|--------|
| `bmc_a` | abc bmc3 | 1 / 2 / 3 / 1 / 1 / 2 / 0 / 0 / 1 | 80 | pass |
| `bmc_b` | abc bmc3 | 1 / 3 / 5 / 1 / 2 / 2 / 1 / 1 / 1 | 60 | pass |
| `bmc_c` | abc bmc3 | 1 / 1 / 1 / 0 / 1 / 1 / 0 / 1 / 0 | 80 | pass |
| `bmc_d` | abc bmc3 | 1 / 2 / 1 / 2 / 2 / 3 / 2 / 1 / 1 (TLK below TMRD) | 60 | pass |
| `bmc_e` | abc bmc3 | 0 / 2 / 3 / 1 / 1 / 2 / 0 / 0 / 1 | 80 | pass |
| `bmc_f` | abc bmc3 | 0 / 3 / 5 / 1 / 2 / 2 / 1 / 1 / 1 | 80 | pass |
| `reach_1`..`reach_7` | abc pdr, expected to fail | b (7: a) | - | reached: aligned run, failed run, inversion command, aligned run after inversion, PLL reset, back-off steps, second run |

The `reach` tasks assert that the condition never happens and are expected to fail; the
failure shows the condition can be reached, so the bounded proofs are not vacuous there.
The shortest traces are 15 to 44 steps, so 60 or 80 steps cover a whole run, and for the
configurations at depth 80 the start of a second run.

These are bounded proofs: they hold for every input sequence of up to 60 or 80 cycles
after the first reset, not for all time. Unbounded proofs (`abc pdr`) of configs a and e
did not finish within 280 s and are not claimed. The tasks take about 2 to 9 minutes each;
`make formal` takes noticeably longer with this module.

Known gap: the mutant that does not clear channel 1's finish flag when a check starts
survives. With the detector model the channels read alike and finish together, so a stale
flag is harmless; with free detectors the wrapper has no expected result, so a decision
taken before the slower channel finishes is not seen. Closing it needs a model of each
channel's sample times, or detector readings that make the channels finish apart.

## What is proved: `gddr5_addr_train`

`start`, `all_idle` and, after the first cycle, `rst_n` are free. The only assumption is a
reset in the first cycle.

Two modes:

- **Free echo** (`PLANT = 0`, configs c and d): `dq` and `dbi_n` are free inputs. Only
  rules on the interface are checked.
- **Device model** (`PLANT = 1`, configs a and b): the echo comes from a model of the
  device. It keeps the address delay tap (set to 0 by `adt_zero`, one up by `adt_step`),
  registers the pattern of each special READ and returns it on `dq` / `dbi_n` (Table 11,
  written out again in the wrapper) when the tap is inside a window and inverted
  outside, and only in the sampling cycle (`SAMPLE_DLY + 1` cycles after the READ; in
  every other cycle the echo is inverted). The window `[LO, HI]` is a free constant, so
  every window is covered, empty ones and ones that reach past the sweep included, and
  so is one failing tap `G` inside the window, which splits it into two runs. All pins
  share the window.

Rules checked in both modes: the first command of a run is the MRS to MR15 with the enter
opcode and `adt_zero`, two cycles after a pending request met `all_idle` (high in the
accepting cycle and the one after), with `ok` and `fail` low; the next MRS has the exit
opcode and comes after `ok` or `fail`; between them only `ADTRD`, the first at least
`max(TMRD,1)` cycles after the enter command, each at least two cycles after the
previous one and at least `max(SETTLE,1)` cycles after the last tap change; `adt_step` only inside the mode and never in a command cycle; the tap stays
below `NTAP`; `done` comes exactly `max(TMRD,1) + TADZ + 1` cycles after the exit command
and lasts one cycle; at `done` exactly one of `ok` and `fail` is set; `active` implies `busy`.

Rules checked only with the device model, at `done`: `ok` is set exactly when the longest
run of passing taps (the first one on a tie) is at least `MIN_WIDTH` wide; `win_start` and
`win_len` equal that run; the final tap equals `win_start + (win_len - 1) / 2` when `ok` and 0 otherwise, in the
DUT and in the model; the number of READs is `NPAT` per passing tap plus one per failing tap (the wrapper
counts the passing taps itself);
the number of steps is `NTAP - 1` plus the final tap; there are exactly two `adt_zero` pulses.

| Task | Engine | Configuration (NTAP / NPAT / MIN_WIDTH / TMRD / TADZ / SAMPLE_DLY / SETTLE / HAS_A12A13) | Result |
|------|--------|------------------------------------------|--------|
| `bmc_a` | abc bmc3, 130 steps | device model, 4 / 2 / 2 / 1 / 1 / 1 / 1 / 1, patterns 36 and 37 | pass |
| `bmc_b` | abc bmc3, 130 steps | device model, 5 / 2 / 2 / 2 / 2 / 2 / 2 / 0, patterns 36 and 37 | pass |
| `bmc_c` | abc bmc3, 130 steps | free echo, 3 / 2 / 1 / 1 / 1 / 1 / 0 / 1 | pass |
| `bmc_d` | abc bmc3, 130 steps | free echo, 3 / 3 / 2 / 3 / 1 / 2 / 1 / 0 | pass |
| `reach_1`..`reach_4` | abc pdr (expected to fail) | `ok` at done; `fail` at done; `ok` with a tap above 0; `ok` with a window that neither starts at 0 nor fills the sweep | each goal reached |

The proofs are bounded: 130 steps cover a whole run of the small sweeps (a few taps and
two patterns), not the 32 taps and 38 patterns of the default parameters. The two
patterns used by the device-model configurations are the alternating ones (parameter
`PAT_FIRST`), which tell apart a wrong echo mapping between two bits of different parity but
not between two bits of equal parity; the walking patterns are tested in cocotb only.
The wrapper gives all pins one window, so a pin that fails on its own is tested only in
cocotb. ABI during training is not modelled.

## What is proved: `gddr5_power`

`en`, `req_pd`, `req_sr`, `ref_due`, `train_done`, `all_idle`, `obs_valid`, `obs_cmd`
(all 32 values) and, after the first cycle, `rst_n` are free. The only assumption is a
reset in the first cycle.

Every output (`cke_n`, `pm_valid`, `pm_cmd`, `drain`, `hold`, `ref_sync`, `in_pd`,
`in_sr`, `need_train`, `busy`) is compared, every cycle, with a model written from the
sequence in the module header. The model counts differently from the RTL: each wait is
"cycles already spent in the state", and the READ and WRITE quiet times are "cycles
since the last READ / WRITE"; the READ and WRITE commands are told apart by numeric code,
not by the RTL's list.

Rules checked as well, with their own counters:

- CKE# goes high only after a quiet bus: all banks idle, no command on the bus, and the
  READ and WRITE times (tRDSRE, tWRSRE) elapsed the cycle before;
- CKE# stays high at least tPD (power-down) or tCKSRE + tCKSRX (self-refresh), never less
  than tCKE, plus the entry cycle; it stays low at least tCKE after an exit;
- the REFRESH after a self-refresh exit comes exactly max(tXSNRW, tCKE) cycles after
  CKE# falls; SRE only with CKE# high, REFRESH only with CKE# low;
- `hold` is high from the entry cycle to the end of the exit sequence, `drain` only while
  draining, `ref_sync` only in self-refresh sequences.

| Task | Engine | TCKE / TCKSRE / TCKSRX / TPD / TXPN / TXSNRW / TRFC / TRDSRE / TWRSRE / TRAIN_EN / TRAIN_PD | Result |
|------|--------|-----------------------------------------------------------------------------------------------|--------|
| `prove_a` | abc pdr (unbounded) | 2 / 2 / 2 / 3 / 3 / 4 / 3 / 2 / 3 / 0 / 0 | pass |
| `prove_b` | abc pdr (unbounded) | 1 / 1 / 1 / 1 / 1 / 1 / 1 / 1 / 1 / 1 / 1 (every wait at its minimum) | pass |
| `prove_c` | abc pdr (unbounded) | 3 / 1 / 1 / 2 / 2 / 5 / 2 / 3 / 4 / 1 / 0 (tCKE above tPD) | pass |
| `prove_d` | abc pdr (unbounded) | 2 / 2 / 2 / 4 / 6 / 3 / 4 / 2 / 2 / 1 / 1 | pass |
| `prove_e` | abc pdr (unbounded) | 4 / 1 / 1 / 1 / 2 / 2 / 1 / 2 / 2 / 0 / 1 (TRAIN_PD without TRAIN_EN) | pass |
| `prove_f` | abc pdr (unbounded) | 5 / 1 / 1 / 2 / 3 / 2 / 2 / 1 / 2 / 1 / 0 (tCKE above tCKSRE + tCKSRX) | pass |
| `reach_1`..`reach_7` | abc pdr, expected to fail | a (4: d) | reached: power-down entry, self-refresh entry, REFRESH command, training state, drain withdrawn, power-down left because a refresh is due, drain upgraded to self-refresh |

The `reach` tasks assert that the condition never happens and are expected to fail; the
failure shows the condition can be reached, so the proofs are not vacuous there. Each
task finishes in 1 to 2 s. The default parameters (TXSNRW 98, TWRSRE 44) were not proved;
the largest wait tried is 6 cycles.

## What is proved: `gddr5_init`

`start` and, after the first cycle, `rst_n` are free: a reset in the middle of the
sequence is offered, and so is `start` while the sequence runs and after it ends. The only
assumption is a reset in the first cycle. The mode-register table is a fixed set of 16
distinct entries; N_MRS and N_MRS_A choose how many are used.

The specification is a timeline. With t = 0 at the first RESET# cycle after the accepted
`start`, the wrapper adds up the stated waits to get the cycle of each step, and says what
every output must be at each t: RESET# low for tRESET, then CKE# setup tATS, then RESET#
high for tATH, then CKE# low; the wait until tPWR after the start of tATS; the NOPs;
PRECHARGE ALL; the group A writes, the WCK wait, the group B writes; REFRESH, tRFC,
REFRESH, tRFC; then `done` high and `cmd_valid` low until a reset. Every output is compared
every cycle; the command, bank and address are compared at every cycle (NOP between
commands). A wait of N takes at least one cycle, and the next command follows its stated
spacing.

| Task | Engine | T_RESET / T_ATS / T_ATH / T_PWR / CKE_AT_RESET / NOP_COUNT / TRP / TMRD / WCK_WAIT / TRFC / N_MRS / N_MRS_A | Result |
|------|--------|-----------------------------------------------------------------------------------------------------------|--------|
| `prove_a` | abc pdr (unbounded) | 3 / 2 / 2 / 10 / 0 / 2 / 2 / 2 / 3 / 3 / 3 / 1 | pass |
| `prove_b` | abc pdr (unbounded) | 1 / 1 / 1 / 1 / 1 / 1 / 1 / 1 / 0 / 1 / 0 / 0 (every wait at its minimum, no writes) | pass |
| `prove_c` | abc pdr (unbounded) | 2 / 3 / 3 / 4 / 0 / 3 / 3 / 1 / 2 / 2 / 4 / 0 (tPWR below tATS + tATH, WCK wait after PRECHARGE ALL) | pass |
| `prove_d` | abc pdr (unbounded) | 4 / 1 / 2 / 12 / 1 / 1 / 1 / 3 / 2 / 2 / 3 / 3 (WCK wait after the last write) | pass |
| `prove_e` | abc pdr (unbounded) | 2 / 2 / 1 / 8 / 0 / 2 / 2 / 1 / 1 / 2 / 16 / 8 (the largest table) | pass |
| `reach_1`..`reach_5` | abc pdr, expected to fail | a | reached: sequence end, a mode-register write, the second REFRESH, PRECHARGE ALL, `start` while running |

The `reach` tasks assert that the condition never happens and are expected to fail; the
failure shows the condition can be reached, so the proofs are not vacuous there. Each task
finishes in 2 to 6 s. The default parameters (T_RESET and T_PWR of 300000 cycles) were not
proved; the waits tried are at most 12 cycles.

## What is proved: `gddr5_sched`

Every input is free: the request (valid, write, bank, row, column), `hold`, the sixteen
bank states (row valid, open row, and the four legality flags), the timing flags and, after
the first cycle, `rst_n`. The bank and timing inputs are not tied to the commands issued, so
every combination is offered. The only assumption is a reset in the first cycle.

The model holds the request in its own registers and decides from the header: ready when
nothing is held or in the cycle the held request finishes; a row hit issues READ or WRITE
(RDA or WOMA with auto-precharge) when the bank and timing flags for it are both high; a row
miss issues PRECHARGE; an empty bank issues ACTIVE with the row on the address field;
nothing issues while `hold` is high. Every output is compared every cycle: `req_ready`,
`busy`, `done`, `cmd_valid`, `cmd`, `cmd_bank`, `cmd_addr`, the four one-hot bank strobes,
`bank_ap` and the four timing-issue strobes. Rules checked without the model: at most one
strobe per cycle; no command while `hold` is high; each strobe only with its legality flags
high and the row state it needs (open and equal for a column command, open and different
for PRECHARGE, closed for ACTIVE).

| Task | Engine | AUTO_PRECHARGE | Result |
|------|--------|----------------|--------|
| `prove_a` | abc pdr (unbounded) | 0 | pass |
| `prove_b` | abc pdr (unbounded) | 1 | pass |
| `reach_1`..`reach_6` | abc pdr, expected to fail | 0 | reached: ACTIVE, PRECHARGE, READ, WRITE, a request accepted in the cycle the held one finishes, `hold` stopping a command that would issue |
| `prove_c` | abc pdr (unbounded) | 0, `WMASK_EN` 1 | pass |
| `prove_d` | abc pdr (unbounded) | 1, `WMASK_EN` 1 | pass |
| `prove_e` | abc pdr (unbounded) | 0, `WMASK_EN` 1, `MASK_FORCE_WSM` 1 | pass |
| `reach_7`, `reach_8` | abc pdr, expected to fail | `WMASK_EN` 1 | reached: a WDM / WDMA, a WSM / WSMA |

With `WMASK_EN` the model also holds the request's 32-bit mask and checks the write command:
a zero mask gives WOM (WOMA), a non-zero mask gives WDM (WDMA) when byte 0 equals byte 1 and
byte 2 equals byte 3 in every beat (written as XORs of neighbouring mask bits, not as the
RTL's loop) and `MASK_FORCE_WSM` is 0, otherwise WSM (WSMA); `cmd_wmask` equals the held mask.
Each task finishes in 2 to 4 s. The scheduler has no counters, so these proofs hold for the
full port widths, with no reduced parameters.

## What is proved: `gddr5_ctrl_core`

The whole command path (scheduler, sixteen bank state machines, timing tracker, all-bank
refresh, command encoder) with every input free: the request, `hold`, `drain`, `ref_sync`,
the encoder controls and, after the first cycle, `rst_n`. The assumptions are a reset in the
first cycle and, for the external command port, either that it is idle (`EXT` = 0) or that
`ext_valid` comes only while `hold` is high, every bank is idle and the code is a defined
one (`EXT` = 1; that is how initialization uses it).

There is no second copy of the RTL to compare with. A monitor watches only the observation
ports and keeps its own "cycles since" counters, written from the timing rules in the module
headers, and checks every command the core issues:

- same bank (one bank chosen freely and held constant, so every bank is covered): tRCD,
  tRAS, tRC, tRP, tRTP, write-to-precharge, no READ, WRITE or PRECHARGE to a closed bank, no
  ACTIVE to an open bank, and with auto-precharge the bank is not reused before tRAS, tRTP or
  write-to-precharge, and tRP, would allow it;
- across banks: tRRDS / tRRDL, tFAW, tCCDS / tCCDL, write-to-read, read-to-write, tPPD;
- refresh: REFRESH only with bank B closed and past tRP and tRC; no command for tRFC after it;
- bus ownership: no command while `hold` is high (except the external one); no ACTIVE, READ,
  WRITE or single-bank PRECHARGE while `drain` is high; only the defined command codes;
- requests: when `req_done` rises the command is the right kind, bank and column, and the
  requested row is the one open in that bank; `busy` follows the held request;
- write masks (`WMASK_EN` 1): the write command is WOM, WDM or WSM from the request's mask
  (XORs of neighbouring mask bits); `mask_busy` is high exactly in the one (WDM) or two (WSM)
  cycles after such a command and no command, the external one included, is on the bus then;
  the pins in those cycles are NOP pins carrying the mask bytes of the request that issued the
  command (bytes 0 and 2, then 1 and 3 for a WSM), read back from the de-inverted pins;
- the three error outputs never rise; `all_idle` implies the monitor's idle conditions; the
  pins one cycle later match the command, and a second encoder fed from the observation
  ports gives identical pins outside mask cycles (the encoder itself is proved in `cmd_enc`);
- in some configs: a request is served within a bound when nothing blocks the bus
  (`PROG`), refresh is never overdue (`REFOK`), and once `drain` stays high every bank is idle
  within a bound (`DRP`).

The proofs are bounded (`abc bmc3`, 20 to 22 cycles, no unbounded proof): the unbounded
`pdr` engine was not tried on the full design. With 16 banks and the timers the bound is
what finishes in minutes. Every config below uses small parameters so that the cycle bound
reaches ACTIVE, READ, PRECHARGE and REFRESH.

| Task | What the config exercises |
|------|---------------------------|
| `bmc_a` | open page, no refresh |
| `bmc_b` | auto-precharge, no refresh |
| `bmc_c` | refresh enabled, deadline asserted (first refresh not reached in the bound) |
| `bmc_d` | auto-precharge, refresh, bank groups off |
| `bmc_e` | every timing at 1 |
| `bmc_r` | fast refresh, `hold` and `drain` free |
| `bmc_s` | tight refresh deadline, short timings, deadline asserted |
| `bmc_p` | fast refresh, deadline asserted |
| `bmc_q` | request must be served in 12 cycles, refresh on |
| `bmc_t` | slow precharge after reads, one refresh debt, deadline asserted |
| `bmc_u` | tRC longer than tRAS + tRP, refresh on |
| `bmc_v` | tPPD longer than the time to reopen a row |
| `bmc_w` | tRFC longer than the per-bank refresh time |
| `bmc_y` | tRRD and tFAW long, other timings 1 |
| `bmc_z` | drain must empty the banks in 8 cycles |
| `bmc_x` | external command port free |
| `bmc_k` | write masks, open page |
| `bmc_l` | write masks, auto-precharge, refresh with its deadline asserted |
| `bmc_m` | write masks, external command port free (no command may collide with a mask cycle) |
| `bmc_n` | write masks, every masked write forced to WSM, every timing at 1 |
| `reach_1`..`reach_11` | expected to fail: ACTIVE, READ, WRITE, PRECHARGE, PRECHARGE ALL, REFRESH, a READ close to its ACTIVE, an external command, auto-precharge, a WDM / WDMA, a WSM / WSMA |

The `reach` tasks assert that the condition never happens and are expected to fail; each
finishes in about 15 s. The bound limits how deep a request sequence can go: nothing deeper
than about 20 cycles is claimed, and the default timings (tRC 40, tREFI 2848) were not
proved.

## What is proved: `gddr5_ctrl_top`

The host-facing top (address map, request FIFO, core, power-up sequencer, power manager and
WCK trainer) with the host inputs, `hold`, `abi_enable`, `cke_n_in`, `pd_req`, `sr_req`,
`train_req`, `ref_due` and the EDC early flags free, and a reset in the first cycle. The
timings are small so that the bound reaches ACTIVE, READ and PRECHARGE. A separate copy of
the address map decodes the host address, and a model queue keeps the accepted requests in
order. A monitor on the command bus follows one bank (chosen freely, so every bank is covered).

Checked at the top:

- the three error outputs stay low; the FIFO never holds more than its depth and `h_ready`
  is `fifo_level != DEPTH`;
- when `req_done` rises the command matches the oldest accepted request: bank, column, read or
  write, auto-precharge, and the open row in that bank is the requested row; with `WMASK_EN`
  the write command class follows the request's mask, and no command of any source is on the
  bus in a mask cycle (`mask_busy`), also with power-down, training and init sequences on;
- `busy` follows the queue, and holds during init; no ACTIVE, READ, WRITE, PRECHARGE or
  `req_done` before init is done; no host command while `hold` is high;
- refresh debt stays zero until init is done and during self-refresh;
- power: CKE# is high in power-down and self-refresh, self-refresh entry reaches the bus,
  only with the monitored bank closed and after the read and write recovery times, no entry
  before init is done, and a held power-down request is served within a bound;
- training: no host command, PRECHARGE ALL or REFRESH during a run, the entry MRS carries the
  trainer's address and selects MR3, starts with the bank closed, no power-down or
  self-refresh during a run, and a requested run starts within a bound.

| Task | Config |
| --- | --- |
| `bmc_a` | open page, no refresh |
| `bmc_b` | auto-precharge, linear map with XOR bank hash, FIFO depth 1 |
| `bmc_c` | init sequence and refresh (26 cycles) |
| `bmc_d` | power manager and refresh |
| `bmc_e` | WCK trainer and refresh |
| `bmc_f` | power manager, held power-down request must be served |
| `bmc_g` | trainer, a requested run must start within a bound (16 cycles) |
| `bmc_h` | power manager and trainer together |
| `bmc_i` | init sequence and power manager together |
| `reach_1`..`reach_9` | expected to fail: a request completes, FIFO full, two queued, a write completes, ACTIVE, three queued, init done then a request completes (26 cycles), power-down or self-refresh entered, trainer MRS |

The proofs are bounded (`abc bmc3`, 14 cycles, 16 for `bmc_g`, 26 for `bmc_c`) at small
parameters. There is no unbounded proof of the top, and the default parameters were not run.
Eight of the 44 wiring mutants are not killed (listed with the reasons in
`formal/ctrl_top/mutants_not_killed.txt`): behaviour they change lies beyond the bound
(refresh debt reaching its threshold, self-refresh exit followed by training, init followed
by power-down), or, for `x_cmd_priority`, the sources never overlap by design and the
priority cannot be seen.

## Limits

- The unbounded proofs hold for the small parameter sets listed for each module. A run at the
  SK hynix defaults (tREFI 2848, tRFC 98, tRP 18) did not finish within ten
  minutes and is not claimed.
- The proof files use `aigsmt z3` so that a failing abc run is replayed and reported as FAIL (the default solver, yices, is often not installed, and the run then ends as ERROR). The timing proofs use `aigsmt none` because the replay takes minutes there; failures still show as FAIL, without a trace.
- The activate-window wrapper needs WIN of at least 2 and below 2**CW.
- The wrapper's counters are 8 bits wide and saturate at 255, so `TRFC` and
  `TRP` must stay below 255 there.
- Only the ports are checked. Counters inside the module are not observed.
- Properties are written as boolean immediate assertions. The Yosys SystemVerilog
  front end (yosys-slang 0.71 build) was tried and rejects `|->`, `|=>`, `##`,
  `[*N]` and `disable iff` ("unsupported SVA feature"), so sequence-style SVA is
  not used here.

## Mutation check

`formal/mutate.py` edits a scratch copy of the RTL (never the repository file), re-runs the proofs
and reports which mutants no proof kills. Each module's mutants are in its `mutants.txt`; mutants
that the proofs do not kill are listed with the reason (for the top: `ctrl_top/mutants_not_killed.txt`).
`make formal-mutate` runs them all. The results are recorded in `docs/verification-log.md`.
