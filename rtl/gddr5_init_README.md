# `gddr5_init` — Power-Up Sequencer

Microarchitecture specification for `rtl/gddr5_init.v`.

| Field | Value |
|---|---|
| Module | `gddr5_init` |
| Language | Verilog-2005 (`iverilog -g2005`, Verilator `--language 1364-2005`) |
| Clock domain | `clk` (the controller clock, CK) |
| Reference | SK hynix H5GQ2H24AFR datasheet Rev 1.2, section 1.1 (steps 5 to 19), Table 1, Table 44 |
| Parent document | [`docs/microarchitecture.md`](../docs/microarchitecture.md), Section 6.1 |
| Status | Implemented and verified (Section 7). Connected in `gddr5_ctrl_top` and the Hynix wrapper (Section 9) |

> Spec text is paraphrased, not copied. Section numbers refer to this document unless a datasheet is named.

---

## 1. Purpose

After power and clock are stable, a GDDR5 device must be brought up in a fixed order. `gddr5_init` runs the part of that order the controller owns: it drives RESET# and CKE#, holds NOP, issues PRECHARGE ALL, writes the mode registers from a table the caller supplies, and issues the two initial REFRESH commands. It then releases the command bus and raises `done`.

It does not choose the mode-register values. They depend on the speed grade, the latencies (WL, CL, CRC), termination and PLL settings, so the caller passes them in. Training (datasheet step 20) is a separate later module.

## 2. Sequence

| Step (datasheet) | What the module does | Length (cycles) |
|---|---|---|
| 5–7 | RESET# low, NOP | `T_RESET` (at least 200 µs) |
| 8 | CKE# set to `CKE_AT_RESET` (0: ZQ/2, 1: ZQ, Table 1); after `T_ATS`, RESET# goes high | `T_ATS` |
| 8–9 | RESET# high; CKE# held, then driven low | `T_ATH` |
| 10 | Wait until `T_PWR` cycles after the start of the CKE# setup (at least 200 µs) | rest of `T_PWR` |
| 11 | NOP | `NOP_COUNT` (at least 2) |
| 12 | PRECHARGE ALL, then tRP | `TRP` |
| 13–16 | Group A mode-register writes, `TMRD` after each | `TMRD` each |
| 17 | Wait for stable WCK, after the last group A write | `WCK_WAIT` extra |
| 18 | Group B mode-register writes, `TMRD` after each | `TMRD` each |
| 19 | REFRESH, tRFC, REFRESH, tRFC | `TRFC` each |

Between commands the module drives NOP, including during reset. Once `done` is high it releases the bus (`cmd_valid` low).

A spacing of N cycles means the next command issues N cycles after the previous one; a spacing of 0 or 1 means the next cycle. The WCK wait is added to the spacing after the last group A write, or after PRECHARGE ALL when there are no group A writes.

## 3. Interface

| Port | Dir | Meaning |
|---|---|---|
| `start` | in | Power and clock are stable: begin. Only the first pulse in idle counts |
| `reset_dev_n` | out | Device RESET# (active low) |
| `cke_n` | out | Device CKE#, for the encoder's `cke_n_in` |
| `cmd_valid`, `cmd[4:0]`, `cmd_bank[3:0]`, `cmd_addr[13:0]` | out | Command on the bus; NOP while waiting. `cmd_bank` and `cmd_addr` carry the register number and opcode for MRS |
| `busy` | out | The sequence is running |
| `done` | out | The sequence has finished (stays high until reset) |

## 4. Parameters

All timing parameters are clock cycles. Defaults are for tCK = 667 ps.

| Parameter | Default | Meaning |
|---|---|---|
| `T_RESET` | 300000 | RESET# low time (200 µs) |
| `T_ATS`, `T_ATH` | 15 | CKE# setup before and hold after RESET# rises (10 ns) |
| `T_PWR` | 300000 | From the start of the CKE# setup (200 µs) |
| `CKE_AT_RESET` | 0 | CKE# level when RESET# rises |
| `NOP_COUNT` | 2 | NOP cycles before PRECHARGE ALL |
| `TRP`, `TRFC` | 18, 98 | PRECHARGE ALL and REFRESH spacings |
| `TMRD` | 6 | After each mode-register write (4 ns) |
| `WCK_WAIT` | 64 | Extra wait for stable WCK |
| `N_MRS`, `N_MRS_A` | 0, 0 | Number of mode-register writes (0 to 16), and how many are group A |
| `MRS_BANKS` | 0 | 4 bits per entry: the register number |
| `MRS_OPS` | 0 | 12 bits per entry: the opcode |

Counters are 24 bits wide. The default mode-register table is empty, so a real device needs `N_MRS`, `MRS_BANKS` and `MRS_OPS` set by the caller.

## 5. Timeline example

Parameters: `T_RESET` 10, `T_ATS` 3, `T_ATH` 2, `T_PWR` 20, `NOP_COUNT` 2, `TRP` 4, `TMRD` 3, `WCK_WAIT` 5, `TRFC` 6, three writes (one in group A), start in cycle 2.

```
RESET# low          cycles 3-12
CKE# setup          cycles 13-15   (RESET# still low)
RESET# high         from cycle 16  (CKE# held until cycle 17, low from 18)
NOP                 cycles 33-34   (13 + T_PWR = 33)
PRECHARGE ALL       cycle 35
MRS 1               cycle 39       (35 + TRP)
MRS 2               cycle 47       (39 + TMRD + WCK_WAIT)
MRS 3               cycle 50
REFRESH             cycles 53 and 59
done                cycle 65
```

## 6. Behaviour

```
on start:
    reset_dev_n ← 0 for T_RESET
    cke_n ← CKE_AT_RESET for T_ATS
    reset_dev_n ← 1; cke_n holds for T_ATH, then cke_n ← 0
    wait until T_PWR cycles after the start of T_ATS
    NOP for NOP_COUNT
    issue PRECHARGE ALL; wait TRP (+ WCK_WAIT if N_MRS_A = 0)
    i ← 0
    while i < N_MRS:
        issue MRS(MRS_BANKS[i], MRS_OPS[i])
        i ← i + 1
        if i = N_MRS_A: wait TMRD + WCK_WAIT
        else:           wait TMRD
    issue REFRESH; wait TRFC
    issue REFRESH; wait TRFC
    done ← 1
```

## 7. Verification

| Test | What it checks |
|---|---|
| `tb/tb_gddr5_init.v` | 43 hand-computed checks in three instances: a full sequence with group A and B writes, no writes with a short `T_PWR`, and all spacings equal to 1 |
| `tests_cocotb/test_init.py` | Every output compared every cycle against a schedule model that computes each step's cycle as a formula; three tests (early start, late start, long and repeated start) over seven parameter sets, including 16 writes, only group B writes, and zero spacings |

A mutation check on the RTL (23 mutants) was caught by these tests except for one equivalent mutant (`idx1 >= N_MRS` for `idx1 == N_MRS`, which cannot differ).

`gddr5_ctrl_core` has an external command port for this module; `tests_cocotb/test_core_ext.py` checks it (see the core README).

## 8. Open items

- Steps 13–14 (address training) and step 15 (reading the vendor ID, which needs the data path) are not performed. Step 20 (WCK2CK, read and write training) is a separate module.
- The x16 or x32 mode is chosen by the level of EDC1 (EDC2 when MF = 1) when RESET# rises (step 8). That is a pin level owned by the PHY and is not driven here.
- Boundary scan (step 7) is not supported.
- The datasheet gives no time for step 17 (stable WCK), so `WCK_WAIT` is a parameter.
- The mode-register values for the H5GQ2H24AFR are not yet generated from WL, CL and the other settings.

## 9. Integration

With `INIT_EN = 1`, `gddr5_ctrl_top` instantiates `gddr5_init` and connects it as follows. With `INIT_EN = 0` (the default) nothing changes: `init_done` is high, `reset_dev_n` is high and the sequencer is absent.

| Connection | Effect |
|---|---|
| `cmd_*` to the core's external command port | The sequencer's commands, NOP included, go out on the bus until `done`; the scheduler, refresh and precharge-all are silent meanwhile |
| `cke_n` to the encoder's `cke_n_in` | CKE# follows the sequencer until `done`, then the host input `cke_n_in` |
| `!done` to the core's `ref_sync` | The refresh timer reloads and the debt stays zero until the sequence is done, so a 400 µs power-up cannot make refresh overdue. The device was refreshed twice at the end of the sequence |
| `reset_dev_n`, `init_start`, `init_done` | Top-level ports: the device RESET# pin, the start pulse and the done flag |
| `busy` | High while the sequence runs, and while requests are queued (they are accepted into the FIFO during the sequence) |

The host `hold` input still works: it does not interrupt the sequence, and silences the scheduler afterwards.

`gddr5_h5gq2h24afr` computes the sequence timings from `TCK_PS`: `T_RESET` and `T_PWR` from 200 µs, `T_ATS` and `T_ATH` from 10 ns, `TMRD` from 4 ns, with `TRP` and `TRFC` from the AC tables. The mode-register table (`INIT_N_MRS`, `INIT_N_MRS_A`, `INIT_MRS_BANKS`, `INIT_MRS_OPS`), `INIT_CKE_AT_RESET` and `INIT_WCK_WAIT` are parameters of the wrapper; its `INIT_EN` defaults to 0.

Tests: `tests_cocotb/test_top_init.py` (`DUT=top_init` on the top level, `DUT=hynix_init` on the wrapper at a long clock period so the 200 µs waits are a few thousand cycles) compares RESET#, `init_done`, the bus and the device pins with the schedule model in every cycle, and checks that requests queued during the sequence reach the bus only after it, that refresh debt stays zero and no error flag rises during it, that `hold` is honoured, and that refresh and the requests proceed afterwards.
