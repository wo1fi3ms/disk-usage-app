#!/usr/bin/env python3
"""Betik testlerinin hepsini, her birini ayrı süreçte ve birkaçını aynı anda çalıştırır.
Runs all tests of the scripts, each in a process of its own and several at a time."""

import os
import subprocess
import sys
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent


def names(suite):
    for item in suite:
        if isinstance(item, unittest.TestSuite):
            yield from names(item)
        else:
            yield item.id()


def run(name):
    result = subprocess.run(
        [sys.executable, "-m", "unittest", name], cwd=SCRIPTS, capture_output=True, text=True
    )
    return name, result.returncode == 0, result.stderr


def main():
    tests = list(names(unittest.defaultTestLoader.discover(str(SCRIPTS))))
    if not tests:
        sys.exit("no tests found")
    with ThreadPoolExecutor(max(2, min(8, (os.cpu_count() or 2) - 2))) as pool:
        results = list(pool.map(run, tests))
    skipped = [name for name, passed, output in results if passed and "skipped=" in output]
    failed = [(name, output) for name, passed, output in results if not passed]
    for name in skipped:
        print(f"skipped: {name}")
    for name, output in failed:
        print(f"FAILED: {name}\n{output}")
    print(f"{len(results)} tests, {len(skipped)} skipped, {len(failed)} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
