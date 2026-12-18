#!/usr/bin/env python3
"""Mutation check of the pyuvm environment.

Each mutant is one literal text replacement in a scratch copy of rtl/gddr5_ctrl_top.v
(the repository RTL is never edited). The mutants are the wiring mutants that the formal
proof of the top is checked with (../formal/ctrl_top/mutants.txt). A mutant is killed
when any of the given test runs fails (scoreboard error, assertion or simulator error).

A mutants file may start with a line "# file: <rtl file>" to mutate another file than the top
(data_mutants.txt, data_dbi_crc_mutants.txt mutate gddr5_datapath.v, data_wrapper_mutants.txt
gddr5_ctrl_data.v); the runs are then data_closure on gddr5_ctrl_data with the configs UVMDATA_E, DC,
NC, RC (DBI and CRC on), then A, D, R (off) of the root Makefile, and for the datapath file the two
EDC clash unit runs of tests_cocotb (DUT=datapath).

Usage: mutate.py [mutants.txt]      (default ../formal/ctrl_top/mutants.txt)
Runs, in this order, until one fails: closure with the default parameters, closure with FIFO
depth 1 + small timings, then the lifecycle closure (life_closure) on the init, power-down and
training configurations of life_configs.txt (init_a, power_a, train_a, train_b) and the init_quiet test (power-up with no host request).
"""
import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.join(HERE, "..", "rtl")
TOP = "gddr5_ctrl_top.v"
MAKEFILE = os.path.join(HERE, "..", "Makefile")

def top_small():
    for line in open(MAKEFILE):
        if line.startswith("TOP_SMALL :="):
            return line.split(":=", 1)[1].strip()
    raise SystemExit("TOP_SMALL not found in the root Makefile")

LIFE_RUNS = ("init_a", "power_a", "train_a", "train_b")

def life_runs():
    cfg = {}
    for line in open(os.path.join(HERE, "life_configs.txt")):
        name, params = line.rstrip("\n").split("|", 1)
        cfg[name] = params
    return ([("life_closure", "_" + n, cfg[n]) for n in LIFE_RUNS]
            + [("init_quiet", "_init_a", cfg["init_a"])])

def make_var(name):
    """Value of a root Makefile variable, as make expands it."""
    r = subprocess.run(["make", "-s", "-f", "-", "p"], input=f"include {MAKEFILE}\np:\n\t@echo $({name})\n",
                       capture_output=True, text=True, cwd=os.path.dirname(MAKEFILE))
    return r.stdout.strip()

def mask_runs():
    """Closures with write masks: the top (default timings; small timings with forced WSM and
    auto-precharge; and auto-precharge with WDMA) and the data path (defaults, with refresh, with dense refresh so that a refresh falls in a mask
    cycle, with DBI and CRC). The data runs
    get DUT=data in main()."""
    top, data = "-Pgddr5_ctrl_top.", " -Pgddr5_ctrl_data.WMASK_EN=1"
    return [("closure", "_w1", top + "WMASK_EN=1"),
            ("closure", "_w2", top_small() + f" {top}WMASK_EN=1 {top}MASK_FORCE_WSM=1 {top}AUTO_PRECHARGE=1 "
             f"{top}FIFO_DEPTH=3"),
            ("data_closure", "_Mw", make_var("DATA_A") + data),
            ("data_closure", "_Mr", make_var("UVMDATA_R") + data),
            ("closure", "_w3", f"{top}WMASK_EN=1 {top}AUTO_PRECHARGE=1"),
            ("data_closure", "_Mq", make_var("DATA_A") + data + " -Pgddr5_ctrl_data.REFRESH_EN=1 "
             "-Pgddr5_ctrl_data.TREFI=70 -Pgddr5_ctrl_data.TRFC=14"),
            ("data_closure", "_Mc", make_var("UVMDATA_DC") + data)]


def main():
    mutfile = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "formal", "ctrl_top", "mutants.txt")
    TOPFILE = TOP
    mask_runs_wanted = False
    for line in open(mutfile):
        if line.startswith("# file:"):
            TOPFILE = line.split(":", 1)[1].strip()
        if line.startswith("# runs: mask"):
            mask_runs_wanted = True
    text = open(os.path.join(RTL, TOPFILE)).read()
    extra = []
    if mask_runs_wanted:      # mutants of the write-mask code: the closures with WMASK_EN on (see mask_runs)
        runs = mask_runs()
    elif TOPFILE == TOP:
        runs = [("closure", "", ""),
                ("closure", "_d1", top_small() + " -Pgddr5_ctrl_top.FIFO_DEPTH=1 -Pgddr5_ctrl_top.MAP_XOR=1")] + life_runs()
    else:
        extra = ["DUT=data"]
        runs = [("data_closure", "_" + c, make_var("UVMDATA_" + c)) for c in ("E", "DC", "NC", "RC", "A", "D", "R")]
        if TOPFILE == "gddr5_datapath.v":      # the EDC clash flag has its own unit test (tests_cocotb)
            runs += [("@unit", "_a", "-Pgddr5_datapath.WL=3 -Pgddr5_datapath.CL=6 -Pgddr5_datapath.CRC_W=1 "
                      "-Pgddr5_datapath.CRC_R=1 -Pgddr5_datapath.CRCWL=14 -Pgddr5_datapath.CRCRL=0"),
                     ("@unit", "_b", "-Pgddr5_datapath.CRC_W=1 -Pgddr5_datapath.CRC_R=1 "
                      "-Pgddr5_datapath.CRCWL=14 -Pgddr5_datapath.CRCRL=4")]
    total, killed, survivors = 0, 0, []
    for line in open(mutfile):
        line = line.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        p = [x.strip() for x in line.split(" @@ ")]
        name, old, new = p[0], p[1].replace("\\n", "\n"), p[2].replace("\\n", "\n")
        occ = int(p[3]) if len(p) > 3 and p[3] else 1
        idx = -1
        for _ in range(occ):
            idx = text.find(old, idx + 1)
            if idx < 0:
                break
        if idx < 0:
            print(f"NOCHANGE  {name}")
            continue
        work = tempfile.mkdtemp()
        try:
            for f in os.listdir(RTL):
                shutil.copy(os.path.join(RTL, f), work)
            open(os.path.join(work, TOPFILE), "w").write(text[:idx] + new + text[idx + len(old):])
            srcs = [os.path.join(work, f) for f in os.listdir(work) if f.endswith(".v")]
            if subprocess.run(["iverilog", "-g2005", "-t", "null", "-I", work, *srcs],
                              capture_output=True).returncode != 0:
                print(f"{'DOES NOT COMPILE':34s} {name}", flush=True)   # a mutant that does not elaborate proves nothing
                continue
            total += 1
            result = "survived"
            for test, tag, params in runs:
                if test == "@unit":
                    cmd = ["make", "-C", os.path.join(HERE, "..", "tests_cocotb"), "DUT=datapath", f"TAG={tag}",
                           f"RTL_DIR={work}", f"SIM_BUILD={work}/sb_u{tag}",
                           f"COCOTB_RESULTS_FILE={work}/ru{tag}.xml", f"PARAMS={params}"]
                else:
                    cmd = None
                r = subprocess.run(cmd, capture_output=True, text=True) if cmd else subprocess.run(
                    ["make", "-C", HERE, *(extra or (["DUT=data"] if test.startswith("data_") else [])),
                     "WALL_TIMEOUT_S=120", f"TEST={test}", f"TAG={tag}", f"RTL_DIR={work}",
                     f"SIM_BUILD={work}/sb{tag}", f"COCOTB_RESULTS_FILE={work}/r{tag}.xml",
                     f"COV_XML={work}/c.xml", f"PARAMS={params}"],
                    capture_output=True, text=True)
                if r.returncode != 0:
                    result = f"killed by {test}{tag or ' (default)'}"
                    break
            if result.startswith("killed"):
                killed += 1
            else:
                survivors.append(name)
            print(f"{name:34s} {result}", flush=True)
        finally:
            shutil.rmtree(work, ignore_errors=True)
    print(f"mutants: {total}, killed: {killed}, survived: {' '.join(survivors) or 'none'}")

if __name__ == "__main__":
    main()
