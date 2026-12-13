#!/usr/bin/env python3
"""Diff gates for scripts/pre-push-check.sh and for a review.

Usage: diff_gates.py <gate> --repo <checkout> --base <git-rev> [--head <git-rev>]

Each gate reads the commits <base>..<head> (default HEAD) from the Git
objects of <checkout>, without vendor/ and generated files:

  test-files      An added Go test file is named after a source file of its
                  package: foo_test.go for foo.go.
  test-names      Notes only. An added Go test function is named after a
                  function, method, or type of its package.
  upstream-text   An existing line is not rewritten only to replace its
                  non-ASCII characters. Notes: lines that change only in
                  spacing, and hunks that only add or remove blank lines.
  unread          Compared with the base, the change leaves no new unexported
                  struct field that nothing outside test files reads, and no
                  new unexported function that only test files call
                  (unread_symbols.go in this directory; needs go).
  all             Every gate above, each under its own heading.

A finding is a line without a prefix. A note starts with "note: " and does
not fail the gate.

Exit status: 0 no finding, 1 findings, 2 usage or Git error, 3 the gate did
not run (the reason is printed). `all` returns 1 if a gate has findings,
else 0.
"""

import argparse
import io
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

SKIPPED = 3
EXCLUDED = re.compile(r"(^|/)(vendor|generated|dist)/|(^|/)zz_generated\.|\.pb\.go$|(^|/)go\.sum$")
HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
TEST_FUNC = re.compile(r"^func (?:\([^)]*\) )?((?:Test|Benchmark|Fuzz|Example)\w*)\(", re.M)
SUITE_ENTRY = {"Test", "TestMain"}  # the check.v1 entry point and the package setup
ADDED_TEST_FUNC = re.compile(r"^\+func (?:\([^)]*\) )?(Test\w+)\(")
SYMBOL = re.compile(r"^func (?:\([^)]*\) )?([A-Za-z_]\w*)|^type ([A-Za-z_]\w*)", re.M)


class GitError(Exception):
    pass


class Skip(Exception):
    pass


def git(repo, *args, binary=False):
    result = subprocess.run(["git", "-C", repo, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode != 0:
        raise GitError(result.stderr.decode(errors="replace").strip() or "git " + " ".join(args))
    return result.stdout if binary else result.stdout.decode(errors="replace")


# The output must not depend on the Git configuration of the user.
DIFF = ("diff", "--no-color", "--no-renames", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/")


def changed(repo, base, head, diff_filter, *patterns):
    out = git(repo, *DIFF, "--name-only", "--diff-filter=" + diff_filter, base, head, "--", *patterns)
    return [path for path in out.splitlines() if path and not EXCLUDED.search(path)]


def list_dir(repo, rev, directory):
    spec = rev + ":" + directory if directory else rev
    return [name for name in git(repo, "ls-tree", "--name-only", spec).splitlines() if name]


def hunks(repo, base, head, diff_filter, *patterns):
    """Yield (path, old_start, removed, new_start, added) for each hunk."""
    diff = git(repo, *DIFF, "-U0", "--diff-filter=" + diff_filter, base, head, "--", *patterns)
    path, current, header = None, None, False
    for line in diff.splitlines():
        if line.startswith("diff --git "):
            if current:
                yield current
            path, current, header = None, None, True
        elif header and line.startswith("+++ "):
            path = line[6:] if line.startswith("+++ b/") else None
            if path and EXCLUDED.search(path):
                path = None
        elif line.startswith("@@ "):  # with -U0, every content line starts with "+", "-", or "\"
            if current:
                yield current
            header = False
            match = HUNK.match(line)
            current = (path, int(match.group(1)), [], int(match.group(3)), []) if path and match else None
        elif current and line.startswith("-"):
            current[2].append(line[1:])
        elif current and line.startswith("+"):
            current[4].append(line[1:])
    if current:
        yield current


def gate_test_files(repo, base, head):
    findings = []
    for path in changed(repo, base, head, "A", "*_test.go"):
        directory, name = os.path.split(path)
        sources = {n for n in list_dir(repo, head, directory) if n.endswith(".go") and not n.endswith("_test.go")}
        if not sources:
            continue  # a package that holds tests only
        if not set(TEST_FUNC.findall(git(repo, "show", f"{head}:{path}"))) - SUITE_ENTRY:
            continue  # test helpers or the suite entry point only
        stem = name[: -len("_test.go")]
        if stem + ".go" not in sources:
            findings.append(
                f"{path}: {directory or '.'} has no {stem}.go; put these tests into the test file of the source file they test"
            )
    return findings, []


def package_symbols(repo, rev, directory):
    symbols = set()
    for name in list_dir(repo, rev, directory):
        if name.endswith(".go") and not name.endswith("_test.go"):
            source = git(repo, "show", f"{rev}:{os.path.join(directory, name)}")
            for function, type_name in SYMBOL.findall(source):
                symbol = function or type_name
                if len(symbol) >= 3:
                    symbols.add(symbol.lower())
    return symbols


def gate_test_names(repo, base, head):
    notes, symbols = [], {}
    for path, _, _, _, added in hunks(repo, base, head, "AM", "*_test.go"):
        directory = os.path.dirname(path)
        for line in added:
            match = ADDED_TEST_FUNC.match("+" + line)
            if not match or match.group(1) in SUITE_ENTRY:
                continue
            if directory not in symbols:
                symbols[directory] = package_symbols(repo, head, directory)
            tail = match.group(1)[len("Test"):].lstrip("_").lower()
            if symbols[directory] and not any(tail.startswith(symbol) for symbol in symbols[directory]):
                notes.append(f"{path}: {match.group(1)}: the name starts with no function, method, or type of the package")
    return [], notes


def squeeze(text):
    return "".join(text.split())


def is_subsequence(short, long):
    position = 0
    for char in short:
        position = long.find(char, position) + 1
        if position == 0:
            return False
    return True


def gate_upstream_text(repo, base, head):
    findings, spacing, blank = [], {}, {}
    for path, old_start, removed, _, added in hunks(repo, base, head, "M"):
        if all(not line.strip() for line in removed + added):
            blank[path] = blank.get(path, 0) + 1
            continue
        used = set()
        for offset, old in enumerate(removed):
            foreign = [char for char in old if ord(char) > 127]
            kept = squeeze("".join(char for char in old if ord(char) <= 127))
            for index, new in enumerate(added):
                if index in used or new == old:
                    continue
                new_squeezed = squeeze(new)
                converted = foreign and kept and new.isascii() and is_subsequence(kept, new_squeezed)
                if converted and len(new_squeezed) - len(kept) <= 4 * len(foreign):
                    findings.append(
                        f"{path}:{old_start + offset}: the change only replaces non-ASCII characters of an existing line; "
                        f"restore the line: {ascii(old.strip())[1:-1][:120]}"
                    )
                elif not foreign and kept and kept == new_squeezed:
                    spacing[path] = spacing.get(path, 0) + 1
                else:
                    continue
                used.add(index)
                break
    notes = [f"{path}: {count} existing line(s) change only in spacing" for path, count in sorted(spacing.items())]
    notes += [f"{path}: {count} hunk(s) only add or remove blank lines" for path, count in sorted(blank.items())]
    return findings, notes


def unread_symbols(repo, rev, directories, go):
    """Return {(directory, message): "path:line"} for the packages in directories at rev."""
    members = []
    for directory in directories:
        try:
            names = list_dir(repo, rev, directory)
        except GitError:
            continue  # the package does not exist at this revision
        members += [os.path.join(directory, name) for name in names if name.endswith(".go")]
    if not members:
        return {}
    tool = Path(__file__).resolve().with_name("unread_symbols.go")
    found = {}
    with tempfile.TemporaryDirectory(prefix="unread-") as tmp:
        archive = git(repo, "archive", "--format=tar", rev, "--", *members, binary=True)
        with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
            for member in tar.getmembers():
                if member.isfile() and not os.path.isabs(member.name) and ".." not in member.name.split("/"):
                    target = os.path.join(tmp, member.name)
                    os.makedirs(os.path.dirname(target), exist_ok=True)
                    with open(target, "wb") as out:
                        out.write(tar.extractfile(member).read())
        packages = [os.path.join(tmp, directory) for directory in directories if os.path.isdir(os.path.join(tmp, directory))]
        result = subprocess.run(
            [go, "run", str(tool), *packages],
            cwd=tool.parent,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env={**os.environ, "GOFLAGS": "", "GOWORK": "off"},
        )
        if result.returncode != 0:
            reason = (result.stderr.strip().splitlines() or ["no output"])[-1]
            raise Skip(f"unread_symbols.go did not run: {reason}")
        for line in result.stdout.splitlines():
            location, _, message = line.partition(": ")
            path = os.path.relpath(location, tmp)
            found[(os.path.dirname(path), message)] = path
    return found


def gate_unread(repo, base, head):
    go = shutil.which("go")
    if not go:
        raise Skip("go is not installed")
    files = [path for path in changed(repo, base, head, "AM", "*.go") if not path.endswith("_test.go")]
    if not files:
        raise Skip("no Go source file changed")
    directories = sorted({os.path.dirname(path) for path in files})
    # A finding that the base has too is not from this change.
    before = unread_symbols(repo, base, directories, go)
    after = unread_symbols(repo, head, directories, go)
    findings = sorted(f"{location}: {key[1]}" for key, location in after.items() if key not in before)
    return findings, []


GATES = {
    "test-files": gate_test_files,
    "test-names": gate_test_names,
    "upstream-text": gate_upstream_text,
    "unread": gate_unread,
}


def run(name, repo, base, head):
    try:
        findings, notes = GATES[name](repo, base, head)
    except Skip as skip:
        print(f"skipped: {skip}")
        return SKIPPED
    for finding in findings:
        print(finding)
    for note in notes:
        print(f"note: {note}")
    return 1 if findings else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("gate", choices=[*GATES, "all"])
    parser.add_argument("--repo", required=True)
    parser.add_argument("--base", required=True)
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    try:
        repo = git(args.repo, "rev-parse", "--show-toplevel").strip()
        base = git(repo, "rev-parse", "--verify", args.base + "^{commit}").strip()
        head = git(repo, "rev-parse", "--verify", args.head + "^{commit}").strip()
        if args.gate != "all":
            return run(args.gate, repo, base, head)
        status = 0
        for name in GATES:
            print(f"-- {name}")
            if run(name, repo, base, head) == 1:
                status = 1
        return status
    except GitError as error:
        print(f"diff_gates: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
