# Documentation index

| Document | Status | Description |
|---|---|---|
| [microarchitecture.md](microarchitecture.md) | Draft 0.2 | Controller architecture, interfaces, module specifications and JEDEC traceability |
| [../rtl/gddr5_cmd_encoder_README.md](../rtl/gddr5_cmd_encoder_README.md) | 1.0 | Module specification for the command and address encoder |
| [../rtl/gddr5_bank_fsm_README.md](../rtl/gddr5_bank_fsm_README.md) | 1.0 | Module specification for the per-bank state machine and timers |
| [../rtl/gddr5_timing_README.md](../rtl/gddr5_timing_README.md) | 1.0 | Module specification for the cross-bank timing tracker and activate window |
| [../rtl/gddr5_ctrl_core_README.md](../rtl/gddr5_ctrl_core_README.md) | 1.0 | Module specification for the request-to-pins command path |
| [../rtl/gddr5_init_README.md](../rtl/gddr5_init_README.md) | 1.0 | Module specification for the power-up sequencer |
| [../rtl/gddr5_power_README.md](../rtl/gddr5_power_README.md) | 1.0 | Module specification for the power-down and self-refresh manager |
| [../rtl/gddr5_refresh_ab_README.md](../rtl/gddr5_refresh_ab_README.md) | 1.0 | Module specification for the all-bank REFRESH scheduler |
| [devices/sk-hynix-h5gq2h24afr.md](devices/sk-hynix-h5gq2h24afr.md) | 1.0 | SK hynix H5GQ2H24AFR profile: datasheet timings, derived cycle counts, differences from JEDEC defaults, open items |
| [verification-log.md](verification-log.md) | 1.0 | Mismatches found by tests and mutation runs, their causes and corrections |

Planned: `spec_trace.md` (section-by-section traceability), `training_algorithm.md`, `verification_plan.md`.

The JEDEC standard JESD212C.01 is not included; download it from jedec.org.
