# Formal verification

Proofs of the RTL with [SymbiYosys](https://github.com/YosysHQ/sby). The RTL is
not edited: each proof wraps the module, drives its inputs freely and checks its
ports against a small specification model.

| Module | Wrapper | Proof file |
|--------|---------|------------|
| `gddr5_refresh_ab` | `refresh_ab/gddr5_refresh_ab_formal.v` | `refresh_ab/refresh_ab.sby` |
| `gddr5_bank_fsm` | `bank_fsm/gddr5_bank_fsm_formal.v` | `bank_fsm/bank_fsm.sby` |
| `gddr5_act_window` | `act_window/gddr5_act_window_formal.v` | `act_window/act_window.sby` |

## Run

```
make formal          # all proof tasks, about two and a half minutes
make formal-mutate   # the mutation check of the proofs
```

Needs `sby`, `yosys`, `yosys-smtbmc`, `yosys-abc` and `z3` on the PATH. The
SymbiYosys version must match the Yosys version: the runs recorded here used
Yosys 0.33 with the `yosys-0.33` tag of SymbiYosys and z3 5.5. A newer SymbiYosys
with Yosys 0.33 stops with a `KeyError: 'asserts'` after the PDR engine returns.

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

## Limits

- The unbounded proofs hold for the small parameter sets listed for each module. A run at the
  SK hynix defaults (tREFI 2848, tRFC 98, tRP 18) did not finish within ten
  minutes and is not claimed.
- The activate-window wrapper needs WIN of at least 2 and below 2**CW.
- The wrapper's counters are 8 bits wide and saturate at 255, so `TRFC` and
  `TRP` must stay below 255 there.
- Only the ports are checked. Counters inside the module are not observed.
- Properties are written as boolean immediate assertions. The Yosys SystemVerilog
  front end (yosys-slang 0.71 build) was tried and rejects `|->`, `|=>`, `##`,
  `[*N]` and `disable iff` ("unsupported SVA feature"), so sequence-style SVA is
  not used here.

## Mutation check

`formal/refresh_ab/mutate.sh` edits a scratch copy of the RTL (never the
repository file), runs the proofs and reports whether any proof fails. See the
last run in `docs/verification-log.md`.
