# pyuvm environment for `gddr5_ctrl_top`

Constrained-random and directed host traffic, a scoreboard with independent models, and functional coverage. Runs under cocotb with Icarus Verilog.

```
make -C tests_pyuvm TEST=closure          # tests: smoke random linear bank_sweep conflict burst sparse mask closure
make pyuvm                                # all tests plus four parameter configs and three with write masks
make pyuvm-life                           # init, low-power and training tests on the cocotb configs
make pyuvm-mutate                         # mutation check (about 40 minutes with the lifecycle runs)
tests_pyuvm/run_life.sh train_a life_closure   # one lifecycle test on one config of life_configs.txt
```

| File | Role |
|---|---|
| `uvm_items.py` | host request item, address encode/decode (independent of the RTL) |
| `uvm_bfm.py` | cycle-level pin driver and sampler, publishes one transaction per cycle |
| `uvm_agent.py` | driver, monitor, agent |
| `uvm_scoreboard.py` | checks commands against the host requests with the bank, timing and pin models of `tests_cocotb`; publishes request info for coverage |
| `uvm_coverage.py` | request and cycle coverage (cocotb-coverage) |
| `uvm_life.py` | lifecycle layer: control-input agent and sequences (init, power-down/self-refresh, training request), `LifeChecker` (init lock-step against the `InitModel` of `tests_cocotb`, power-down/self-refresh protocol rules, training run rules and aligned delays), `LifeCoverage` |
| `life_configs.txt`, `run_life.sh` | the six parameter sets of the cocotb `top_init`, `top_power`, `top_train` runs, and a runner |
| `uvm_seqs.py` | random, linear, bank sweep, conflict, burst, sparse sequences; write-mask sequences |
| `uvm_mask.py` | `MaskTracker`: write-mask class, `mask_busy` and mask-pin checks shared by the scoreboard and `LifeChecker` (see Write masks below) |
| `test_top_uvm.py` | tests and cocotb entry; `closure` requires 100 % of the bins |
| `mutate.py` | applies the wiring mutants of `formal/ctrl_top/mutants.txt` (or another mutant file) and reports which the tests kill; `mask_*_mutants.txt` are the write-mask mutants |

## Results (see `docs/verification-log.md`, section 20)

- All tests pass with 0 scoreboard errors on the default and four other parameter sets.
- `closure` reaches 100 % of the listed bins (only those bins).
- Lifecycle tests (`init`, `power*`, `train*`, `life_closure`) pass with 0 checker errors on the six cocotb configs; `life_closure` reaches 100 % of the lifecycle bins (`top.life.*`, only the bins listed in `uvm_life.py`).
- Mutation check: all 36 wiring mutants killed (15 by the request-level runs, 21 by the lifecycle runs and the `init_quiet` test). Four of them needed extra scenarios: pd/sr requests during a training run (`train_power_req`), training under dense traffic with a bound on how long commands continue after a request (`train_busy`, `DRAIN_LATENCY`), and power-up with no host request (`init_quiet`). A killed mutant shows the tests would catch that fault; it does not prove the absence of other faults.

## Limits

One host agent; in configurations with init, power or training enabled the request-level plan scoreboard and the request/cycle coverage are not used (refresh, mode-register and power commands interleave with requests and there is no independent plan model for that), so per-command bank and timing legality is not checked there; the data path is checked only in the `DUT=data` runs below; training uses a delay-line model of the phase detectors only.

## Data path (`DUT=data`)

`make pyuvm-data` (or `make -C tests_pyuvm DUT=data TEST=data_closure PARAMS="..."`) drives `gddr5_ctrl_data`. The BFM drives a 256-bit word with each write request and the DQ read bus from the device model (`DramCore`, shared with `tests_cocotb`); `uvm_data.py` holds the scoreboard (exact-cycle data windows, `wlevel`, device memory against the last host word) and the coverage (`top.data.*`). Tests: `data_raw`, `data_pattern`, `data_run`, `data_mix`, `data_closure`. Configs in the root Makefile: `DATA_A`, `UVMDATA_D`, `UVMDATA_R` (DBI and CRC off) and `UVMDATA_E`, `UVMDATA_DC`, `UVMDATA_NC`, `UVMDATA_RC` (DBI and CRC on, CRCWL/CRCRL 8/3, 7/0, 10/2 without DBI, 14/4). With DBI on the scoreboard expects the encoded write halves and `dq_wdbi`; with both CRCs on the device model injects `FAULTS` (test_top_uvm.py: a flipped bit in three read words, two write EDCs and two read EDCs) and the scoreboard expects each resulting `crc_werr` / `crc_rerr` pulse at its exact cycle and no other (corrupted write words are tested in cocotb only). `NO_FAULTS=1` turns the injection off. Mutation: `python3 tests_pyuvm/mutate.py tests_pyuvm/data_mutants.txt` (also `data_dbi_crc_mutants.txt`, `data_wrapper_mutants.txt`); a first line `# file: <rtl file>` selects the mutated file. Results and the three equivalent survivors: `docs/verification-log.md`, section 24.

## Write masks (`WMASK_EN` = 1)

The BFM drives `h_wmask` from `HostItem.wmask` (bit `beat*4 + byte lane`, 1 = inhibit; writes only, and only when the DUT has `WMASK_EN` 1). `uvm_mask.py` (`MaskTracker`) is used by the request-level scoreboard and by the lifecycle checker, so masks are checked with and without refresh: the mask of each accepted write is queued in request order; the write command that takes it must be WOM (no bit set), WDM (byte 0 = byte 1 and byte 2 = byte 3 in every beat) or WSM, with the A suffix under auto-precharge and WSM only when `MASK_FORCE_WSM` is 1; `mask_busy` must be high in exactly the one (WDM) or two (WSM) cycles after the command with no command on the bus; and the pins one cycle after each of those cycles must equal `expected_mask_cycle` of `tests_cocotb/test_cmd_enc.py` (the pin tables of the standard) for that cycle's payload. On `gddr5_ctrl_data` the data scoreboard also merges each masked write into its own copy of the word (inhibited bytes keep the old byte, the unwritten pattern for a new word), expects every read to return the merged word, and compares the masked writes the device model saw (address, mask) with what the host sent.

Sequences: `MaskClosedSeq` (masked writes to closed banks, run first), `MaskSeq` (each of the 32 bytes alone, pair masks, all and no bytes, never-written words, masked writes back to back and across a row miss), `MaskMixSeq` (random reads and writes, random masks of every class, gaps). Test `mask` (`make TEST=mask PARAMS="-Pgddr5_ctrl_top.WMASK_EN=1"`, also `DUT=data`) runs them with random hold; `closure` adds them when `WMASK_EN` is 1 and then also needs 100 % of `top.req.mask_*` and `top.data.mask_*` (class, size, each byte lane, written or unwritten target, request after a masked write). With `WMASK_EN` 0 nothing changes and the mask bins are not listed.

Configurations: `make pyuvm` adds top `_w1` (defaults), `_w3` (auto-precharge, so WDMA) and `_w2` (small timings, forced WSM, auto-precharge, FIFO depth 3); `make pyuvm-data` adds `_MA` (DATA_A), `_MR` (with refresh, lifecycle checker), `_MC` (small timings, auto-precharge, DBI and CRC), `_MQ` (refresh every 70 cycles, so refresh often meets a mask cycle).

Mutation: `python3 tests_pyuvm/mutate.py tests_pyuvm/mask_core_mutants.txt` (12 mutants of the mask code in `gddr5_ctrl_core.v`) and `mask_sched_mutants.txt` (6 mutants of the class choice in `gddr5_sched.v`); the closures with masks are the runs. All 18 are killed. Two more mutants of the core, `mask_not_blocking_refresh` and `mask_not_blocking_precharge` (`mask_core_not_killed.txt`), are not killed: with write-to-precharge spacing as in the standard, no refresh or precharge is ready in the one or two cycles after a write, so the tests cannot reach them (a data-path run with every timing at 1 and masks on failed with data errors, so that regime was not used to try to kill them). They were not run through the formal mutation; the formal proof `ctrl_core` bmc_n (masks, tiny timings) asserts that nothing is on the bus in a mask cycle.
