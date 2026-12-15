#!/usr/bin/env python3
"""Mutation check of the pyuvm environment.

Each mutant is one literal text replacement in a scratch copy of rtl/gddr5_ctrl_top.v
(the repository RTL is never edited). The mutants are the wiring mutants that the formal
proof of the top is checked with (../formal/ctrl_top/mutants.txt). A mutant is killed
when any of the given test runs fails (scoreboard error, assertion or simulator error).

A mutants file may start with a line "# file: <rtl file>" to mutate another file than the top
(data_mutants.txt mutates gddr5_datapath.v, data_wrapper_mutants.txt gddr5_ctrl_data.v); the runs
are then data_closure on gddr5_ctrl_data with the configs UVMDATA_A (DATA_A), UVMDATA_D and
UVMDATA_R of the root Makefile.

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

def main():
    mutfile = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "formal", "ctrl_top", "mutants.txt")
    TOPFILE = TOP
    for line in open(mutfile):
        if line.startswith("# file:"):
            TOPFILE = line.split(":", 1)[1].strip()
    text = open(os.path.join(RTL, TOPFILE)).read()
    extra = []
    if TOPFILE == TOP:
        runs = [("closure", "", ""),
                ("closure", "_d1", top_small() + " -Pgddr5_ctrl_top.FIFO_DEPTH=1 -Pgddr5_ctrl_top.MAP_XOR=1")] + life_runs()
    else:
        extra = ["DUT=data"]
        runs = [("data_closure", "_A", make_var("DATA_A")), ("data_closure", "_D", make_var("UVMDATA_D")),
                ("data_closure", "_R", make_var("UVMDATA_R"))]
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
            total += 1
            result = "survived"
            for test, tag, params in runs:
                r = subprocess.run(
                    ["make", "-C", HERE, *extra, "WALL_TIMEOUT_S=120", f"TEST={test}", f"TAG={tag}", f"RTL_DIR={work}",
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
