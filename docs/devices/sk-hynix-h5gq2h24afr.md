# SK hynix H5GQ2H24AFR device profile

Source: SK hynix *H5GQ2H24AFR* 2Gb (64M x 32) GDDR5 SGRAM datasheet, Rev 1.2.
Wrapper: [`rtl/gddr5_h5gq2h24afr.v`](../../rtl/gddr5_h5gq2h24afr.v).
Tests: `tb/tb_gddr5_h5gq2h24afr.v` (expected cycle counts and wiring), `tests_cocotb` with `DUT=hynix` (end-to-end traffic, refresh off) and `DUT=hynix_ref` (traffic with refresh and a command-stream monitor).

The JEDEC defaults in the repository stay as they are. The wrapper turns the datasheet's nanosecond
values into cycle counts for a chosen clock period and supply, and passes them to `gddr5_ctrl_top`.

## Device facts used

| Item | Value |
|---|---|
| Banks | 16, grouped by BA[3:2] (4 groups) or BA[3:1] (8 groups), selected in MR3 |
| Row / column address | 13 row bits; 6 column bits (x32) or 7 (x16) |
| Burst | BL8 only |
| Refresh | All-bank `REFRESH` only. No per-bank refresh, no MR8. tREFI 1.9 us, up to 8 postponed |
| Speed grades | R0C 6.0 Gbps (tCK 0.667 ns), T2C 5.0 Gbps, T0C 4.0 Gbps. Row timings are the same in ns |
| Address-bus inversion | Invert when more than 4 pins would be low (`ABI_MAX_LOW = 4`; repository default is 5) |

## AC values (ns)

| Parameter | 1.5 V | 1.35 V |
|---|---|---|
| tRC | 40 | 48 |
| tRAS | 28 | 32 |
| tRCDRD | 14 | 18 |
| tRCDWR | 10 | 14 |
| tRRD (S and L equal) | 5.5 | 7 |
| tFAW | 23 | 30 |
| t32AW | 184 | 245 |
| tRP | 12 | 16 |
| tWR | 12 | 16 |
| tRFC | 65 | 120 |

Common to both supplies: tWTR = 1 tCK + 5 ns, tPPD = 1 ns (at least 1 cycle), tRTP = 2 tCK, tCCDS = 2 tCK,
tCCDL = 3 tCK (as programmed in MR3), tREFI = 1.9 us.

## Derived cycle counts

Nanosecond values are rounded up to whole cycles. Cycle-based values follow:

- WRITE to READ = WL + 2 + tWTR
- WRITE to PRECHARGE = WL + 2 + tWR
- READ to WRITE = CL + 4 - WL

| Configuration | tRC | tRAS | tRCDRD | tRCDWR | tRP | tRRD | tFAW | t32AW | WR to RD | WR to PRE | RD to WR | tRFC | tREFI |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 667 ps, 1.5 V, WL 5, CL 17 | 60 | 42 | 21 | 15 | 18 | 9 | 35 | 276 | 16 | 25 | 16 | 98 | 2848 |
| 800 ps, 1.5 V, WL 5, CL 16 | 50 | 35 | 18 | 13 | 15 | 7 | 29 | 230 | 15 | 22 | 15 | 82 | 2375 |
| 1000 ps, 1.35 V, WL 4, CL 15 | 48 | 32 | 18 | 14 | 16 | 7 | 30 | 245 | 12 | 22 | 15 | 120 | 1900 |
| 800 ps, 1.35 V, WL 5, CL 16 | 60 | 40 | 23 | 18 | 20 | 9 | 38 | 307 | 15 | 27 | 15 | 150 | 2375 |

These numbers are the expected values in the directed testbench.

## What the existing controller already matches

- The command truth table (datasheet Table 16) agrees with `gddr5_cmd_encoder` for all 15 commands the encoder implements. LDFF is not implemented.
- The datasheet's bank grouping closes the open question in the microarchitecture note for 16 banks: the group is BA[3:2].

## What does not apply

- `REFPB` and per-bank refresh do not apply to this device. The wrapper uses the all-bank path.

## Refresh

The wrapper sets `REFRESH_EN = 1` by default and passes `TREFI` (1.9 µs in cycles, rounded down), `TRFC` and a posting limit of eight to `gddr5_ctrl_core`. The core issues PRECHARGE ALL and REFRESH itself: see the [core README, Section 5.1](../../rtl/gddr5_ctrl_core_README.md). Derived `TREFI` per configuration is in the table above. The bank counters are 8 bits wide, so `TRFC` must stay below 256 cycles (180 at 667 ps and 1.35 V).

## Open items

- The RFU pin that replaces A13 in phase 2: the encoder drives it low because the 13-bit row has no bit 13. The level the datasheet wants is not yet confirmed.
- The allowed WL/CL pairs per grade were read from a graphic and are approximate.
- tRTP and tPPD at 1.35 V are assumed equal to the 1.5 V values.
- The power-up sequence (datasheet section 1.1, steps 5 to 19) is implemented in `gddr5_init` with a caller-supplied mode-register table; it is connected in the wrapper (`INIT_EN`, off by default) with timings derived from `TCK_PS`, and the mode-register values for this device are not yet generated.
- Not yet built: address training and the vendor-ID read (steps 13 to 15), power-down and self-refresh, training (including LDFF), and data paths.
- The WRTR, RDTR and LDFF commands are allowed during refresh after tREFTR when MR5 A2 is 0; the controller does not use this.
- The datasheet text says the refreshing state ends at tRC while the AC table gives tRFC. The wrapper uses tRFC.
