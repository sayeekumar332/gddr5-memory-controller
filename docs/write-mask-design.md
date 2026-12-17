# Write masks (WSM / WDM): design note

Status: proposal, no RTL changed yet. Basis: JESD212C.01 section 7.8 (WRITE DATA MASK), Tables 17 to 24, section 7.12 (CRC) and section 4.2 (ABI). Section numbers only; no standard text or tables are copied here.

## What the standard says (x32, which is what H5GQ2H24AFR is)
- The mask does not use a DM pin. It travels on the address pins in the cycle(s) after the column command, while the bus carries NOP/DESELECT (7.8).
- Mask bit 1 = write inhibit (data ignored), 0 = write enabled (Table 18).
- WDM: 2 cycles (command + 1 mask cycle). 2-byte granularity: 2 byte-pairs x 8 beats = 16 mask bits. Both address phases of the mask cycle carry bits (Table 19).
- WSM: 3 cycles (command + 2 mask cycles). 1-byte granularity: 4 bytes x 8 beats = 32 mask bits (Table 22).
- WDMA / WSMA: the same with auto-precharge. Encodings of the four commands are already in `gddr5_cmd_enc.v` and its formal proof; the controller never issues them.
- The CRC is not changed by a mask (7.12). DBI is not changed either: the data is driven as for WOM.
- x16 and mirrored mappings (Tables 20, 21, 23, 24) are out of scope.

## Proposed behaviour
1. Host port: `h_wmask[31:0]`, bit index beat*4 + byte (the same order as the DBI vector), 1 = inhibit. Ignored for reads. Parameter `WMASK_EN` (default 0): at 0 the port is absent in effect, nothing changes, and all existing proofs and tests stay valid.
2. Command choice in the scheduler, per write request:
   - mask all zero: WOM (today's behaviour).
   - every byte pair (bytes 0/1, bytes 2/3) has equal mask bits in every beat: WDM (16 bits).
   - otherwise: WSM (32 bits).
   - A parameter can force WSM for any masked write.
   - `AUTO_PRECHARGE` selects the A variant, as for WOM.
3. Request FIFO: payload grows from 26 to 58 bits (the mask rides with the request). The write-data queue is unchanged: the mask never goes through the DQ path.
4. Command encoder: new inputs `mask_valid`, `mask[15:0]`. In a mask cycle it drives NOP command pins and puts the mask on the address pins (mapping per Tables 19 and 22). ABI applies as for any address cycle (settled: see below).
5. Bus occupancy: WDM takes 1 extra cycle, WSM 2. A `mask_busy` counter blocks every other command source (scheduler, refresh, init, power, trainer) in those cycles. With tCCDS = 2 a back-to-back write after WSM is pushed from 2 to 3 cycles; after WDM nothing changes. Bank state machines and the timing tracker already treat all six write commands as writes.
6. Device models: `dram_model.py` and the Hynix wrapper model read the mask from the address pins and write only the enabled bytes.

## Verification plan
- cocotb: encoder mask mapping against an independent Python function; masked write then read-back on all three classes (WOM, WDM, WSM) with full, partial and all-inhibited masks; masks with DBI and CRC on; WSM followed by an immediate column command or refresh.
- pyuvm: scoreboard keeps a byte-level memory model, `MaskSeq` random masks (including pair-equal masks to hit WDM), coverage bins for the three classes and for the busy-cycle stall.
- Formal: encoder properties for the four commands' mask cycles; scheduler: class choice, no command issued in a mask cycle (all sources); re-run cmd_enc, sched, core and top proofs, plus the mutation set. Claims only for what SymbiYosys proves.
- Synthesis: re-run equivalence and mapping for the affected configs; report the area change.

## Settled by reading the standard and the H5GQ2H24AFR datasheet (Rev 1.2)
- ABI applies to mask cycles: both documents say it covers the address lines whatever they carry, a data mask included (4.2; datasheet 2.2).
- The datasheet repeats the JEDEC mask text (its 5.8) and gives no mask-specific timing. Only tCCDS / tCCDL limit consecutive writes. The datasheet gives tCCDL as 3 tCK (MR3); the controller default is 4. The extra mask cycles are command-bus occupancy on top of those limits.
- Decided by the project owner: the controller chooses WDM or WSM itself; 32 extra flops per FIFO entry (with `WMASK_EN = 1`) are acceptable.

## Still open
- NOP versus DESELECT in the mask cycles (the standard allows either); the plan uses NOP.

## Proposed PR order
1. Encoder mask cycles + cocotb + formal (no host change).
2. Scheduler, FIFO, core/top plumbing, `mask_busy`, formal re-runs.
3. Device models, data tests, pyuvm, traceability rows, README and synthesis numbers.
