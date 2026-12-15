# pyuvm environment for `gddr5_ctrl_top`

Constrained-random and directed host traffic, a scoreboard with independent models, and functional coverage. Runs under cocotb with Icarus Verilog.

```
make -C tests_pyuvm TEST=closure          # tests: smoke random linear bank_sweep conflict burst sparse closure
make pyuvm                                # all tests plus four parameter configs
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
| `uvm_seqs.py` | random, linear, bank sweep, conflict, burst, sparse sequences |
| `test_top_uvm.py` | tests and cocotb entry; `closure` requires 100 % of the bins |
| `mutate.py` | applies the wiring mutants of `formal/ctrl_top/mutants.txt` and reports which the tests kill |

## Results (see `docs/verification-log.md`, section 20)

- All tests pass with 0 scoreboard errors on the default and four other parameter sets.
- `closure` reaches 100 % of the listed bins (only those bins).
- Lifecycle tests (`init`, `power*`, `train*`, `life_closure`) pass with 0 checker errors on the six cocotb configs; `life_closure` reaches 100 % of the lifecycle bins (`top.life.*`, only the bins listed in `uvm_life.py`).
- Mutation check: all 36 wiring mutants killed (15 by the request-level runs, 21 by the lifecycle runs and the `init_quiet` test). Four of them needed extra scenarios: pd/sr requests during a training run (`train_power_req`), training under dense traffic with a bound on how long commands continue after a request (`train_busy`, `DRAIN_LATENCY`), and power-up with no host request (`init_quiet`). A killed mutant shows the tests would catch that fault; it does not prove the absence of other faults.

## Limits

One host agent; in configurations with init, power or training enabled the request-level plan scoreboard and the request/cycle coverage are not used (refresh, mode-register and power commands interleave with requests and there is no independent plan model for that), so per-command bank and timing legality is not checked there; the data path is checked only in the `DUT=data` runs below; training uses a delay-line model of the phase detectors only.

## Data path (`DUT=data`)

`make pyuvm-data` (or `make -C tests_pyuvm DUT=data TEST=data_closure PARAMS="..."`) drives `gddr5_ctrl_data`. The BFM drives a 256-bit word with each write request and the DQ read bus from the device model (`DramCore`, shared with `tests_cocotb`); `uvm_data.py` holds the scoreboard (exact-cycle data windows, `wlevel`, device memory against the last host word) and the coverage (`top.data.*`). Tests: `data_raw`, `data_pattern`, `data_run`, `data_mix`, `data_closure`. Configs in the root Makefile: `DATA_A`, `UVMDATA_D`, `UVMDATA_R` (DBI and CRC off) and `UVMDATA_E`, `UVMDATA_DC`, `UVMDATA_NC`, `UVMDATA_RC` (DBI and CRC on, CRCWL/CRCRL 8/3, 7/0, 10/2 without DBI, 14/4). With DBI on the scoreboard expects the encoded write halves and `dq_wdbi`; with both CRCs on the device model injects `FAULTS` (test_top_uvm.py: a flipped bit in three read words, two write EDCs and two read EDCs) and the scoreboard expects each resulting `crc_werr` / `crc_rerr` pulse at its exact cycle and no other (corrupted write words are tested in cocotb only). `NO_FAULTS=1` turns the injection off. Mutation: `python3 tests_pyuvm/mutate.py tests_pyuvm/data_mutants.txt` (also `data_dbi_crc_mutants.txt`, `data_wrapper_mutants.txt`); a first line `# file: <rtl file>` selects the mutated file. Results and the three equivalent survivors: `docs/verification-log.md`, section 24.
