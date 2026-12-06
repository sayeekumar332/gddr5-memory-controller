# Formal flow: why the classic Yosys front end was used instead of yosys-slang (2026-12-06)

This log records a front-end comparison made before the first SymbiYosys proofs
(`formal/refresh_ab`). Everything below was measured on one machine on that day;
nothing is taken from documentation or memory.

## Question

SymbiYosys reads the design through a Yosys front end. Two were available:

| Front end | Version tested | How it was obtained |
|-----------|----------------|---------------------|
| Classic `read_verilog -formal -sv` | Yosys 0.33 | Distribution package (`apt`) |
| `read_slang` (yosys-slang) | Yosys 0.71, slang built in | `pip install yowasp-yosys` (a WebAssembly build) |

yosys-slang is not available as a separate pip package, and the distribution
Yosys 0.33 has no slang plugin (`slang.so` is missing). The only way to run slang
here was the 0.71 WebAssembly build.

## What was tested

Each construct was put alone in a small module and elaborated. "OK" means the
front end accepted it; "rejected" means it stopped with an error.

| Construct | slang (0.71) | Classic (0.33) |
|-----------|--------------|----------------|
| Immediate `assert`, `assume`, `cover` in an `always` block | OK | OK (assert) |
| `assert property (@(posedge clk) !(a && b))` | OK | rejected (syntax error at `@`) |
| `assert property (!(a && b))`, no clocking event | not tested | OK |
| `assume property` / `cover property`, boolean body | OK (with clocking event) | OK (no clocking event) |
| `$past`, `$rose`, `$stable` inside a boolean expression | OK | `$rose` rejected; `$past` not tested separately |
| `a \|-> b`, `a \|=> b` | rejected | rejected |
| `##1`, `##[1:3]`, `[*2]`, `until` | rejected | rejected (`##` tested) |
| `disable iff` | rejected | rejected |
| `cover property` with a sequence | rejected | rejected |
| `bind` (elaboration only, no proof run through it) | OK | OK |

slang's message for every rejection was "encountered unsupported SVA feature".

Two other findings with slang:

- The WebAssembly build stops with "thread constructor failed" unless `-j 1` is
  passed to `read_slang`.
- SymbiYosys needs the Yosys `PATH` to point at the 0.71 build; with the default
  `yosys` on the PATH the `read_slang` command is not found.

A boolean-form proof was also run end to end through slang and SymbiYosys: the
true property passed and a deliberately false one failed with a counterexample at
step 3. So the flow works; the limit is the property language.

## Result

Neither front end accepts the sequence and implication operators (`|->`, `|=>`,
`##`, `[*N]`, `until`, `disable iff`). slang accepts more boolean concurrent
forms than the classic front end (a clocking event is allowed), but every
property the proofs need can be written as an immediate assertion, which both
accept.

## Why the classic front end was used

1. **No extra capability for these properties.** The properties that can be
   proved with open-source tools are the boolean ones. Both front ends take them
   as immediate assertions.
2. **Availability.** The classic front end ships with the distribution Yosys. The
   slang build needed a separate WebAssembly package, a one-thread workaround and
   a different PATH.
3. **Version match.** The SymbiYosys tag that matches the distribution Yosys 0.33
   (`yosys-0.33`) works with the classic front end. A current SymbiYosys with
   Yosys 0.33 fails after the PDR engine returns (`KeyError: 'asserts'`).
4. **No need for full SystemVerilog parsing.** The RTL is Verilog-2005, which the
   classic front end reads.

## Limits of this comparison

- slang was tried in one build only (the WebAssembly build of Yosys 0.71). A
  native build or a later version may accept more of SVA; that was not checked.
- The classic front end was tried in one version (0.33). A newer Yosys was not
  tested with the classic front end.
- Each construct was tested once, alone, in a tiny module. Rejection of a
  construct there does not say how it behaves inside a larger design.
- No proof was run through `bind` with either front end.

## Consequence for the project

- Formal proofs use boolean immediate assertions and `make formal`.
- Sequence-style SVA (`|->`, `##`, `bind` checkers) is a separate piece of work
  for a simulator that supports the full language, such as Xcelium, and is
  assertion-based simulation, not formal proof.
- Anything described as formally proved in this repository must come from a
  SymbiYosys run recorded in `formal/README.md`.
