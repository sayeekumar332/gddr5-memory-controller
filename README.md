# gddr5-memory-controller

A GDDR5 SGRAM memory controller written in Verilog-2005, built to the JEDEC standard **JESD212C.01** and verified with a Verilog testbench, cocotb, pyuvm and assertion-based checks. Everything is simulated; there is no silicon or FPGA board validation.

> **Status:** RTL for the command path, host-facing top, refresh, power-up, power-down/self-refresh and WCK2CK training is written and checked in simulation and with bounded formal proofs. There is no data path, no PHY and no DRAM model yet, and the design is synthesised and timed only against an open 45 nm library at an arbitrary clock (`synth/README.md`). Everything is simulation or formal only; nothing has run on silicon or an FPGA.

## What exists

Top: `rtl/gddr5_ctrl_top.v` (host request interface, address map, request FIFO, command core, optional init, power and training blocks). Device profile: SK hynix H5GQ2H24AFR (`docs/devices/`), with a wrapper `rtl/gddr5_h5gq2h24afr.v`.

| Block | Files |
|---|---|
| Address map, request FIFO | `gddr5_addr_map.v`, `gddr5_req_fifo.v` |
| Command path | `gddr5_ctrl_core.v`, `gddr5_sched.v`, `gddr5_bank_fsm.v`, `gddr5_timing.v`, `gddr5_act_window.v`, `gddr5_cmd_enc.v` |
| Refresh | `gddr5_refresh_ab.v`, `gddr5_refresh.v` (per-bank) |
| Power-up, power-down, self-refresh | `gddr5_init.v`, `gddr5_power.v` |
| WCK2CK training | `gddr5_wck_ch.v`, `gddr5_wck_train.v` |

## Verification

| Method | Where | Run |
|---|---|---|
| Verilog testbenches (Icarus) | `tb/` | `make sim` |
| cocotb with independent Python models | `tests_cocotb/` | `make cocotb` |
| pyuvm: scoreboard, functional coverage, mutation check | `tests_pyuvm/` | `make pyuvm`, `make pyuvm-mutate` |
| Formal proofs (SymbiYosys), bounded, plus mutation checks | `formal/` | `make formal-fast`, `make formal` |
| Requirement-to-test traceability (58 requirements, links checked) | `traceability/`, `docs/traceability.md` | `make trace-check` |
| Verilator lint | `rtl/` | `make lint` |
| Synthesis (Yosys), netlist equivalence, Nangate45 mapping, OpenSTA, gate-level simulation | `synth/` | `make synth`, `make synth-map`, `make gatesim` |

CI runs structure, lint and simulation, branch-name, the fast formal proofs and the synthesis checks (no timing) on every pull request. The pyuvm environment and its mutation check run locally (`make pyuvm`), not in CI; OpenSTA timing is local too. The formal proofs are bounded and use small parameters; `formal/README.md` lists what each proof covers and which mutants it does not kill. The pyuvm environment kills 15 of the 36 top-level wiring mutants; the survivors are in init, power and training logic it does not stimulate (`docs/verification-log.md`, section 20).

## Not done yet

Data paths, PHY and DRAM behavioural model, timing at a realistic clock and place and route, the unbounded formal proofs, pyuvm stimulus for init, power and training.

## Reference

The JEDEC standard is not included in this repository. Download JESD212C.01 (*GDDR5 SGRAM*) from [jedec.org](https://www.jedec.org) (free registration). Design documents cite it by section number.

## Layout

| Path | Contents |
|---|---|
| `docs/` | Microarchitecture specification, device profile, verification logs |
| `rtl/` | Synthesizable Verilog-2005 source and module specifications |
| `tb/` | Verilog-2005 testbenches |
| `formal/` | SymbiYosys proofs, wrappers and mutation scripts |
| `tests_cocotb/` | cocotb unit and block tests |
| `tests_pyuvm/` | pyuvm environment (constrained-random, scoreboard, coverage) |
| `sva/` | Reserved for simulation-only assertion packages (empty) |
| `scripts/` | Helper scripts |

## Toolchain (all open source)

Used now: Icarus Verilog, Verilator, cocotb, pyuvm, cocotb-coverage, Yosys, SymbiYosys, Z3. OpenSTA (local only). RTL is Verilog-2005 (`iverilog -g2005`). The formal flow needs Yosys, SymbiYosys and Z3 (see `formal/README.md`); there is no setup script.

## Workflow

`main` is protected. All changes arrive through pull requests from feature branches. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Provenance

This project is developed by its owner with AI assistance. See [PROVENANCE.md](PROVENANCE.md).

## Licence

Copyright (c) 2026 Sayeekumar S. All rights reserved. The code is published for viewing only; see [LICENSE](LICENSE).
