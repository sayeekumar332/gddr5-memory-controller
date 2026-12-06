#!/usr/bin/env python3
"""Mutation check for a formal proof.

Each mutant is one literal text replacement in a scratch copy of the RTL file
(the repository file is never edited). The proof tasks are then run in a scratch
copy of the proof directory; a mutant is killed when any task reports FAIL.

Usage: mutate.py <proof-dir> <rtl-file> <sby-file> <wrapper-file> <tasks> <mutants.txt>
Mutant file lines:  name @@ old text @@ new text @@ occurrence (1-based, default 1)
A line whose old text is not found is reported as NOCHANGE, not counted.
"""
import os, re, shutil, subprocess, sys, tempfile

def main():
    proof, rtl, sby, wrapper, tasks, mutfile = sys.argv[1:7]
    tasks = tasks.split(",")
    rtl_text = open(rtl).read()
    rtl_name = os.path.basename(rtl)
    muts = []
    for line in open(mutfile):
        line = line.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = [p.strip() for p in line.split(" @@ ")]
        name = parts[0]
        old = parts[1].strip().replace("\\n", "\n")
        new = parts[2].strip().replace("\\n", "\n")
        occ = int(parts[3]) if len(parts) > 3 and parts[3] else 1
        muts.append((name, old, new, occ))
    killed, total, survivors, errors = 0, 0, [], []
    for name, old, new, occ in muts:
        idx = -1
        for _ in range(occ):
            idx = rtl_text.find(old, idx + 1)
            if idx < 0:
                break
        if idx < 0:
            print(f"NOCHANGE  {name} (text not found)")
            continue
        mutated = rtl_text[:idx] + new + rtl_text[idx + len(old):]
        work = tempfile.mkdtemp()
        try:
            open(os.path.join(work, rtl_name), "w").write(mutated)
            shutil.copy(wrapper, work)
            s = open(sby).read()
            rtl_dir = os.path.dirname(os.path.abspath(rtl))
            for other in set(re.findall(r"\.\./\.\./rtl/(\S+)", s)):
                if other != rtl_name:
                    shutil.copy(os.path.join(rtl_dir, other), work)
            s = s.replace("../../rtl/", "")
            open(os.path.join(work, os.path.basename(sby)), "w").write(s)
            total += 1
            result = "survived"
            for t in tasks:
                r = subprocess.run(["sby", "-f", os.path.basename(sby), t], cwd=work,
                                   capture_output=True, text=True)
                out = r.stdout + r.stderr
                if "returned FAIL" in out or "DONE (FAIL" in out:
                    result = f"killed by {t}"
                    break
                if "DONE (PASS" not in out:
                    result = f"ERROR in {t}"
                    break
            if result.startswith("killed"):
                killed += 1
            elif result.startswith("ERROR"):
                errors.append(name)
            else:
                survivors.append(name)
            print(f"{name:26s} {result}", flush=True)
        finally:
            shutil.rmtree(work, ignore_errors=True)
    print(f"mutants: {total}, killed: {killed}, survived: {' '.join(survivors) or 'none'}"
          + (f", errors: {' '.join(errors)}" if errors else ""))
    return 0 if not survivors and not errors else 1

if __name__ == "__main__":
    sys.exit(main())
