# Verification issues log: problems found and how they were resolved (2026-12-08)

This is a short index of the problems met during verification, grouped by kind, with the
way each was resolved. The full tables, with how each was found, are in
`docs/verification-log.md`; the number in brackets is the entry there. Nothing here is a
measured performance figure.

Resolution key: **FIXED** = changed and re-run; **CONTRACT** = recorded as a condition of the
module, RTL unchanged; **LIMIT** = recorded as not claimed; **OPEN** = not closed;
**WEAKENED** = a check was loosened, listed so it is not mistaken for a fix;
**EQUIVALENT** = the mutant does not change behaviour, not counted.

## A. Problems in the design (RTL)

| Issue | Found by | Resolution |
|-------|----------|------------|
| Training sequencer held the scheduler while waiting for idle, which also blocked the PRECHARGE ALL that closes the banks: refresh went overdue and no mode-register write was ever issued [3.2] | Per-cycle log of the system run | FIXED: `drain` while waiting, `hold` only during the run |
| A refresh could issue in the cycle the trainer accepted a run, next to the first mode-register write [3.3] | Design review after 3.2 | FIXED: `all_idle` is rechecked one cycle later; unit test `idle_recheck` added |
| Gap between the PLL reset and the exit write was 1 cycle with TMRD 2 [2.5] | Config `_d` | FIXED: the gap is `max(TLK, TMRD)` |
| Width truncation and an unsigned compare for `BACKOFF = 0` in the training sequencer [2.2] | Verilator lint | FIXED |
| Address map in the interleaved mode needs COL_W of at least 3, not 2 as the header says [11.1] | Smallest-size formal config | LIMIT: proved at COL_W 3, recorded in `formal/README.md`; RTL header not edited here; the controller uses COL_W 7 |
| `act` and `refpb` strobed together are both accepted by a bank and leave it in the refresh state with a row marked open [5.4] | Formal run with the one-command-per-cycle assumption removed | CONTRACT: one command per cycle is part of the module contract; the core never strobes both (checked in `ctrl_core`) |
| The external command port has priority over refresh and the scheduler only if it is used with `hold` high [17.4] | Mutation of the priority terms | CONTRACT: proved under that condition only |

No formal run found a design mismatch in the all-bank refresh scheduler, bank state machine
(beyond 5.4), activate window, timing tracker, request FIFO, command encoder, WCK channel,
per-bank refresh scheduler, WCK training sequencer, power manager, power-up sequencer,
command scheduler, the whole command path, or the host-facing top ([4] to [19]).

## B. Problems in the tests, models and checks

| Issue | Resolution |
|-------|------------|
| Power-module model was one cycle off at the dwell mark [1.3] | FIXED (model) |
| Coverage assertions wrong for configs with training and a busy bus [1.4] | FIXED |
| `busy` and self-refresh-debt checks ran against a stale mode [1.5, 1.6] | FIXED (window) / WEAKENED: the self-refresh debt check and the power-down debt bound were removed from the system test, not rewritten |
| Long self-refresh count assumed two self-refreshes at 1.35 V / 800 ps [1.9] | WEAKENED: `>= 2` for short intervals, `>= 1` for the slow config |
| Several training-test checks used the wrong cycle or window [2.3, 2.4, 3.4, 3.5, 3.6, 3.7] | FIXED |
| A wrapper check read a mutated parameter back from the instance, so the check could not fail [3.8] | FIXED: independent expectations |
| Training wrapper kept `start` through reset while the module cleared it [13.1] | FIXED |
| Command-path monitor: an auto-precharge model off by one cycle; a progress counter that did not restart on a back-to-back request [17.1, 17.2] | FIXED (the checks, not the RTL) |
| Top-level init-busy check used `cmd_valid`, which is high during init (NOP while idle): it failed the unmutated design [19.1] | FIXED (the check) |
| `reach_6` (tFAW window full) passed because the configuration could never fill the window [7.2] | FIXED: tFAW 11 |

## C. Mutants that survived at first (test gaps) and how they were closed

| Module | Survivors at first | Resolution |
|--------|--------------------|------------|
| Training sequencer (unit) | 11 of 36 [2.6] | Cycle-exact schedule, failure timing, MRS-count and stuck-late tests; 3 equivalent |
| Training integration | 7 of 25 [3.8] | Low-power-during-run, no-traffic `busy`, `active` and independent wrapper checks; all caught |
| Bank state machine | 4 of 25 [5.1, 5.2] | Config d (tRC 10); one equivalent |
| Activate window | 1 [6.2] | EQUIVALENT |
| Timing tracker | 1 (t32AW check) [7.5] | Config f with a 40-step bounded run |
| WCK channel | 2 [10] | EQUIVALENT (duplicate clear of the late count) |
| Per-bank refresh | 1 [12] | EQUIVALENT (`any_pend` is redundant) |
| WCK training sequencer (formal) | 7 of 39 [13.3] | Configs b, d, f added to the mutation run; a reset-value check added; 6 killed |
| Command scheduler | none | 35 of 35 killed |
| Whole command path | several at first (the first configs did not reach refresh within the bound) | Configs and checks added (fast refresh, refresh deadline, long tRC, long tPPD, long tRFC, long tRRD, drain progress, no command while `hold`, pins against a second encoder, `ref_sync` keeps the debt at zero); 7 equivalent, 1 gap [17.3, 17.4] |
| Host-facing top | several at first [19.2] | Checks added for `hold`, init `busy`, refresh debt during init and self-refresh, bounded power-down and training progress, CKE# in power-down, SRE on the bus with the bank closed and after recovery, trainer address, bank and start with the bank closed, no power entry during training or before init; configs `bmc_f`..`bmc_i` added, XOR mapping enabled in `bmc_b`; 36 of 44 killed, 8 not (section E) |

## D. Problems with the tools

| Issue | Resolution |
|-------|------------|
| A hex literal through `make -P` broke the shell quoting [1.1] | Use decimal values |
| Verilator `PINCONNECTEMPTY`; wire used before its declaration [1.2] | Named wire |
| An `sed` replacement hit the wrong port [3.1] | Restored |
| yosys-slang failed with `-j` default and rejects sequence-style SVA [4.1, 4.2] | `-j 1`; properties written as boolean immediate assertions |
| `sby` task lines with several tags; `KeyError: 'asserts'` with the new SymbiYosys on Yosys 0.33 [4.3, 4.4] | One tag per line; the `yosys-0.33` tag of SymbiYosys |
| A failing PDR run ends as "returned FAIL" with ERROR status; yices not installed [4.5, 7.3] | Script reads both forms; `aigsmt z3` (or `none` where the replay is too slow) |
| The mutation tool: wrong separator, copied only one RTL file, "survived" when the proof never started [5.3, 7.4] | Separator ` @@ `; copies every RTL file; reports ERROR |
| First mutation runs "all survived" [4.5, 7.4] | Found by a spot check and by the run time being too short to be real |

## E. What is not closed

- **OPEN** One mutant of the WCK training sequencer proof (channel 1's finish flag not cleared at the start of a check) [13.4].
- **OPEN** One mutant of the command-path proof (`pre_want_no_debt`, the opportunistic PRECHARGE ALL when a refresh is owed): a performance step no safety property depends on [17.4].
- **LIMIT** No proofs at default or real-size parameters (tREFI 2848, tRFC 98, tRP 18; tFAW, t32AW); no unbounded proof of the whole command path, of the training sequencer, or of the 32-activate window [4.7, 6.1, 7.5, 13.2, 17.5].
- **OPEN** Eight mutants of the top (`x_cmd_priority`, `power_obs_cmd_wrong`, `encoder_abi_param`, `train_start_no_need`, `train_start_no_init`, `train_done_select`, `power_en_ignores_init`, `ref_due_threshold`) are not killed by the 14-cycle proofs; reasons in `formal/ctrl_top/mutants_not_killed.txt` [19.3]. `x_cmd_priority` is argued unobservable (the sources never overlap), not proved.
- **LIMIT** Top-level proofs are bounded (14 cycles; 16 and 26 for three configs) at small parameters, with no unbounded proof and no run at defaults [19.4].
- **LIMIT** Command-path sequences deeper than about 20 cycles are not covered [17.5].
- **WEAKENED** The two checks listed in section B (1.6, 1.9).
