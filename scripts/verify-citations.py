#!/usr/bin/env python3
"""Check the citations of research reports (skill://research-delegation).

Usage: python3 -I scripts/verify-citations.py [options] REPORT.md...

  --checkout OWNER/REPO=DIR  where the commits of OWNER/REPO are; default
                             repo/REPO under the workspace root (repeatable)
  --sample N                 also print N random citations that passed, for
                             the independent audit
  --seed S                   seed of the sample, to repeat it

Citation kinds:
  [code: OWNER/REPO@COMMIT:PATH:LINE[-LINE] `IDENTIFIER`]
      resolved in the checkout: the commit, the file at that commit, the
      lines, and the identifier on those lines
  [web: URL "VERBATIM PASSAGE"]
      listed for the audit; the page is not fetched here
  [inference: WHAT IT RESTS ON]
      counted

Exit status: 0 every code citation resolves, 1 failures (listed), 2 usage.
"""

import argparse
import os
import random
import re
import subprocess
import sys

WORKSPACE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

TAG = re.compile(r"\[(code|web|inference):")
CODE = re.compile(
    r"\[code:\s*(?P<owner>[\w.-]+)/(?P<repo>[\w.-]+)@(?P<rev>[0-9a-fA-F]{7,40})"
    r":(?P<path>[^\s:\]]+):(?P<first>\d+)(?:-(?P<last>\d+))?"
    r"(?:\s+`(?P<ident>[^`]+)`)?\s*\]"
)
WEB = re.compile(r"\[web:\s*(?P<url>https?://\S+)\s+\"(?P<passage>[^\"]+)\"\s*\]")
INFERENCE = re.compile(r"\[inference:\s*[^\]]+\]")


def git(checkout, *args):
    return subprocess.run(["git", "-C", checkout, *args], capture_output=True, text=True)


def check_code(m, checkouts, cache):
    key = m["owner"] + "/" + m["repo"]
    checkout = checkouts.get(key, os.path.join(WORKSPACE, "repo", m["repo"]))
    if not os.path.isdir(checkout):
        return "no checkout of %s (pass --checkout %s=DIR)" % (key, key)
    if not m["ident"]:
        return "no identifier: add `name` after the line number"
    rev, path = m["rev"], m["path"]
    if (checkout, rev, path) not in cache:
        if git(checkout, "cat-file", "-e", rev + "^{commit}").returncode != 0:
            cache[(checkout, rev, path)] = "commit %s not in %s" % (rev, checkout)
        else:
            shown = git(checkout, "show", "%s:%s" % (rev, path))
            cache[(checkout, rev, path)] = (
                shown.stdout.splitlines() if shown.returncode == 0
                else "%s does not exist at %s" % (path, rev)
            )
    lines = cache[(checkout, rev, path)]
    if isinstance(lines, str):
        return lines
    first = int(m["first"])
    last = int(m["last"] or first)
    if first < 1 or last < first or last > len(lines):
        return "lines %d-%d outside %s (%d lines)" % (first, last, path, len(lines))
    if m["ident"] not in "\n".join(lines[first - 1:last]):
        return "`%s` is not on %s:%d-%d at %s" % (m["ident"], path, first, last, rev)
    return None


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("reports", nargs="*")
    parser.add_argument("--checkout", action="append", default=[])
    parser.add_argument("--sample", type=int, default=0)
    parser.add_argument("--seed")
    parser.add_argument("-h", "--help", action="store_true")
    try:
        args = parser.parse_args()
    except SystemExit:
        print(__doc__, file=sys.stderr)
        return 2
    if args.help or not args.reports:
        print(__doc__, file=sys.stderr)
        return 2
    checkouts = {}
    for item in args.checkout:
        key, sep, directory = item.partition("=")
        if not sep or "/" not in key:
            print("--checkout needs OWNER/REPO=DIR: %s" % item, file=sys.stderr)
            return 2
        checkouts[key] = directory

    failures, passed, web = [], [], []
    counts = {"code": 0, "web": 0, "inference": 0}
    cache = {}
    for report in args.reports:
        try:
            text = open(report, encoding="utf-8").read().splitlines()
        except OSError as e:
            print("%s: %s" % (report, e.strerror), file=sys.stderr)
            return 2
        for number, line in enumerate(text, 1):
            where = "%s:%d" % (report, number)
            matched = []
            for m in CODE.finditer(line):
                counts["code"] += 1
                matched.append(m.start())
                problem = check_code(m, checkouts, cache)
                if problem:
                    failures.append((where, m.group(0), problem))
                else:
                    passed.append((where, m.group(0)))
            for m in WEB.finditer(line):
                counts["web"] += 1
                matched.append(m.start())
                web.append((where, m.group(0)))
            for m in INFERENCE.finditer(line):
                counts["inference"] += 1
                matched.append(m.start())
            for m in TAG.finditer(line):
                if m.start() not in matched:
                    failures.append((where, line[m.start():m.start() + 80], "malformed citation"))

    print("citations: %d code, %d web, %d inference; %d failed"
          % (counts["code"], counts["web"], counts["inference"], len(failures)))
    for where, citation, problem in failures:
        print("FAIL %s: %s\n     %s" % (where, problem, citation))
    if web:
        print("\nweb citations to verify against the page:")
        for where, citation in web:
            print("  %s: %s" % (where, citation))
    if args.sample > 0:
        pool = passed + web
        rng = random.Random(args.seed)
        print("\nsample for the audit (%d of %d):" % (min(args.sample, len(pool)), len(pool)))
        for where, citation in rng.sample(pool, min(args.sample, len(pool))):
            print("  %s: %s" % (where, citation))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
