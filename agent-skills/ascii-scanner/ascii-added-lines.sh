#!/usr/bin/env bash
#
# ascii-added-lines.sh - run ascii-checker.sh on the lines a change adds.
#
# Usage: ascii-added-lines.sh --base <git-rev> [--repo <dir>] [-- <pathspec>...]
#
# Checks the lines added since <git-rev> in the working tree of the Git
# repository <dir> (default: the current directory): tracked changes from
# `git diff <git-rev>`, plus untracked files, which count as added in full.
# vendor/ is excluded unless pathspecs are given. Findings keep the real file,
# line, and column, so a character that was already there at <git-rev> is not
# reported. Exit status as ascii-checker.sh: 0 clean, 1 findings, 2 usage.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECKER="$SCRIPT_DIR/ascii-checker.sh"

usage() { sed -n '5,13p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }

base="" repo="."
pathspecs=()
while [ $# -gt 0 ]; do
  case $1 in
    --base) [ $# -ge 2 ] && [ -n "$2" ] || usage; base=$2; shift 2 ;;
    --base=*) base=${1#--base=}; shift ;;
    --repo) [ $# -ge 2 ] && [ -n "$2" ] || usage; repo=$2; shift 2 ;;
    --repo=*) repo=${1#--repo=}; shift ;;
    --) shift; pathspecs=("$@"); break ;;
    -h|--help) usage ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done
[ -n "$base" ] || usage

top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || {
  printf 'not a Git checkout: %s\n' "$repo" >&2; exit 2; }
git -C "$top" rev-parse --verify --quiet "$base^{commit}" >/dev/null || {
  printf 'unknown revision %s in %s\n' "$base" "$top" >&2; exit 2; }
[ ${#pathspecs[@]} -gt 0 ] || pathspecs=(. ':(exclude)vendor')

# Paths below are relative to the repository root; findings are printed
# relative to the current directory, like a direct ascii-checker run.
prefix=$(python3 -I -c 'import os,sys; print(os.path.relpath(sys.argv[1]))' "$top")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

git -C "$top" -c core.quotepath=off diff -U0 --no-color --no-ext-diff --diff-filter=ACMRT \
  "$base" -- "${pathspecs[@]}" > "$tmp/diff"
git -C "$top" -c core.quotepath=off ls-files -z --others --exclude-standard \
  -- "${pathspecs[@]}" > "$tmp/untracked"

# Write a copy of each changed file below $tmp/tree in which every line the
# change did not add is blank, so line numbers stay those of the real file.
python3 -I - "$top" "$tmp" <<'PY'
import os
import re
import sys

top, tmp = sys.argv[1], sys.argv[2]
added = {}
current = None
hunk = re.compile(rb"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@")
with open(os.path.join(tmp, "diff"), "rb") as f:
    for line in f:
        if line.startswith(b"+++ "):
            name = line[4:].rstrip(b"\n")
            current = None if name == b"/dev/null" else name[2:].decode("utf-8", "surrogateescape")
            if current is not None:
                added.setdefault(current, set())
            continue
        m = hunk.match(line)
        if m and current is not None:
            start, count = int(m.group(1)), int(m.group(2) or b"1")
            added[current].update(range(start, start + count))

with open(os.path.join(tmp, "untracked"), "rb") as f:
    for name in f.read().split(b"\0"):
        if name:
            added[name.decode("utf-8", "surrogateescape")] = None  # every line

listed = []
for rel, lines in sorted(added.items()):
    src = os.path.join(top, rel)
    if not os.path.isfile(src) or os.path.islink(src) or lines == set():
        continue
    with open(src, "rb") as f:
        content = f.read().splitlines(keepends=True)
    if lines is not None:
        content = [c if i in lines else b"\n" for i, c in enumerate(content, start=1)]
    dst = os.path.join(tmp, "tree", rel)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(dst, "wb") as f:
        f.writelines(content)
    listed.append(rel)

with open(os.path.join(tmp, "list"), "w", encoding="utf-8", errors="surrogateescape") as f:
    f.write("".join(rel + "\n" for rel in listed))
PY

if [ ! -s "$tmp/list" ]; then
  printf 'ascii-added-lines: no added lines since %s\n' "$base"
  exit 0
fi

status=0
(cd "$tmp/tree" && bash "$CHECKER" -f "$tmp/list") > "$tmp/out" 2>&1 || status=$?
# Point findings at the real files; the summary line has no path.
python3 -I - "$tmp/out" "$prefix" <<'PY'
import sys

out, prefix = sys.argv[1], sys.argv[2]
with open(out, encoding="utf-8", errors="replace") as f:
    for line in f:
        if line.startswith(("ascii-checker:", " ", "\t")) or ":" not in line or prefix == ".":
            sys.stdout.write(line)
        else:
            sys.stdout.write(prefix.rstrip("/") + "/" + line)
PY
exit "$status"
