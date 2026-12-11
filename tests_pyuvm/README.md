# pyuvm environment for `gddr5_ctrl_top`

Constrained-random and directed host traffic, a scoreboard with independent models, and functional coverage. Runs under cocotb with Icarus Verilog.

```
make -C tests_pyuvm TEST=closure          # tests: smoke random linear bank_sweep conflict burst sparse closure
make pyuvm                                # all tests plus four parameter configs
make pyuvm-mutate                         # mutation check (about 15 minutes)
```

| File | Role |
|---|---|
| `uvm_items.py` | host request item, address encode/decode (independent of the RTL) |
| `uvm_bfm.py` | cycle-level pin driver and sampler, publishes one transaction per cycle |
| `uvm_agent.py` | driver, monitor, agent |
| `uvm_scoreboard.py` | checks commands against the host requests with the bank, timing and pin models of `tests_cocotb`; publishes request info for coverage |
| `uvm_coverage.py` | request and cycle coverage (cocotb-coverage) |
| `uvm_seqs.py` | random, linear, bank sweep, conflict, burst, sparse sequences |
| `test_top_uvm.py` | tests and cocotb entry; `closure` requires 100 % of the bins |
| `mutate.py` | applies the wiring mutants of `formal/ctrl_top/mutants.txt` and reports which the tests kill |

## Results (see `docs/verification-log.md`, section 20)

- All tests pass with 0 scoreboard errors on the default and four other parameter sets.
- `closure` reaches 100 % of the listed bins (only those bins).
- Mutation check: 15 of 36 mutants killed. The 21 survivors are all in init, power and training logic, which this environment does not stimulate.

## Limits

One host agent; no init, power or training stimulus; no data path or DRAM model.
