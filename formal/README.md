# Formal verification

Proofs of the RTL with [SymbiYosys](https://github.com/YosysHQ/sby). The RTL is
not edited: each proof wraps the module, drives its inputs freely and checks its
ports against a small specification model.

| Module | Wrapper | Proof file |
|--------|---------|------------|
| `gddr5_refresh_ab` | `refresh_ab/gddr5_refresh_ab_formal.v` | `refresh_ab/refresh_ab.sby` |

## Run

```
make formal          # all proof tasks, about a minute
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

## Limits

- The unbounded proofs hold for the small parameter sets above. A run at the
  SK hynix defaults (tREFI 2848, tRFC 98, tRP 18) did not finish within ten
  minutes and is not claimed.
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
