#!/usr/bin/env python3
"""Run the official toml-lang/toml-test suite against the tomlsv parser.

Usage:
    run_toml_test.py --simv build/simv_tomltest [--tests tests/toml-test]
                     [--list files-toml-1.1.0] [--jobs N] [--verbose]
                     [--filter SUBSTR]

valid files   : parser must succeed and the emitted tagged JSON must match
                the reference .json (compared semantically: floats by value,
                datetimes by instant).
invalid files : parser must fail (the tb writes "INVALID" to the output file;
                VCS exits 0 even after $fatal).

The suite is sharded across N simulator processes (default: number of CPUs,
capped at 8). Each shard parses its files in one simulator run (+LIST=), so
start-up cost is paid N times instead of once per file.
"""

import argparse
import json
import math
import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, time as dtime
from pathlib import Path


def norm(v):
    """Normalize a tagged-JSON tree into plain comparable Python values."""
    if isinstance(v, dict):
        if set(v.keys()) == {"type", "value"}:
            t, val = v["type"], v["value"]
            if t == "integer":
                return ("int", int(val))
            if t == "float":
                f = float(val)
                return ("float", "nan" if math.isnan(f) else f)
            if t == "bool":
                return ("bool", val == "true")
            if t == "string":
                return ("str", val)
            if t == "datetime":
                return ("dt", datetime.fromisoformat(val.replace("Z", "+00:00")))
            if t == "datetime-local":
                return ("dtl", datetime.fromisoformat(val))
            if t == "date-local":
                return ("date", date.fromisoformat(val))
            if t == "time-local":
                return ("time", dtime.fromisoformat(val))
            raise ValueError(f"unknown type tag {t!r}")
        return {k: norm(x) for k, x in v.items()}
    if isinstance(v, list):
        return [norm(x) for x in v]
    raise ValueError(f"unexpected JSON node {v!r}")


def shard(entries, n):
    """Split <entries> into n round-robin shards (mixes valid/ and invalid/)."""
    return [entries[i::n] for i in range(n) if entries[i::n]]


def run_shard(simv, cases, jobs_dir, idx, chunk, timeout):
    """Parse one shard in a single simulator run; returns a list of failures.

    <chunk> holds test-suite relative names (e.g. 'valid/array/empty.toml')."""
    run_dir = jobs_dir / f"shard{idx}"
    run_dir.mkdir()
    lst = run_dir / "files.lst"
    lines, outputs = [], {}
    for j, entry in enumerate(chunk):
        out = run_dir / f"{j:04d}.json"
        outputs[entry] = out
        lines.append(f"{cases / entry}\t{out}")
    lst.write_text("\n".join(lines) + "\n")

    log = run_dir / "sim.log"
    with open(log, "w") as lf:
        # VCS ships simv as a shim that execs ./<simv>.bin, i.e. it must be
        # started from the directory that holds the compiled binary; all
        # paths handed to it are absolute.
        proc = subprocess.Popen(
            [str(simv), f"+LIST={lst}"],
            cwd=simv.parent, stdout=lf, stderr=subprocess.STDOUT, text=True)
        try:
            proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            raise RuntimeError(f"shard {idx} timed out after {timeout}s "
                               f"(log: {log})")

    fails = []
    for entry in chunk:
        out = outputs[entry]
        # anything that is not explicitly an invalid/ case must parse
        expect_valid = not entry.startswith("invalid/")
        text = out.read_text(errors="replace") if out.exists() else ""
        ok = bool(text) and not text.startswith("INVALID")
        detail = ""
        if expect_valid:
            if not ok:
                detail = "expected valid, parser rejected" + (
                    f" (no output, see {log})" if not text else "")
            else:
                try:
                    got = norm(json.loads(text))
                    exp = norm(json.loads(
                        (cases / entry).with_suffix(".json").read_text()))
                    if got != exp:
                        detail = f"JSON mismatch:\n  exp={exp!r}\n  got={got!r}"[:400]
                except Exception as e:
                    detail = f"compare error: {e}"
        else:
            if ok:
                detail = "expected invalid, parser accepted"
        if detail:
            fails.append((entry, detail))
    return fails


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--simv", required=True)
    ap.add_argument("--suite", default="tests/toml-test",
                    help="toml-test checkout (git submodule); the case files "
                         "are read from <suite>/tests when present")
    ap.add_argument("--list", default="files-toml-1.1.0")
    ap.add_argument("--jobs", "-j", type=int, default=0,
                    help="simulator processes (0 = min(cpu_count, 8))")
    ap.add_argument("--timeout", type=int, default=900,
                    help="per-shard timeout in seconds")
    ap.add_argument("--verbose", "-v", action="store_true")
    ap.add_argument("--filter", default="")
    ap.add_argument("--keep", action="store_true",
                    help="keep the per-shard output directory")
    ap.add_argument("--workdir", default="build",
                    help="temp dir root; must be visible to the simulator "
                         "(VCS container mounts, default build)")
    args = ap.parse_args()

    suite = Path(args.suite).resolve()
    # upstream layout: <repo>/tests/{files-toml-*,valid,invalid}; a flattened
    # checkout (everything in <suite>/) is accepted too
    cases = suite / "tests" if (suite / "tests").is_dir() else suite
    simv = Path(args.simv).resolve()
    list_file = next((p for p in (cases / args.list, suite / args.list)
                      if p.exists()), cases / args.list)
    if not list_file.exists():
        sys.exit(f"missing {list_file} -- run: "
                 f"git submodule update --init --recursive")
    entries = [l.strip() for l in list_file.read_text().splitlines()
               if l.strip() and not l.startswith("#")
               and l.strip().endswith(".toml")]
    if args.filter:
        entries = [e for e in entries if args.filter in e]
    if not entries:
        print("no test files selected")
        sys.exit(1)

    jobs = args.jobs or min(os.cpu_count() or 1, 8)
    jobs = max(1, min(jobs, len(entries)))

    chunks = shard(entries, jobs)
    t0 = time.time()
    tmp = tempfile.TemporaryDirectory(dir=args.workdir, suffix=".tomlrun")
    jobs_dir = Path(tmp.name)
    failed, done = [], 0
    try:
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            futures = [(len(c), pool.submit(run_shard, simv, cases, jobs_dir,
                                            i, c, args.timeout))
                       for i, c in enumerate(chunks)]
            for size, fut in futures:
                failed.extend(fut.result())
                done += size
                print(f"  ... {done}/{len(entries)} "
                      f"({done - len(failed)} ok so far, "
                      f"{len(failed)} failed)", flush=True)
    finally:
        if args.keep:
            print(f"per-shard outputs kept in {jobs_dir}")
            tmp._finalizer.detach()
        else:
            tmp.cleanup()

    passed = len(entries) - len(failed)
    dt = time.time() - t0
    print(f"\ntoml-test [{args.list}]: {passed}/{len(entries)} passed, "
          f"{len(failed)} failed  ({dt:.1f}s, {jobs} jobs)")
    if failed:
        failed.sort()
        for entry, detail in (failed if args.verbose else failed[:20]):
            print(f"  FAIL {entry}: {detail.splitlines()[0]}")
        if len(failed) > 20 and not args.verbose:
            print(f"  ... and {len(failed)-20} more (use --verbose)")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
