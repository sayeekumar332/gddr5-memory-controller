# Verification log: mismatches found and corrected (2026-12-04)

This log records, for the power-manager integration, the WCK2CK training sequencer and its integration, every case where something did not match what was expected, how it was found, what the cause was, and what was changed. Entries come from the test and mutation-run output of the work. Nothing here is a measured performance figure.

Cause key: **TEST** = the test or model was wrong; **RTL** = the design was wrong; **TOOL** = build, lint or script problem; **SPEC** = datasheet reading; **WEAKENED** = a check was removed or loosened (listed so nobody mistakes it for a fix).

## 1. Power manager: top-level and wrapper integration

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 1.1 | A sized hex literal (with an apostrophe) passed through `make -P` broke the shell quoting | Build error | TOOL | Pass decimal values in `-P` parameters |
| 1.2 | Verilator `PINCONNECTEMPTY` on `.all_idle()`; then a wire declared after its first use failed under iverilog | Lint and simulator errors | TOOL | Use a named wire; use `c_all_idle` directly and drop the duplicate |
| 1.3 | Power-module reference model off by one cycle at the power-down/self-refresh dwell mark | Cycle-by-cycle comparison failed | TEST | The RTL loads its counter at the DRAIN decision; the model now marks the entry cycle as c+1 |
| 1.4 | Coverage assertions failed for the configs with training enabled and for a busy bus | Assertion failures | TEST | Coverage edges now depend on `TRAIN_EN`/`TRAIN_PD`; bus probability lowered |
| 1.5 | The first top-level run on `_a` and `_b` showed `busy` low in a low-power state (cycle 168) | Assertion | TEST | The check window stayed open after the power module returned to ACT with no traffic; limited to a window after the exit |
| 1.6 | "Refresh debt 1 in self-refresh" (cycle 16670, entry 16405) | Assertion; traced with a per-cycle log (debt fell at the exit REFRESH and rose again at the next entry) | TEST | The check ran against a stale mode. **WEAKENED:** the self-refresh debt check and the power-down debt bound were removed from the system test, not rewritten |
| 1.7 | Mutation run script printed `NOCHANGE:` | Output | TOOL | I had started it without a mutation argument; re-ran with the 8 mutations |
| 1.8 | Mutant `obs_cmd` tied to NOP survived on config `_a` | Mutation run | TEST gap | Config `_b` (`TRDSRE=40`, `TWRSRE=60`) catches it; both configs are now in `make all` |
| 1.9 | Hynix `long_self_refresh` saw only one self-refresh at 1.35 V / 800 ps | `make all` failure | TEST | **WEAKENED:** the assertion is `>= 2` for short refresh intervals and `>= 1` for the slow config |
| 1.10 | Earlier mutants: first run left survivors (`ref_sync`, due threshold, `busy`) | Mutation run | TEST gap | Added the busy-with-no-requests test, long self-refresh test and the debt checks; all caught after the changes (the `.en(1'b1)` mutant is judged equivalent, because init NOPs keep `obs_valid` high) |

## 2. WCK2CK training sequencer (unit level)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 2.1 | First draft of the channel check logic mixed run counters and direction flags | Re-read before simulating | RTL (draft) | Rewrote with separate early and late counters |
| 2.2 | Verilator `WIDTHTRUNC` in the wait helper and `UNSIGNED` constant compare for `BACKOFF = 0` | Lint | RTL | Typed the helper input; guarded the back-off limit |
| 2.3 | `never_aligns` failed: "back-off after a failed sweep" | Config `_b` | TEST | Channel 1 legitimately backs off; only the failed channel is checked |
| 2.4 | Step spacing was `SETTLE+3`, not `SETTLE+2`, in runs with a false late reading | Config `_c` | TEST | A false late reading costs sample cycles; spacing is exact without glitches and a lower bound with them |
| 2.5 | PLL-reset-to-exit gap of 1 cycle with `TMRD = 2` | Config `_d` | RTL | The gap after the PLL reset is now `max(TLK, TMRD)` |
| 2.6 | Mutation run: 36 mutants, 11 survived at first | Mutation run | TEST gap | Added a hand-derived cycle-exact schedule (it matched the RTL on its first run), failure-timing and MRS-count checks, stuck-late and mixed-reading tests, and the fix-MRS timing check. Remaining survivors (3) are equivalent: `ld` n>0 vs n>1, and two redundant resets of the late counter |
| 2.7 | Datasheet text: the two channels are swept **independently** (Example 1) | Reading section 3.3 | SPEC | Two channel instances with their own step outputs; each reports its own result |
| 2.8 | MR3 bit positions | Figure 27 | SPEC | Confirmed A4 = training, A3 = WCK23 invert, A2 = WCK01 invert; the opcode index is `{inv23, inv01}` |
| 2.9 | The datasheet text gives no number for tLK | Searched the extracted text | SPEC | `TLK` is a parameter with a placeholder default, documented as such |

## 3. Training integration (top level and Hynix wrapper)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 3.1 | An `sed` replacement of `.drain(p_drain)` hit the power instance output port | iverilog elaboration error | TOOL | Restored the port and changed only the core connection |
| 3.2 | First system run: refresh-overdue flag during training (cycles 380 and 1380); no MRS ever issued | Per-cycle log of train request, trainer state, `all_idle` | **RTL** | Holding the scheduler while waiting for idle also blocked the PREALL that closes banks. Now `drain` while waiting, `hold` only during the run (`active`) |
| 3.3 | Race: a refresh issued in the accepting cycle could sit next to the first MRS | Design review after 3.2 | RTL | The trainer rechecks `all_idle` one cycle later (`S_CONF`) while `active` is high; unit test `idle_recheck` added |
| 3.4 | "enter inside a run" | System test | TEST | The inversion fix is a second enter-form write; the checker now allows exactly one, with a changed value |
| 3.5 | "command 1 cycle after the exit, tMRD 3" | System test | TEST | The test used the done time, not the exit MRS time |
| 3.6 | `idle_training`: busy low at 267 to 271 | System test | TEST | The window spanned the idle gap between two runs; checked per run |
| 3.7 | Unit test `active` check failed on the recheck cycle | Unit run | TEST | The test sampled one cycle late |
| 3.8 | First mutation run on the integration: 7 of 25 mutants survived (power-request gating x2, `busy`, trainer `active`, wrapper tMRD, PLL enable, PLL-reset opcode) | Mutation run | TEST gap | Added: low-power requests during a run (CKE# must stay low), a no-traffic busy test, an `active` check; and independent expectations for the wrapper (tMRD from 4 ns and `TCK_PS`, PLL-reset value from the init table) because the first version read the mutated parameter back from the instance (a circular check). All 7 are now caught |

## 4. Formal proofs of the all-bank refresh scheduler (2026-12-06)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 4.1 | The yosys-slang front end (Yosys 0.71) stopped with "thread constructor failed" | First run | TOOL | Pass `-j 1` to `read_slang` |
| 4.2 | The same front end rejects `\|->`, `\|=>`, `##`, `[*N]`, `disable iff` and sequence covers ("unsupported SVA feature"); immediate assertions and boolean `assert property` are accepted | One-construct-at-a-time test | TOOL | Properties are written as boolean immediate assertions; the classic Verilog front end is enough, so slang is not needed |
| 4.3 | `sby` task lines with several tags (`a b: line`) were read as Yosys commands | First BMC run | TEST | Declared the tags in `[tasks]` and used one tag per line |
| 4.4 | Current SymbiYosys with Yosys 0.33 failed with `KeyError: 'asserts'` after the PDR engine returned | First PDR run | TOOL | Use the `yosys-0.33` tag of SymbiYosys |
| 4.5 | First mutation run: all 17 mutants "survived" | Spot check of one mutant by hand | TEST | A failing PDR proof ends as "returned FAIL" with an ERROR status; the script only looked for `DONE (FAIL`. It now looks for both. Rerun: 17 of 17 killed |
| 4.6 | One mutation pattern did not match the RTL; two mutants were the same edit | Script output (`NOCHANGE`) and review | TEST | Fixed the pattern, removed the duplicate |
| 4.7 | A PDR run at the SK hynix defaults (tREFI 2848, tRFC 98, tRP 18) did not finish in ten minutes | Timed run | LIMIT | Not claimed; the unbounded proofs are for the small parameter sets in `formal/README.md` |

## 5. Formal proofs of the per-bank state machine (2026-12-06)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 5.1 | First mutation run: 4 of 25 bank FSM mutants survived | Mutation run | TEST gap | Three were tRC mutants (`act_ignores_trc`, `trc_not_loaded`, `refpb_ignores_trc`): in the first three configs tRC is never larger than tRAS plus tRP, so the tRC gate never binds. Added config d (tRC 10, tRAS 3, tRP 2); all three are now killed |
| 5.2 | The fourth survivor (`act_keeps_cpre`) | Analysis of the mutant | EQUIVALENT | `c_pre` is already 0 whenever a row closes (PRECHARGE and auto-precharge both need it 0), so clearing it at ACT changes nothing; removed from the list and noted in `mutants.txt` |
| 5.3 | The mutation tool stopped with a `ValueError` | First run of `formal/mutate.py` | TOOL | The `\|` separator in the mutant file clashed with `\|\|` in the RTL text; the separator is now ` @@ ` |
| 5.4 | With the one-command-per-cycle assumption removed, bounded checking fails at step 3 on `state` | Experiment in a scratch copy | CONTRACT | `act` and `refpb` strobed together are both accepted (both legal in an idle bank) and the bank ends in the refresh state with a row marked open. The assumption is part of the module's contract and is kept, stated in `formal/README.md`; the RTL is unchanged |

## 6. Formal proofs of the activate window (2026-12-06)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 6.1 | Bounded runs of three configs did not finish in ten minutes at 30 steps (z3, nine runs in parallel) | Timed run | TOOL / LIMIT | The unbounded PDR proofs finish in about a second, so the bounded depth was cut to 14 (8 for the 4-slot config, which still took over five minutes at 14). Real tFAW and t32AW sizes are not proved |
| 6.2 | A mutant that scans the slots in the opposite direction survived | Mutation run (checked on its own) | EQUIVALENT | It loads a different free slot but `full` behaves the same; listed in `mutants.txt` as not counted. The other 10 mutants are all killed |

## 7. Formal proofs of the cross-bank timing tracker (2026-12-06)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 7.1 | The z3 cover run and bounded runs did not finish in 280 s, even at 12 to 14 steps | Timed runs | TOOL / LIMIT | Bounded runs use the abc bmc3 engine (5 to 20 s at 25 steps). Reachability is shown by tasks that assert a condition never happens and are expected to fail (`reach_1`..`reach_11`) |
| 7.2 | `reach_6` (tFAW window full) passed, meaning unreachable, in the first configuration | Reachability task | TEST gap | tFAW 7 with tRRDS 2 never binds: four ACTIVEs take 8 cycles. tFAW raised to 11 in configs a to c; the window now fills |
| 7.3 | A failing abc run ended as ERROR, not FAIL | Reachability and earlier PDR runs | TOOL | SymbiYosys replays the counterexample with yices, which is not installed. Added `aigsmt z3` to the other proof files; the timing file uses `aigsmt none` because the replay takes minutes there |
| 7.4 | First timing mutation run: 21 of 21 mutants "survived" in four minutes | Run time too short to be real | TEST (tool) | `formal/mutate.py` copied only the mutated RTL file, and the proof also needs `gddr5_act_window.v`, so the proofs never started. The tool now copies every RTL file the proof lists and reports a run that neither passes nor fails as ERROR. The earlier bank FSM, refresh and activate-window runs used single-file proofs and were not affected |
| 7.5 | The mutant that removes the t32AW check survived all five unbounded proofs | Mutation run | TEST gap | None of the unbounded configurations fills the 32-activate window. Added config f (t32AW 34) with a 40-step bounded run, which kills it. An unbounded run of config f did not finish in 280 s and is not claimed |

## 8. Formal proofs of the request FIFO (2026-12-06)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 8.1 | Bounded runs were far slower than the unbounded proofs: z3 took about 200 s for a two-entry FIFO at 24 steps, and abc bmc3 did not finish for five entries at 30 steps | Timed runs | TOOL / LIMIT | Removed the bounded tasks; the unbounded PDR proofs finish in 0 to 21 s and cover every depth tried |

No mismatch with the RTL was found, and all 16 mutants were killed on the first run.

## 9. Formal proofs of the command and address encoder (2026-12-06)

No mismatch with the RTL was found, and all 32 mutants were killed on the first run (31 by `prove_a`, the mutant that counts the shared A12/A13 pin in the inversion mask by `prove_b`, the configuration without that pin).

## 10. Formal proofs of the WCK2CK phase channel (2026-12-07)

No mismatch with the RTL was found. All 35 mutants were killed. Two more were not listed because they are equivalent: the late-sample count `cl` is cleared in `C_SW` on an early sample and again in `C_STP` (and by `go_sweep`), so removing either clear alone changes nothing; each was run and survived. Removing both is a listed mutant and is killed by `prove_b`.

## 11. Formal proofs of the address map (2026-12-07)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 11.1 | With MODE 1 and COL_W 2 the proof failed, and Yosys warned "Range [2:1] select out of bounds" | The smallest-size configuration | RTL LIMIT | The header says COL_W must be at least 2, but the interleaved column is `{addr[COL_W+3:6], lo}`, which needs COL_W of at least 3; at 2 the select is reversed and the column is wrong. The configuration was changed to COL_W 3 and the limit is recorded in `formal/README.md`. The RTL header is not edited in this change; the controller uses COL_W 7 |

All 15 mutants were killed.

## 12. Formal proofs of the per-bank refresh scheduler (2026-12-07)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 12.1 | The z3 cover run did not finish in 280 s once a full 16-bank set had to complete | Timed run | TOOL / LIMIT | The two deep covers became `reach` tasks run by abc pdr, which finds them in 2 to 3 s; the shallow covers stay in `cover_a` |

No mismatch with the RTL was found. All 33 mutants were killed. One more was equivalent and is not counted: `any_pend` in `ref_need_pre` is redundant, because `r_pending` is refilled the moment it would become empty and is never zero.

## 13. Formal proofs of the WCK2CK training sequencer (2026-12-07)

| # | What did not match | How it was found | Cause | Correction |
|---|---|---|---|---|
| 13.1 | The first run of the proof failed at step 4 on the `busy` rule: the wrapper saw no request after a reset while the module did | Replay of the counterexample | TEST | The wrapper kept the old value of `start` through the reset, so a `start` already high at reset gave no rising edge there; the module clears its copy in reset and sees an edge. The wrapper's copy now clears in reset too |
| 13.2 | The unbounded proofs (abc pdr) of configs a, e and f did not finish in 280 s | Timed runs | TOOL / LIMIT | Replaced by bounded proofs (abc bmc3, 60 or 80 steps); the reach tasks use abc pdr, which finds each condition in under 7 minutes |
| 13.3 | Seven of the 39 mutants survived the first mutation run (tasks c, e, a) | Mutation run | TEST gap | None of those three configurations has TMRD of 3 or more, TLK below TMRD, or free detectors with CONFIRM 2. Configs b, d and f were added to the mutation run, which killed five of them. A sixth (the reset value of the inversion bit) showed that the wrapper did not check reset values; a reset check was added and kills it |
| 13.4 | One mutant still survives: channel 1's finish flag is not cleared when a check starts | Mutation run | TEST gap | Not closed; see formal/README.md. It is not counted among the killed mutants |

No mismatch with the RTL was found. 38 of 39 mutants are killed.

## 14. Formal proofs of the power-down and self-refresh manager (2026-12-07)

No mismatch with the RTL was found. All 47 mutants were killed on the first run.

## 15. Formal proofs of the power-up sequencer (2026-12-07)

No mismatch with the RTL was found. All 37 mutants were killed; one of them needed its text corrected after the first run, because the mutation line did not match the RTL and so changed nothing.

## 16. Formal proofs of the command scheduler (2026-12-07)

No mismatch with the RTL was found. All 35 mutants were killed on the first run. The proofs use the full port widths (no reduced parameters), because the scheduler holds one request and no counters.

## 17. Formal proofs of the whole command path (`gddr5_ctrl_core`) (2026-12-08)

The core was checked as a whole, not against a copy of itself: a monitor on the observation ports keeps its own counters for the same-bank and cross-bank timings, refresh, bus ownership and the request-to-command path (`formal/README.md`). The proofs are bounded (`abc bmc3`, 20 to 22 cycles) and run with small timings, in 16 configs plus 9 reach tasks; the unbounded engine was not tried on this design.

- 17.1 Two failures at the first run of the auto-precharge configs were an off-by-one in the monitor's auto-precharge start (the RTL starts the precharge on the cycle the counter reaches zero); the monitor was fixed, the RTL was not changed.
- 17.2 A first request-progress check failed on the unmutated design because its stall counter did not restart on a back-to-back request; this was a bug in the check, fixed.
- 17.3 The first set of configs missed three wiring faults because refresh was not reached within the bound, the timings were too uniform, or no check existed for them. Configs and checks were added until each was killed: fast refresh (`bmc_r`), a refresh deadline with long precharge after reads (`bmc_t`), tRC longer than tRAS plus tRP (`bmc_u`), tPPD longer than a row reopen (`bmc_v`), tRFC longer than the per-bank refresh (`bmc_w`), long tRRD (`bmc_y`), drain progress (`bmc_z`), no command while `hold`, and the pins compared with a second encoder.
- 17.4 38 mutants of `gddr5_ctrl_core.v` were counted: 37 killed, 1 surviving (`pre_want_no_debt`, the opportunistic PRECHARGE ALL when a refresh is owed; a performance step that no safety property or deadline depends on). Seven more are equivalent and are not counted: three only matter if `ext_valid` came without `hold`, which the stated contract excludes (the external-command priority over refresh and the scheduler is therefore proved only under that contract), and four are shown equivalent by the other signals (see `mutants.txt`).
- 17.5 Limits: no unbounded proof of the whole core; sequences deeper than about 20 cycles are not covered; the default timings were not proved.

## 19. Formal proofs of the host-facing top (`gddr5_ctrl_top`) (2026-12-11)

The top was checked with a separate address map, a model queue of accepted requests and a monitor on the command bus, with all host and control inputs free (see `formal/README.md`). No mismatch with the RTL was found.

- 19.1 The first init `busy` check used `cmd_valid`; it failed the unmutated design because the sequencer drives NOP while idle. The check was changed to `INIT_EN && !init_done && reset_dev_n`. This was a bug in the check, not in the RTL.
- 19.2 Of the 44 wiring mutants, the first set of checks left several alive. Each was closed by a check or config, not by editing the mutant: `hold` ignored, `busy` and refresh debt during init, training-window refresh and PRECHARGE ALL, refresh debt in self-refresh, bounded power-down progress, CKE# in power-down and self-refresh, SRE reaching the bus (with the bank closed and after read and write recovery), the trainer's address, bank and bank-closed start, no power entry during training or before init, bounded training progress (16 cycles; a run at 22 cycles was too slow and was not completed), and XOR mapping enabled in `bmc_b`. Two of these first ran against a baseline that had not finished; they were re-checked on the final baseline.
- 19.3 36 of 44 mutants are killed. 8 are not (`formal/ctrl_top/mutants_not_killed.txt`): six change behaviour deeper than the bound, `encoder_abi_param` is only visible at the pins (proved in `cmd_enc`), and `x_cmd_priority` cannot be seen because the command sources never overlap by design (argued, not proved).
- 19.4 Limits: bounded proofs (14 cycles; 16 for `bmc_g`, 26 for `bmc_c` and `reach_7`) at small parameters; no unbounded proof; the default parameters were not run; the Hynix wrapper was not proved.

## 20. pyuvm environment on the top (2026-12-11)

`tests_pyuvm/` drives `gddr5_ctrl_top` with host read and write requests (sequences), observes the command pins, checks them in a scoreboard that reuses the independent bank, timing and pin models of `tests_cocotb`, and samples functional coverage (cocotb-coverage) on requests (kind, bank, row closed/hit/miss, FIFO level, crosses) and on cycles (command class, backpressure, hold while busy, ABI).

- 20.1 All eight tests pass with 0 scoreboard errors; `closure` reaches 100 % of the listed bins on the default parameters and on four more configs (MAP_MODE 0, XOR with auto-precharge, FIFO depth 1 and 3 with the small timings). The percentage is over the bins listed in `uvm_coverage.py` only.
- 20.2 Mutation check with the 36 wiring mutants of the formal proof: 15 killed, 21 survive. Every survivor is in init, power-down, self-refresh or training behaviour, or in their interaction with the host path. The environment does not drive those features (INIT, power and training are off in the tested configs), so these survivors are a stimulus gap, not a checker proof. The formal proof of the top covers them (section 19).
- 20.3 Limits: one host agent; no data path; no DRAM model; Icarus only; not in CI yet.
- 20.4 Lifecycle layer (2026-12-15, `tests_pyuvm/uvm_life.py`): sequences for power-up (`init_start`), random power-down and self-refresh requests, and training requests (also around self-refresh and power-down), with a delay-line model answering the phase detectors. The checker compares power-up cycle by cycle with the `InitModel` of `tests_cocotb`, applies the low-power protocol rules and the training run rules of the cocotb top tests, checks the device pins against the encoder reference, and checks that every accepted request completes. Per-command bank and timing legality is not checked in these configurations (the request-level scoreboard is not used there). All scenarios pass with 0 errors on the six cocotb parameter sets; `life_closure` reaches 100 % of the listed `top.life.*` bins (needed sparse host traffic to see requests accepted during self-refresh and during a training run).
- 20.5 Mutation check again with the lifecycle runs: 32 of 36 killed (was 15). Survivors: `busy_no_init`, `drain_no_train`, `power_req_ignores_train`, `power_sr_ignores_train`. An earlier run of the script that showed no change was caused by a bug in the script (lifecycle runs not in the list), fixed before these numbers.
- 20.6 Survivors closed (2026-12-15): scenarios `train_power_req` (pd/sr request just after a training request), `train_busy` (training under back-to-back traffic; the checker now requires that no ACTIVE, READ or WRITE is issued more than 4 cycles after a training request until the run starts) and `init_quiet` (power-up without host requests, so only the sequencer keeps busy high). Full check: 36 of 36 killed. The 4-cycle bound is the pipeline latency of the drain observed to hold in the passing configs, not a figure from the datasheet.

## 21. Synthesis checks (2026-12-14)

`synth/` synthesizes four configurations with Yosys, proves each generic netlist equivalent to the RTL, maps it to Nangate45, times it with OpenSTA and runs the pyuvm closure test on the generic and the mapped netlists (results in `synth/README.md`).

- 21.1 `equiv_induct` first left 111 unproven cells. Cause: Yosys FSM recoding changed the bank state encodings (**TOOL**); fixed with `synth -nofsm`.
- 21.2 Two cells were still unproven (`all_idle`). Cause: wires with no load in the top default (power block off) are removed in the netlist, so there was nothing to compare (**TEST**, in the flow); the RTL side is now cleaned with `opt_clean -purge` before the comparison. The core alone had no unproven cells.
- 21.3 Mapping failed `check -assert` with undriven wires until the library cells were read as black boxes (`read_liberty -lib`) (**TOOL**).
- 21.4 The first timing run showed -34.5 ns at 2 ns: ABC had inserted no buffers and one flip-flop drove a very large fanout. With an ABC driving-cell and load constraint the same design needs about 6 ns (**TOOL**).
- 21.5 The pyuvm BFM read DUT parameters from the simulator, which a netlist does not have. It now falls back to the RTL defaults plus `NETLIST_PARAMS` (**TEST**).
- 21.6 Result: all four configurations pass the checks; `hynix_full` and `core_default` do not meet the arbitrary 7.0 ns period (-0.12 ns and -0.55 ns). Limits are in `synth/README.md`.

## 23. Data path, phase 1 (2026-12-15)

`rtl/gddr5_datapath.v` (write queue, DQ timing, read return) and `rtl/gddr5_ctrl_data.v` (generated wrapper around the unchanged `gddr5_ctrl_top`). Tests: `tests_cocotb/test_data.py` with the device model `tests_cocotb/dram_model.py`, three configurations.

- 23.1 First run: write queue overflow and underflow flags. Cause: the write queue had the depth of the request FIFO, but the scheduler holds one more request after it leaves the FIFO (**RTL**, in the new module). Fixed: `DATA_DEPTH = FIFO_DEPTH + 1`.
- 23.2 All 4 tests pass on 3 configurations after that; the device model reports no errors (open rows, data windows, shared DQ bus) and the host-side dictionary matches every returned word.
- 23.3 Checks that the tests can fail: 9 deliberately broken copies of the datapath were run on the three configurations. All 9 fail at least one configuration; two (read or write with auto-precharge not recognised) fail only the configuration with auto-precharge, as expected. This is a spot check of the tests, not a mutation score.
- 23.4 Synthesis: `data_small` (`FIFO_DEPTH=4`, `DATA_DEPTH=8`) in `synth/configs.txt`: 0 check problems, no latches, netlist equivalent to the RTL (about 8 minutes; Yosys 0.33). Not mapped or gate-simulated. Two power-of-two depths are used on purpose: with `FIFO_DEPTH=3` (request FIFO of 3) and with `FIFO_DEPTH=2` (write queue of 3) the equivalence check left unproven cells, because the memory read mux of a non-power-of-two FIFO has undriven out-of-range entries in the reference netlist (**TOOL**, not a design fault; the FIFO has its own formal proofs for those depths).
- 23.5 Limits: write masks, DBI, CRC/EDC and training data are not included; the timing convention is cycle level, not pin accurate; no formal proof for the data path (pyuvm layer: section 24); the device model does not check command timing.

## 24. pyuvm layer for the data path (2026-12-15)

`tests_pyuvm/uvm_data.py` and the data hooks of the BFM drive `gddr5_ctrl_data` with host words, attach the pure-Python device model (`DramCore` of `tests_cocotb/dram_model.py`, shared with the cocotb tests) to the DQ pins, and check the data path cycle by cycle.

- 24.1 Checks: write halves on `dq_wdata` exactly at T+1+WL and T+2+WL (low half first) of each column command; `r_valid` and the assembled word exactly at T+3+CL; `wlevel` equals the accepted writes not yet issued; no data outside the windows; error flags stay low; at the end every accepted request is consumed, reads returned equal reads accepted, and the device memory at each decoded (bank, row, column) equals the last word the host wrote there. Requests are paired with column commands in order.
- 24.2 Coverage (`top.data.*`): write bank, read bank (16 bins each), word pattern (zero, ones, other), read of a written-once, rewritten, unwritten and adjacent address, write run of 4 and read run of 4, read-to-write and write-to-read turnaround, two queued and full write queue. Percentages are over these bins only.
- 24.3 Tests `data_raw`, `data_pattern`, `data_run`, `data_mix`, `data_closure` on three configs (`DATA_A`; `UVMDATA_D` with small timings, WL 3, CL 6, FIFO depth 4; `UVMDATA_R` with refresh, where the lifecycle checker replaces the request plan). All 15 runs pass with 0 errors; `data_closure` reaches 100 % on all three. The cycle expectations matched the RTL on the first run.
- 24.4 Mutation check (`make -C tests_pyuvm` through `mutate.py data_mutants.txt` / `data_wrapper_mutants.txt`, running `data_closure` on the three configs): `gddr5_datapath.v` 13 mutants, 11 killed; `gddr5_ctrl_data.v` 4 mutants, 3 killed. The 3 survivors are equivalent by argument, not by proof: `write_pop_ignores_valid` and `read_ignores_valid` drop the `cmd_valid` term, but the scheduler drives NOP whenever it has no command and refresh, extended and training commands are always valid, so no write or read code appears on `cmd` without `cmd_valid`; `cmd_from_wrong_signal` feeds the datapath `req_done`, which is high exactly when a column command issues, and only column commands matter to it.
- 24.5 Limits: same as 23.5 (no masks, DBI, CRC; cycle-level convention; no formal proof of the datapath); the device model does not check command timing, the existing scoreboards do; Icarus only; not in CI.

## 25. Data path: DBI and CRC/EDC (2026-12-15)

`gddr5_datapath.v` encodes write data and decodes read data with data bus inversion and checks the EDC CRC of writes and reads (JESD212C.01 7.11, 7.12; parameters `WDBI`, `RDBI`, `CRC_W`, `CRC_R`, `CRCWL`, `CRCRL`, all off by default). Details and the interpretation choices are in `rtl/gddr5_datapath_README.md`. Write masks are not part of this step.

- 25.1 Independent reference: `tests_cocotb/gddr5_edc.py` (DBI, CRC-8, EDC bit order) written from the text of 7.11 and 7.12. Its CRC was compared once with the standard's 72-bit example function on 2000 random inputs (the example is not copied into the repository): identical.
- 25.2 Device model: applies DBI, computes the CRC of the bus data, returns it on EDC at WL+CRCWL (write) and CL+CRCRL (read); `faults` flips bits in write words, read words and both EDC directions. cocotb `data` tests (now 6, with `dbi_patterns` and `crc_faults`) pass on 7 configurations (`_a` to `_g`: DBI off or on, CRC off or on, CRCWL/CRCRL 8/3, 7/0, 14/4, small timings, refresh, FIFO depth 1). `test_datapath_unit.py` (module alone) passes on two parameter sets.
- 25.3 pyuvm: the scoreboard expects the DBI-encoded halves and `dq_wdbi`, and (with both CRCs on) the exact `crc_werr` / `crc_rerr` pulse cycles for the injected read-word, write-EDC and read-EDC faults. All 5 data tests pass on 7 configurations (A, D, R with DBI and CRC off; E, DC, NC, RC with them on); `data_closure` reaches 100 % of the listed bins on all of them (the new bins: DBI inversion mix, bytes with exactly four and five zeros, the three fault kinds).
- 25.4 Finding (**design limit**, not a test fault): with a small CL and a large CRCWL a write EDC burst and a read EDC burst can fall in the same cycle in real traffic. The first pyuvm run of the CRC-without-DBI configuration (WL 3, CL 6, CRCWL 10, CRCRL 2, `TW2RS` 6) showed it (`err_edc_clash`, then a false CRC error). The controller's spacing parameters do not include the EDC bus. `err_edc_clash` reports it; the condition and the spacing that avoids it are in the data path README; that configuration now uses `TW2RS` 8 and `TW2RL` 10. With the default latencies and with the 14 / 4 corner case it cannot happen.
- 25.5 Mutation check (`tests_pyuvm/mutate.py`, which now first checks that a mutant compiles; a mutant that does not elaborate is not counted): 31 new mutants of `gddr5_datapath.v` (DBI threshold, polarity and halves; CRC seed, polynomial, bit order and DBI position; EDC half, bit and lane order; pipeline depths; error flags; overlap flag) all 31 killed; the 13 mutants of phase 1 all 13 killed (the two `cmd_valid` ones only by the unit test); the 4 mutants of `gddr5_ctrl_data.v` 3 killed; `cmd_from_wrong_signal` survives, equivalent by argument as in 24.4. The overlap-flag mutants and the two `cmd_valid` mutants of phase 1 are only seen by the unit test `test_datapath_unit.py` (stale `cmd` while `cmd_valid` is low); the system-level tests never produce an overlap with the chosen parameters.
- 25.6 Synthesis: new configuration `data_dbi_crc` (DBI both ways, CRC on, CRCWL 7, CRCRL 0; `FIFO_DEPTH=4`): 0 check problems, no latches, netlist equivalent to the RTL (about 18 minutes). The first run left two unproven cells: top bits of two issue-marker shift registers that nothing used (a dangling tail, **RTL**); the registers are now sized to the bits used, and `data_small` was re-run with the same result.
- 25.7 Limits: the EDC bit order (`X(i)` = CRC bit `i`, `X0` first) is an interpretation of Figure 72; the hold pattern is not checked; DC DBI only; no retry on a CRC error; corrupted write words are injected in cocotb only; no formal proof of the data path; the CRC and DBI logic is combinational over 256 bits and was not timed.

## 26. Write masks, step 1: encoder mask cycles (2026-12-17)

`gddr5_cmd_enc.v` gets two inputs, `mask_valid` and `mask[15:0]`. A cycle with `mask_valid` is a NOP whose address pins carry write-mask bits (JESD212C.01 7.8, Tables 19 and 22); `mask_valid` together with `cmd_valid` gives DESELECT and `cmd_err`. Nothing issues mask cycles yet: the core ties both inputs low, so existing behaviour is unchanged. Design note: `docs/write-mask-design.md`.

- 26.1 Mapping: `mask` bit `g*8 + b` is group `g`, beat `b` (1 = inhibit). Group 0 is on A10 A9 BA0 BA3 (beats 0..3) and A0..A3 (beats 4..7); group 1 on BA2 BA1 A11 A8 and A4..A7. Which bytes form a group in which cycle (WDM: two byte pairs; WSM: byte 0 and 2, then 1 and 3) is the scheduler's job in a later step. ABI applies as to any address cycle (JESD212C.01 4.2; datasheet 2.2).
- 26.2 Checks: cocotb `mask_cycles` (a reference written from the pin lists of the tables, 308 masks, each with ABI off and on, and each mask bit alone) and `mask_with_command_is_error`; formal `cmd_enc` (four configurations, mask-cycle pins and the error case, two new covers); `make sim` and the encoder testbench unchanged and passing.
- 26.3 Mutation check: 9 new mutants of the mask code (swapped or misplaced pin assignments, command pins, missing error); all 41 mutants of `gddr5_cmd_enc.v` killed.
- 26.4 Also run after the change: `ctrl_core` and `ctrl_top` formal `bmc_a` pass and `reach_1` is reached as expected; cocotb `ctrl_top` 4/4 and `hynix_a` 4/4 (after removing a stale `sim_build_hynix_a`). The remaining `ctrl_core`/`ctrl_top` tasks were not re-run for this step because the encoder instances there tie the new inputs low; they must be re-run when the scheduler changes (step 2).
- 26.5 Limits: no scheduler, FIFO or host port yet; no device model support for masks; the encoder is checked at the pin level only.

## 27. Write masks, step 2: scheduler, request FIFO, host port, bus blocking (2026-12-17)

New parameters `WMASK_EN` (default 0) and `MASK_FORCE_WSM` (default 0); new host port `h_wmask[31:0]` (bit `beat*4 + byte lane`, 1 = inhibit) and output `mask_busy`. With `WMASK_EN` 0 the port is ignored and the request FIFO stays 26 bits wide.

- 27.1 Class choice (`gddr5_sched.v`): a mask of zero issues WOM (WOMA with auto-precharge); otherwise WDM (WDMA) when byte 0 equals byte 1 and byte 2 equals byte 3 in every beat and `MASK_FORCE_WSM` is 0, else WSM (WSMA). The mask travels in the FIFO with its request (32 more bits per entry with `WMASK_EN` 1).
- 27.2 Mask cycles (`gddr5_ctrl_core.v`): the command is at cycle T; `mask_busy` is high at T+1 (WDM) or T+1 and T+2 (WSM). The encoder gets the mask in those cycles (WDM {byte 2, byte 0}; WSM first cycle {byte 2, byte 0}, second {byte 3, byte 1}). `mask_busy` blocks the scheduler, refresh and single-bank precharge. External commands (init, power, training) are not gated: after a write the banks are not idle, so none of them can issue then; this is not assumed in the proofs, formal asserts `mask_busy` implies no command.
- 27.3 Formal: `sched` prove_c, prove_d, prove_e (unbounded) pass, reach_7 and reach_8 reach a WDM and a WSM; `ctrl_core` bmc_k, bmc_l, bmc_m, bmc_n pass, reach_10 and reach_11 reached; `ctrl_top` bmc_j, bmc_k, bmc_l, bmc_m pass, reach_10 and reach_11 reached. These are bounded proofs, as before. Regression with `WMASK_EN` 0: `ctrl_core` bmc_a, b, c, d, e, p..z (14 more) and `ctrl_top` bmc_a..i pass (22 in the final run) and reach_1..9 are reached as expected.
- 27.4 Simulation: the full `make cocotb` run passes (every config, 0 failures); cocotb `ctrl_top` with `WMASK_EN` 1 (tag `_wm1`) 6/6 and with force-WSM, auto-precharge, small timings and FIFO depth 3 (tag `_wm2`) 6/6; the tests `masked_writes` and `masked_writes_hold` check the class, the mask-busy cycles (no command) and the mask pins against a reference. Mutation: sched 8 new mutants, all killed; some existing core and top mutant texts were updated to the new RTL lines.
- 27.5 Synthesis: new config `mask_small` (top, `WMASK_EN` 1, FIFO depth 4) synthesizes with 0 check problems, no latches and an equivalent netlist (`top_default` is still equivalent too); it is mapped but not gate-simulated because the pyuvm closure does not drive a mask yet.
- 27.6 Limits: no device model applies a mask yet, so no data-level masked-write check exists; no cocotb test combines masks with refresh (formal does); datasheet tCCDL (3 tCK) and the NOP/DESELECT choice in mask cycles (NOP is used) are unchanged open items.

## 28. Write masks, step 3a: device model and data-level tests (2026-12-18)

The behavioural device (`tests_cocotb/dram_model.py`) now applies write masks, so a masked write can be checked on the data it stores, not only on the pins.

- 28.1 Model: after a WDM / WDMA command the next cycle, after a WSM / WSMA the next two cycles, are mask cycles. The model decodes them from the pin lists of the tables (`test_cmd_enc.MASK_PINS`, ABI undone), not from the RTL; a command or DESELECT in a mask cycle, a mask cycle taken twice, or a write whose mask cycles are missing at its data are errors. A 1 keeps the old byte (the unwritten pattern for a word never written). The CRC and DBI are those of the bus data as sent.
- 28.2 Tests (`test_data.py`, run when `WMASK_EN` is 1): `masked_patterns` (19 fixed masks on a written word, class counts checked), `masked_unwritten`, `masked_mix` (500 random requests twice, with and without gaps, random masks of every class), `masked_burst` (back-to-back masked writes). The host keeps its own merged copy of every word; every read is compared with it.
- 28.3 Configurations (`make cocotb`): data `_m1` (default timings), `_m2` (small timings, refresh, DBI and CRC both ways, `MASK_FORCE_WSM` 1), `_m3` (FIFO depth 1, XOR map, auto-precharge, refresh on, CRC off). The full `make cocotb` run passes (102 test summaries, no failure).
- 28.4 Fault injection (tried by hand, not kept in the repo): swapping the two WSM mask cycles in the core and a model that ignores the mask each make four tests fail; using bytes 1 and 3 in a WDM does not fail, which is expected because a WDM is only chosen when byte 0 equals byte 1 and byte 2 equals byte 3.
- 28.5 Limits: masks with refresh are now also covered in simulation (`_m2` and `_m3` have refresh on), which closes the gap named in 27.6; mask cycles are NOP only, DESELECT in a mask cycle is flagged as an error by the model; the pyuvm layer, the BFM and the Hynix wrapper test do not drive masks yet (next PR).

## 29. Write masks, step 3b: pyuvm environment (2026-12-18)

- 29.1 What was added: the BFM drives `h_wmask` and samples `mask_busy`; `uvm_mask.py` (`MaskTracker`) is used by the request-level scoreboard and the lifecycle checker (so also with refresh): command class from the host mask (WOM, WDM, WSM, A suffix, forced WSM), `mask_busy` in exactly the 1 or 2 cycles after the command with no command on the bus, mask pins against `expected_mask_cycle`. The data scoreboard merges each masked write into its own copy of the word, expects reads to return the merged word, and compares the (address, mask) list the device model recorded with the host's. Coverage: `top.req.mask_class` and its cross with the row state, `top.data.mask_class`, `mask_size`, `mask_lane` (all 32 bytes), `mask_target`, `mask_then`; the bins are listed only when `WMASK_EN` is 1. Sequences `MaskClosedSeq`, `MaskSeq`, `MaskMixSeq`; test `mask`; `closure` includes them.
- 29.2 Runs (all pass, closure at 100 %): `make pyuvm` (16 runs, of which top `_w1`, `_w3`, `_w2` and `mask` are new) and `make pyuvm-data` (43 runs, 8 of them new: `mask` and `data_closure` on `_MA`, `_MR`, `_MC`, `_MQ`). The generic and the Nangate45-mapped netlists of `mask_small` pass the top closure (36 332 cycles, 2 104 requests, 0 errors, 100 % coverage; WOM 804, WDM 93, WSM 216 writes; OpenSTA is not installed in this environment, so no timing). The synthesis CI now also gate-simulates `mask_small`. cocotb on the Hynix wrapper with `WMASK_EN` 1 (`hynix_wm`, 6 tests) passes.
- 29.3 Mutation (`tests_pyuvm/mask_core_mutants.txt`, `mask_sched_mutants.txt`): 12 mutants of the mask code in `gddr5_ctrl_core.v` and 6 of the class choice in `gddr5_sched.v` are killed, all by the closures with masks. The first run left a WDMA mutant alive, which is why the top run `_w3` (auto-precharge, so WDMA) and the dense-refresh data run were added. Two further core mutants, `mask_not_blocking_refresh` and `mask_not_blocking_precharge`, survive (`mask_core_not_killed.txt`): with write-to-precharge spacing as in the standard, no refresh or precharge is ready in the one or two cycles after a write. I did not prove them equivalent for every timing setting, and did not run them through the formal mutation; formal `ctrl_core` bmc_n (masks, every timing at 1) asserts that nothing is on the bus in a mask cycle.
- 29.4 Limits: the pyuvm lifecycle scenarios (init, power, training) are not run with masks; the dense-refresh data run `_MQ` is the only one where refresh often meets a mask cycle; mask cycles are NOP only (DESELECT is an error in the model); a data-path run with every timing at 1 and masks on fails with data errors, so the regime where a refresh could be ready in a mask cycle is covered by formal only.

## 30. Address training, step 1: sequencer and special READ (2026-12-18)

JESD212C.01 5.2 (datasheet 3.2): the controller can train the address pins through an echo on DQ/DBI_n. This step adds the sequencer alone; it is not connected to the top or the Hynix wrapper yet (next step). Specification: `rtl/gddr5_addr_train_README.md`.

- 30.1 Encoder: new command `ADTRD` (code 20) puts READ pins on the command bus with `bank` and `addr[13:0]` as the address pins, unchanged. Checked in the encoder testbench, cocotb `cmd_enc` (reference built from the pin lists), and the `cmd_enc` proof (`prove_a`..`prove_d` pass, `cover_a` reaches all 26 covers). Three new mutants of the command are killed. The cocotb test of undefined codes had code 20 in its list; it now uses 19, 21, 25, 31.
- 30.2 Sequencer `gddr5_addr_train.v`: MRS to MR15 with the ADT bit, sweep of `NTAP` delay taps with up to `NPAT` patterns per tap (walking one, walking zero, two alternating), longest passing run, tap parked at its middle (`win_start + (win_len - 1) / 2`), `fail` and tap 0 when the run is narrower than `MIN_WIDTH`, exit MRS, `TMRD + TADZ`. The delay line is two outputs (`adt_zero`, `adt_step`); there is no PHY behind them.
- 30.3 Simulation: `tests_cocotb/test_addr_train.py`, 6 tests in 3 parameter sets (`make cocotb`, which passes in full). The device model has a passing window per address pin, stuck-at-0, stuck-at-1 and swapped pins, glitch taps, an echo that comes too late, and it checks the command order, every pattern, the exact number of READs, the step and zero pulses, the final tap, the reported window and `ok` / `fail`. The expected values come from a longest-run search and a Table 11 written again in the test. Hand-made mutants of the RTL (echo pin mapping, tie rule, MIN_WIDTH comparison, run reset, window centre, step at target, pattern count, TADZ, bank field of the READ, the A12/A13 compare mask) each make at least one test fail (the tie, MIN_WIDTH and run-reset mutants survived the first version of the tests, which is why `glitch_splits_window` and the exact-width case were added); the A12/A13 mask had a real bug (bits 13 and 12 were not the ones cleared) that only the `HAS_A12A13 = 0` configuration found, and it is fixed.
- 30.4 Formal (`formal/addr_train`, bounded, 130 steps, `bmc_a`..`bmc_d` pass; `reach_1`..`reach_4` reach `ok`, `fail`, `ok` with a tap above 0, and `ok` with an inner window): interface rules with a free echo, and the whole outcome of a run (ok, window, final tap, number of READs, steps and zero pulses) against a device model with a free window, one failing tap inside it, and an echo that is right only in the sampling cycle. Two wrapper bugs were found on the way (the expected zero-pulse count was reset in the wrong order; `all_idle` had to be high in two cycles, not in the enter cycle itself).
- 30.5 Mutation: 28 mutants of `gddr5_addr_train.v`; 27 are in `formal/addr_train/mutants.txt` and all 27 are killed by the proofs. The first runs left several alive; they showed that the device model needed an echo valid only in the sampling cycle (sample-delay mutants), alternating patterns for the echo mapping (`PAT_FIRST`, new parameter, default 0), a settle-time rule, and a window that can split into two runs (tie and run-reset mutants). One mutant (bank field of the READ taken from the wrong place) is still not killed by the proofs because the alternating patterns have the same value in both places; it is in `formal/addr_train/mutants_not_killed.txt` and is killed by cocotb.
- 30.6 Limits: bounded proofs of small sweeps (4 to 5 taps, 2 patterns), not of the 32 taps and 38 patterns of the defaults; ABI is off during training (the standard says it is effective and suggests training ABI_n too); `ENTER_OP` and `EXIT_OP` set only the ADT bit; `SAMPLE_DLY` and `TADZ` are cycle counts the integrator chooses, not derived from tADR and tADZ at a given clock; no PHY. Not connected to `gddr5_ctrl_top`, so no system-level test or pyuvm scenario of address training exists yet.

## 22. Notes

- `feature/refresh-integration` had no open pull request; the open timing-README pull request was checked against the unchanged `gddr5_timing.v` parameters and ports before it was merged.
- Mutation counts: the refresh scheduler proofs were checked with 17 mutants of `gddr5_refresh_ab.v`, all killed; the bank FSM proofs with 24 mutants, all killed (one more was equivalent); the activate window proofs with 10 mutants, all killed (one more was equivalent); the timing tracker proofs with 21 mutants, all killed (20 by the unbounded proofs, one by the bounded run `bmc_f`); the request FIFO proofs with 16 mutants, all killed; the command encoder proofs with 32 mutants, all killed; the WCK channel proofs with 35 mutants, all killed (two more were equivalent); the address map proofs with 15 mutants, all killed; the per-bank refresh proofs with 33 mutants, all killed (one more was equivalent); the WCK training sequencer proofs with 39 mutants, 38 killed and one surviving (see section 13); the power manager proofs with 47 mutants, all killed; the power-up sequencer proofs with 37 mutants, all killed; the command scheduler proofs with 35 mutants, all killed; the whole command path proofs with 38 mutants, 37 killed and one surviving (see section 17); the power top-level wiring run covered 8 mutants plus one re-run on the second config; the training sequencer run covered 36 mutants (3 equivalent); the training integration run covered 25 mutants, of which 7 survived the first time (table 3.8) and all non-equivalent ones are now caught.
- AI assistance in this project is disclosed in `PROVENANCE.md`.
