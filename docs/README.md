# Documentation index

| Document | Status | Description |
|---|---|---|
| [microarchitecture.md](microarchitecture.md) | Draft 0.2 (written before the RTL; the module READMEs and the implementation notes in it are newer) | Controller architecture, interfaces, module specifications and JEDEC traceability |
| [../rtl/gddr5_cmd_encoder_README.md](../rtl/gddr5_cmd_encoder_README.md) | 1.0 | Module specification for the command and address encoder |
| [../rtl/gddr5_bank_fsm_README.md](../rtl/gddr5_bank_fsm_README.md) | 1.0 | Module specification for the per-bank state machine and timers |
| [../rtl/gddr5_timing_README.md](../rtl/gddr5_timing_README.md) | 1.0 | Module specification for the cross-bank timing tracker and activate window |
| [../rtl/gddr5_ctrl_core_README.md](../rtl/gddr5_ctrl_core_README.md) | 1.0 | Module specification for the request-to-pins command path |
| [../rtl/gddr5_init_README.md](../rtl/gddr5_init_README.md) | 1.0 | Module specification for the power-up sequencer |
| [../rtl/gddr5_power_README.md](../rtl/gddr5_power_README.md) | 1.0 | Module specification for the power-down and self-refresh manager |
| [../rtl/gddr5_refresh_ab_README.md](../rtl/gddr5_refresh_ab_README.md) | 1.0 | Module specification for the all-bank REFRESH scheduler |
| [../rtl/gddr5_wck_train_README.md](../rtl/gddr5_wck_train_README.md) | 1.0 | Module specification for the WCK2CK training sequencer |
| [../rtl/gddr5_datapath_README.md](../rtl/gddr5_datapath_README.md) | 1.0 | Module specification for the data path (write queue, DQ timing, read return, DBI, CRC/EDC) |
| [../rtl/gddr5_addr_train_README.md](../rtl/gddr5_addr_train_README.md) | 1.0 | Module specification for the address training sequencer |
| [write-mask-design.md](write-mask-design.md) | implemented | Write masks (WDM, WSM): standard reading, design, what was delivered |
| [devices/sk-hynix-h5gq2h24afr.md](devices/sk-hynix-h5gq2h24afr.md) | 1.0 | SK hynix H5GQ2H24AFR profile: datasheet timings, derived cycle counts, differences from JEDEC defaults, open items |
| [traceability.md](traceability.md) | generated | Requirement-to-test traceability: each requirement linked to the tests and proofs that exercise it |
| [verification-log.md](verification-log.md) | 1.0 | Mismatches found by tests and mutation runs, their causes and corrections |
| [../formal/README.md](../formal/README.md) | 1.0 | Formal proofs: what each module proof covers, mutation results, how to run |
| [../tests_pyuvm/README.md](../tests_pyuvm/README.md) | 1.0 | pyuvm environment on the top: files, results, limits |
| [../synth/README.md](../synth/README.md) | 1.0 | Synthesis, netlist equivalence, mapping, timing and gate-level simulation: results and limits |
| [verification-issues-log.md](verification-issues-log.md) | 1.0 | Index of verification problems by kind and how they were resolved |
| [formal-frontend-log.md](formal-frontend-log.md) | 1.0 | Why the classic Yosys front end was used for the formal flow |

Planned: `training_algorithm.md`, `verification_plan.md`.

The JEDEC standard JESD212C.01 is not included; download it from jedec.org.
