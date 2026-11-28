#!/usr/bin/env python3
"""Run Bunix's QEMU regression suite.

The suite builds no C sources of its own. It boots `bunix.bin`, talks to the
ordinary shell over the serial line, and creates its disks in tests/work.
"""
import argparse
import os
import shutil
import sys
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

from cases import CASES, by_name
from qemu import Context, SkipCase


class Results:
    def __init__(self, name):
        self.name = name
        self.checks = []
        self.notes = []
        self.skip_reason = None

    def check(self, name, ok, detail=None):
        ok = bool(ok)
        self.checks.append((name, ok))
        print("%s: %s" % (name, ok), flush=True)
        if detail:
            print("  %s" % detail, flush=True)
        return ok

    def note(self, name, value):
        self.notes.append((name, value))
        print("%s: %s" % (name, value), flush=True)

    def skip(self, reason):
        self.skip_reason = reason
        print("skipped: %s" % reason, flush=True)

    @property
    def failed(self):
        return [name for name, ok in self.checks if not ok]

    @property
    def passed(self):
        return self.skip_reason is None and not self.failed


def parse_args():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("-c", "--case", action="append", default=[],
                   help="run one case by name; repeatable or comma separated")
    p.add_argument("--list", action="store_true", help="list cases and exit")
    p.add_argument("--quick", action="store_true",
                   help="skip the slow graphical, GPT and source cases")
    p.add_argument("--kernel", default=os.environ.get(
        "BUNIX_KERNEL", os.path.join(ROOT, "bunix.bin")))
    p.add_argument("--workdir", default=os.environ.get(
        "BUNIX_WORKDIR", os.path.join(HERE, "work")))
    p.add_argument("--qemu", default=os.environ.get(
        "BUNIX_QEMU", "/usr/bin/qemu-system-x86_64"))
    p.add_argument("--qemu-img", default=os.environ.get(
        "BUNIX_QEMU_IMG", "qemu-img"))
    p.add_argument("--display", default=os.environ.get(
        "BUNIX_DISPLAY", "gtk"))
    p.add_argument("--audio", default=os.environ.get("BUNIX_AUDIO", "pa"))
    p.add_argument("--keep", action="store_true",
                   help="keep old files in each case's work directory")
    p.add_argument("--stop", action="store_true",
                   help="stop after the first failing case")
    return p.parse_args()


def selected_cases(args):
    if args.case:
        names = []
        for part in args.case:
            names.extend([x for x in part.split(",") if x])
        for name in names:
            by_name(name)
        return names
    if args.quick:
        return [name for name, _, slow in CASES if not slow]
    return [name for name, _, _ in CASES]


def run_one(ctx, name):
    res = Results(name)
    ctx.begin(name)
    print("CASE %s" % name, flush=True)
    started = time.time()
    try:
        by_name(name)(ctx, res)
        if not res.skip_reason:
            res.check("case completed", True)
    except SkipCase as e:
        res.skip(str(e))
    except Exception as e:
        res.check("case completed", False, "%s: %s" %
                  (type(e).__name__, e))
        traceback.print_exc()
    res.note("seconds", round(time.time() - started, 1))
    return res


def main():
    args = parse_args()
    if args.list:
        for name, _, slow in CASES:
            print("%s%s" % (name, " (slow)" if slow else ""))
        return 0

    if not os.path.isfile(args.kernel):
        print("kernel not found: %s" % args.kernel, file=sys.stderr)
        return 2
    if not shutil.which(args.qemu):
        print("QEMU not found: %s" % args.qemu, file=sys.stderr)
        return 2
    if not shutil.which(args.qemu_img):
        print("qemu-img not found: %s" % args.qemu_img, file=sys.stderr)
        return 2

    ctx = Context(os.path.abspath(args.kernel),
                  os.path.abspath(args.workdir),
                  shutil.which(args.qemu), shutil.which(args.qemu_img),
                  args.display, args.audio, args.keep)
    results = []
    for name in selected_cases(args):
        result = run_one(ctx, name)
        results.append(result)
        if args.stop and result.failed and not result.skip_reason:
            break

    checks = sum(len(r.checks) for r in results)
    failed = []
    skipped = []
    for r in results:
        if r.skip_reason:
            skipped.append(r.name)
        failed += [r.name + ":" + name for name in r.failed]
    print("SUMMARY %d checks, %d failed, %d skipped" %
          (checks, len(failed), len(skipped)), flush=True)
    if failed:
        print("FAILED " + " ".join(failed), flush=True)
    if skipped:
        print("SKIPPED " + " ".join(skipped), flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
