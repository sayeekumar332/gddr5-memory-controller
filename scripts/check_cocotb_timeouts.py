#!/usr/bin/env python3
"""Fail if a cocotb test has no simulation-time timeout.

Every @cocotb.test in tests_cocotb/test_*.py must pass timeout_time and timeout_unit, so a test
that waits for something that never happens ends with a failure instead of hanging.
"""
import ast
import glob
import sys


def has_timeout(dec):
    if not isinstance(dec, ast.Call):
        return False
    f = dec.func
    if not (isinstance(f, ast.Attribute) and f.attr == "test"
            and isinstance(f.value, ast.Name) and f.value.id == "cocotb"):
        return False
    kw = {k.arg: k.value for k in dec.keywords}
    t = kw.get("timeout_time")
    return (t is not None and isinstance(t, ast.Constant) and isinstance(t.value, (int, float))
            and t.value > 0 and "timeout_unit" in kw)


def is_cocotb_test(dec):
    d = dec.func if isinstance(dec, ast.Call) else dec
    return (isinstance(d, ast.Attribute) and d.attr == "test"
            and isinstance(d.value, ast.Name) and d.value.id == "cocotb")


def main():
    bad, total = [], 0
    files = sorted(glob.glob("tests_cocotb/test_*.py"))
    for path in files:
        tree = ast.parse(open(path).read(), path)
        for node in ast.walk(tree):
            if isinstance(node, (ast.AsyncFunctionDef, ast.FunctionDef)):
                for dec in node.decorator_list:
                    if is_cocotb_test(dec):
                        total += 1
                        if not has_timeout(dec):
                            bad.append(f"{path}:{node.lineno}: {node.name} has no timeout_time / timeout_unit")
    for b in bad:
        print(b)
    print(f"{total} cocotb tests in {len(files)} files, {len(bad)} without a timeout")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
