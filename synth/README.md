# Synthesis checks

Goal: show that the RTL synthesizes, and that the synthesized netlists behave like the RTL. Open-source tools only: Yosys 0.33, OpenSTA, Icarus Verilog. Nothing here is place and route, and no timing number is a claim about silicon.

```
synth/synth.sh <cfg>     generic synthesis + checks + equivalence with the RTL
synth/map.sh <cfg> [ns]  map to Nangate45 (slow corner), time with OpenSTA (default clock period 7.0 ns)
synth/gatesim.sh <cfg>   run the pyuvm closure test on both netlists
make synth | synth-map | gatesim     all configurations in synth/configs.txt
```

Configurations (`synth/configs.txt`; names starting with `data_` are checked for synthesis and equivalence only, not mapped or gate-simulated, because the pyuvm closure drives `gddr5_ctrl_top`; `mask_small` is mapped and gate-simulated like the others (the pyuvm closure drives masks when `WMASK_EN` is 1)): `top_default` (default parameters), `top_xor_ap` (XOR bank map, auto-precharge, FIFO depth 4), `hynix_full` (Hynix wrapper with init, power-down, self-refresh and training enabled), `core_default` (command core alone), `data_small` (data path with a power-of-two queue), `data_dbi_crc` (the same with DBI both ways and CRC on, CRCWL 7, CRCRL 0), `mask_small` (the top with write masks on, FIFO depth 4).

## What `synth.sh` checks
1. Elaboration of the top with `-DSYNTHESIS`, `synth -nofsm -flatten`.
2. `check -assert`: no multiple drivers, combinational loops or undriven wires.
3. No latch of any kind in the netlist.
4. Equivalence: the generic gate netlist against the elaborated RTL, proved with Yosys `equiv_simple` and `equiv_induct` (sequential, induction depth 2). Every compared signal must be proven; any unproven cell fails the run. FSM recoding is switched off (`-nofsm`) because it changes state encodings and the register-matching equivalence cannot follow it.

## What `map.sh` and `gatesim.sh` add
- The design is mapped to the Nangate 45 nm open cell library (OpenSTA's `nangate45_slow.lib.gz`, slow corner 125 °C, 0.95 V, downloaded into `build/lib`, not committed). The mapped netlist passes `check -assert`.
- OpenSTA times it with an ideal clock, zero input and output delay, no wire load and no placement. The run is `synth/sta.tcl` (a Tcl script driven by environment variables) and the constraints are in `synth/gddr5.sdc` (`PERIOD`, `IN_DELAY`, `OUT_DELAY`, `UNCERTAINTY`, defaults 7.0, 0, 0, 0). The last line of `sta.txt` is a `summary:` line with the setup slack, hold slack and the period at which setup slack would reach zero for this netlist. Setting `SWEEP="7.0 7.5 8.0"` when calling `synth/map.sh` also prints the slack at each period; the netlist is not re-mapped, so this is the same circuit under a looser constraint, not a re-synthesized one.
- `gatesim.sh` runs the pyuvm `closure` test (scoreboard and coverage) on the generic netlist and on the mapped netlist, with cell models generated from the library. Only for configurations whose top is `gddr5_ctrl_top`.

## Results (2026-12-14, measured here)

| Config | Generic cells | Flip-flops | Equivalence | Mapped cells | Area (µm²) | Worst setup slack at 7.0 ns | pyuvm closure on both netlists |
|---|---|---|---|---|---|---|---|
| top_default | 11933 | 1964 | 2164 proven, 0 unproven | 11020 | 19317 | +0.34 ns | 0 errors, 100 % bins |
| top_xor_ap | 11978 | 1874 | 2044 proven, 0 unproven | 10593 | 18494 | +0.57 ns | 0 errors, 100 % bins |
| hynix_full | 15174 | 2241 | 2477 proven, 0 unproven | 13167 | 22279 | -0.12 ns | not run (pyuvm drives the top) |
| core_default | 11711 | 1734 | 2964 proven, 0 unproven | 10251 | 17357 | -0.55 ns | not run |

Worst hold slack is positive (0.03 to 0.06 ns) in all four, with an ideal clock. Flip-flop counts are the generic flop cells in the netlist.

## Limits
- 7.0 ns is an arbitrary period, not a target. `hynix_full` and `core_default` do not meet it. ABC's result changes with the netlist, so the slacks are indicative only.
- The slow Nangate45 corner at 45 nm is not a GDDR5 process, and a GDDR5 CK of about 1.5 GHz is far faster than these paths. The numbers show that the flow works and where the logic depth is, not that the design reaches GDDR5 speed.
- No placement, clock tree, wire load or fanout repair beyond what ABC does.
- Equivalence is for the listed parameter sets only, with induction depth 2, and with FSM recoding off.
- Gate-level simulation uses host traffic only; it does not drive init, power or training, so those blocks are covered by the equivalence proof, not by the netlist simulation.
- OpenSTA is not installed in CI, so CI runs synthesis, equivalence, mapping and gate-level simulation but not timing. Timing was run locally with OpenSTA built from source (commit 107f9ea).
