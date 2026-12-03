#!/usr/bin/env bash

set -euo pipefail

resolve_script_dir() {
  local source_path=${BASH_SOURCE[0]} source_dir target
  while [ -h "$source_path" ]; do
    source_dir=$(CDPATH= cd -- "$(dirname -- "$source_path")" && pwd -P)
    target=$(readlink "$source_path")
    case "$target" in
      /*) source_path=$target ;;
      *) source_path="$source_dir/$target" ;;
    esac
  done
  CDPATH= cd -- "$(dirname -- "$source_path")" && pwd -P
}
SCRIPT_DIR=$(resolve_script_dir)
WORKSPACE_ROOT=$SCRIPT_DIR
while [ ! -f "$WORKSPACE_ROOT/AGENTS.md" ] || [ ! -d "$WORKSPACE_ROOT/agent-skills" ] || [ ! -d "$WORKSPACE_ROOT/repo" ]; do
  PARENT_DIR=$(dirname "$WORKSPACE_ROOT")
  if [ "$PARENT_DIR" = "$WORKSPACE_ROOT" ]; then
    printf '%s\n' "Longhorn workspace root not found" >&2
    exit 3
  fi
  WORKSPACE_ROOT=$PARENT_DIR
done
cd "$WORKSPACE_ROOT"
source "$WORKSPACE_ROOT/scripts/lib/defensive_prelude.sh"
source "$WORKSPACE_ROOT/scripts/lib/python_runtime.sh"
EXIT_FAIL=1
DRY_RUN=false
FILES=()
BASE_REV=""

usage() {
cat <<USAGE
Usage: $SCRIPT_NAME [--dry-run] [--base <git-rev>] <yaml-file> [yaml-file...]

Detect duplicate YAML keys in one or more files. Each hit prints the file,
the line, and the key path (parent keys joined by ".", "[]" for a sequence
item).

Options:
  --execute           Execute check (default)
  --dry-run           Print planned checks without parsing files
  --base <git-rev>    Report only duplicates that the file at <git-rev> does
                      not have already. A key path counts as new when it has
                      more duplicates now than at <git-rev>; a file missing at
                      <git-rev> reports every duplicate. The revision is read
                      from the Git repository of each file.
  -h, --help          Show this help
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --execute)
      DRY_RUN=false
      ;;
    --dry-run)
      DRY_RUN=true
      ;;
    --base)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        printf '%s\n' "--base needs a Git revision" >&2
        usage
        exit "$EXIT_ARG"
      fi
      BASE_REV=$2
      shift
      ;;
    --base=*)
      BASE_REV=${1#--base=}
      ;;
    -h|--help)
      usage
      exit "$EXIT_OK"
      ;;
    --)
      shift
      while [ "$#" -gt 0 ]; do
        FILES+=("$1")
        shift
      done
      break
      ;;
    -*)
      printf 'Unknown option: %s\n' "$1" >&2
      usage
      exit "$EXIT_ARG"
      ;;
    *)
      FILES+=("$1")
      ;;
  esac
  shift || true
done

if [ "${#FILES[@]}" -eq 0 ]; then
  printf 'At least one YAML file is required\n' >&2
  usage
  exit "$EXIT_ARG"
fi

if [ "$DRY_RUN" = true ]; then
  printf '[DRY-RUN] would check %s file(s) for duplicate YAML keys\n' "${#FILES[@]}"
  for f in "${FILES[@]}"; do
    printf '[DRY-RUN] %s\n' "$f"
  done
  exit "$EXIT_OK"
fi

if ! resolve_python_command; then
  exit "$EXIT_FAIL"
fi

# Run an inline Python checker. Script is read-only and reports duplicate keys.
YAML_DUP_BASE="$BASE_REV" python_cmd - "${FILES[@]}" <<'PY'
import os
import re
import subprocess
import sys
from collections import Counter

files = sys.argv[1:]
base = os.environ.get("YAML_DUP_BASE", "")

if not files:
    print("internal error: no files", file=sys.stderr)
    sys.exit(2)

# Match ordinary mapping keys and sequence items containing inline mapping keys.
key_re = re.compile(r"^(?P<indent>[ \t]*)(?P<key>[^#:\-][^:]*?)\s*:\s*(?P<rest>.*)$")
sequence_re = re.compile(r"^(?P<indent>[ \t]*)-\s*(?P<rest>.*)$")
# A literal or folded block scalar indicator ("|", ">-", "|2", ...) after a key.
block_re = re.compile(r"^[|>][-+0-9]*\s*(#.*)?$")


def duplicates(lines):
    """Return (line, key path) for every duplicate key in lines.

    The stack holds (indent, keys seen at this level, name of this level);
    the key path joins the names of the enclosing levels and the key.
    """
    found = []
    stack = [(-1, {}, "")]
    # Indent of the key that opened a block scalar; its content lines are
    # text, not keys, until a line at that indent or less.
    block_indent = None

    def path_of(key):
        path = ""
        for _, _, name in stack[1:]:
            if name == "[]":
                path += "[]"
            elif name:
                path += ("." if path else "") + name
        return path + ("." if path else "") + key

    for idx, raw in enumerate(lines, start=1):
        line = raw.rstrip("\n")
        stripped = line.strip()
        if block_indent is not None:
            if not stripped or len(line) - len(line.lstrip(" \t")) > block_indent:
                continue
            block_indent = None
        if not stripped or stripped.startswith("#"):
            continue
        if stripped in ("---", "..."):
            stack = [(-1, {}, "")]
            continue

        sequence = sequence_re.match(line)
        if sequence:
            sequence_indent = len(sequence.group("indent").replace("\t", "    "))
            # A sequence may sit at the indent of the key that owns it
            # ("containers:" then "- name: ..."); keep that key on the stack.
            while stack and (sequence_indent < stack[-1][0] or (
                    sequence_indent == stack[-1][0] and (stack[-1][2] == "[]" or stack[-1][1]))):
                stack.pop()
            if not stack:
                stack = [(-1, {}, "")]

            item_keys = {}
            stack.append((sequence_indent, item_keys, "[]"))
            item_rest = sequence.group("rest")
            if block_re.match(item_rest.strip()):
                block_indent = sequence_indent
                continue
            inline_key = key_re.match(" " * (sequence_indent + 2) + item_rest)
            if inline_key:
                key = inline_key.group("key").strip()
                item_keys[key] = idx
                inline_rest = inline_key.group("rest").strip()
                if inline_rest == "":
                    stack.append((sequence_indent + 2, {}, key))
                elif block_re.match(inline_rest):
                    block_indent = sequence_indent + 2
            continue

        m = key_re.match(line)
        if not m:
            continue

        indent = len(m.group("indent").replace("\t", "    "))
        key = m.group("key").strip()

        while stack and indent <= stack[-1][0]:
            stack.pop()
        if not stack:
            stack = [(-1, {}, "")]

        keys = stack[-1][1]
        if key in keys:
            found.append((idx, path_of(key)))
        else:
            keys[key] = idx

        rest = m.group("rest").strip()
        if rest == "":
            stack.append((indent, {}, key))
        elif block_re.match(rest):
            block_indent = indent
    return found


def base_lines(path):
    """Return the lines of path at the base revision, [] when it is missing
    there, or None when the revision cannot be read."""
    directory = os.path.dirname(os.path.abspath(path))
    try:
        top = subprocess.run(["git", "-C", directory, "rev-parse", "--show-toplevel"],
                             check=True, capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        print(f"not in a Git repository, cannot read --base: {path}", file=sys.stderr)
        return None
    if subprocess.run(["git", "-C", top, "rev-parse", "--verify", "--quiet", base + "^{commit}"],
                      capture_output=True).returncode != 0:
        print(f"unknown revision {base} in {top}", file=sys.stderr)
        return None
    rel = os.path.relpath(os.path.abspath(path), top)
    shown = subprocess.run(["git", "-C", top, "show", f"{base}:{rel}"],
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
    if shown.returncode != 0:
        return []
    return shown.stdout.splitlines(keepends=True)


missing = False
bad_base = False
violations = []
known = 0

for path in files:
    try:
        with open(path, "r", encoding="utf-8") as f:
            lines = f.readlines()
    except FileNotFoundError:
        print(f"missing file: {path}", file=sys.stderr)
        missing = True
        continue

    found = duplicates(lines)
    if base and found:
        old = base_lines(path)
        if old is None:
            bad_base = True
            continue
        # A key path is new when it has more duplicates than at the base;
        # the last ones in the file are reported.
        allowed = Counter(key_path for _, key_path in duplicates(old))
        seen = Counter()
        for line, key_path in found:
            seen[key_path] += 1
            if seen[key_path] > allowed[key_path]:
                violations.append((path, line, key_path))
            else:
                known += 1
    else:
        violations.extend((path, line, key_path) for line, key_path in found)

if missing or bad_base:
    sys.exit(2)

if violations:
    for path, line, key_path in violations:
        print(f"duplicate-key: {path}:{line}: {key_path}", file=sys.stderr)
    sys.exit(1)

for path in files:
    print(f"ok: {path}")
if known:
    print(f"{known} duplicate key(s) already at {base}, not reported")
sys.exit(0)
PY
