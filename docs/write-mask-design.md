# Write masks (WSM / WDM): design note

Status: implemented (`WMASK_EN`, off by default). This note was written before the RTL and is kept with the differences marked below; the results are in `docs/verification-log.md`, sections 26 to 29. Basis: JESD212C.01 section 7.8 (WRITE DATA MASK), Tables 17 to 24, section 7.12 (CRC) and section 4.2 (ABI). Section numbers only; no standard text or tables are copied here.

## What the standard says (x32, which is what H5GQ2H24AFR is)
- The mask does not use a DM pin. It travels on the address pins in the cycle(s) after the column command, while the bus carries NOP/DESELECT (7.8).
- Mask bit 1 = write inhibit (data ignored), 0 = write enabled (Table 18).
- WDM: 2 cycles (command + 1 mask cycle). 2-byte granularity: 2 byte-pairs x 8 beats = 16 mask bits. Both address phases of the mask cycle carry bits (Table 19).
- WSM: 3 cycles (command + 2 mask cycles). 1-byte granularity: 4 bytes x 8 beats = 32 mask bits (Table 22).
- WDMA / WSMA: the same with auto-precharge. Encodings of the four commands are in `gddr5_cmd_enc.v` and its formal proof; the scheduler issues them when `WMASK_EN` is 1.
- The CRC is not changed by a mask (7.12). DBI is not changed either: the data is driven as for WOM.
- x16 and mirrored mappings (Tables 20, 21, 23, 24) are out of scope.

## Behaviour (as implemented)
1. Host port: `h_wmask[31:0]`, bit index beat*4 + byte (the same order as the DBI vector), 1 = inhibit. Ignored for reads. Parameter `WMASK_EN` (default 0): at 0 the port is ignored, the FIFO stays 26 bits wide and all earlier behaviour is unchanged. The byte index of the 256-bit word equals the mask bit index.
2. Command choice in the scheduler, per write request:
   - mask all zero: WOM (today's behaviour).
   - every byte pair (bytes 0/1, bytes 2/3) has equal mask bits in every beat: WDM (16 bits).
   - otherwise: WSM (32 bits).
   - A parameter can force WSM for any masked write.
   - `AUTO_PRECHARGE` selects the A variant, as for WOM.
3. Request FIFO: payload grows from 26 to 58 bits (the mask rides with the request). The write-data queue is unchanged: the mask never goes through the DQ path.
4. Command encoder: new inputs `mask_valid`, `mask[15:0]`. In a mask cycle it drives NOP command pins and puts the mask on the address pins (mapping per Tables 19 and 22). ABI applies as for any address cycle (settled: see below).
5. Bus occupancy: WDM takes 1 extra cycle, WSM 2. `mask_busy` is high in those cycles and blocks the scheduler, refresh and the single-bank precharge. Differs from the plan: the external command port (init, power, training) is not gated, because after a write the banks are not idle and none of those commands can be issued then; the formal proofs assert that no command is on the bus while `mask_busy` is high. With tCCDS = 2 a back-to-back write after WSM is pushed from 2 to 3 cycles; after WDM nothing changes. Bank state machines and the timing tracker already treat all six write commands as writes.
6. Device model: `tests_cocotb/dram_model.py` (also used for the Hynix wrapper runs) decodes the mask cycles from the pin tables and keeps the old byte where the mask is 1.

## Verification plan (done; results in the verification log)
- cocotb: encoder mask mapping against an independent Python function; masked write then read-back on all three classes (WOM, WDM, WSM) with full, partial and all-inhibited masks; masks with DBI and CRC on; WSM followed by an immediate column command or refresh.
- pyuvm: scoreboard keeps a byte-level memory model, `MaskSeq` random masks (including pair-equal masks to hit WDM), coverage bins for the three classes and for the busy-cycle stall.
- Formal: encoder properties for the four commands' mask cycles; scheduler: class choice, no command issued in a mask cycle (all sources); re-run cmd_enc, sched, core and top proofs, plus the mutation set. Claims only for what SymbiYosys proves.
- Synthesis: re-run equivalence and mapping for the affected configs; report the area change.

## Settled by reading the standard and the H5GQ2H24AFR datasheet (Rev 1.2)
- ABI applies to mask cycles: both documents say it covers the address lines whatever they carry, a data mask included (4.2; datasheet 2.2).
- The datasheet repeats the JEDEC mask text (its 5.8) and gives no mask-specific timing. Only tCCDS / tCCDL limit consecutive writes. The datasheet gives tCCDL as 3 tCK (MR3); the controller default is 4. The extra mask cycles are command-bus occupancy on top of those limits.
- Decided by the project owner: the controller chooses WDM or WSM itself; 32 extra flops per FIFO entry (with `WMASK_EN = 1`) are acceptable.

## Still open
- NOP versus DESELECT in the mask cycles (the standard allows either); the controller uses NOP and the device model flags DESELECT in a mask cycle as an error.
- Datasheet tCCDL (3 tCK) against the controller default (4); no mask-specific timing was found.
- Not covered: pyuvm scenarios for init, power and training together with masks; two core mutants of the bus-blocking logic are not killed by the pyuvm runs (`tests_pyuvm/mask_core_not_killed.txt`).

## Delivered in four steps
1. Encoder mask cycles, cocotb and formal (log section 26).
2. Scheduler, FIFO, core and top plumbing, `mask_busy`, formal re-runs, `mask_small` synthesis configuration (section 27).
3. Device model and data-level tests (section 28), then the pyuvm layer, mutation runs and gate-level run (section 29).
