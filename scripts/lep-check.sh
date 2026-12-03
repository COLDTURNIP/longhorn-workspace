#!/usr/bin/env bash
# Mechanical checks for a Markdown design document before it is pushed:
# ASCII policy, spelling with the target repository's ignore list, blank lines
# around headings, and that a ticket draft equals the file in the checkout.

set -euo pipefail

SCRIPT_NAME=$(basename "$0")
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
WORKSPACE_ROOT=$(dirname "$SCRIPT_DIR")
EXIT_OK=0
EXIT_FAIL=1
EXIT_ARG=2
EXIT_ENV=3

usage() {
cat <<USAGE
Usage: $SCRIPT_NAME <markdown-file> [<committed-copy>]

Checks <markdown-file>:
  ascii      agent-skills/ascii-scanner/ascii-checker.sh
  spelling   codespell, with .codespellignore of the repository that holds
             <committed-copy> when it has one
  headings   one blank line before and after every heading
  identical  <markdown-file> equals <committed-copy> (only with two arguments)

<committed-copy> is the same document inside a repo/* or worktree/* checkout,
for example the enhancements/*.md file of a ticket draft.

Exit status: 0 all checks passed, 1 a check failed, 2 usage error,
3 a check could not run (reported as "not run", never as passed).
USAGE
}

case "${1:-}" in
  -h|--help) usage; exit "$EXIT_OK" ;;
esac
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  usage >&2
  exit "$EXIT_ARG"
fi

FILE=$1
COPY=${2:-}
for f in "$FILE" ${COPY:+"$COPY"}; do
  if [ ! -f "$f" ]; then
    printf '%s: no such file: %s\n' "$SCRIPT_NAME" "$f" >&2
    exit "$EXIT_ARG"
  fi
done

failed=0
not_run=0
report() { printf '%-9s %s\n' "$1" "$2"; }

# ascii
if out=$(bash "$WORKSPACE_ROOT/agent-skills/ascii-scanner/ascii-checker.sh" "$FILE" 2>&1); then
  report ascii "ok"
else
  report ascii "FAILED"
  printf '%s\n' "$out"
  failed=1
fi

# spelling
codespell_cmd=()
if command -v codespell >/dev/null 2>&1; then
  codespell_cmd=(codespell)
elif command -v uvx >/dev/null 2>&1; then
  codespell_cmd=(uvx codespell)
fi
if [ "${#codespell_cmd[@]}" -eq 0 ]; then
  report spelling "not run (neither codespell nor uvx found)"
  not_run=1
else
  ignore_args=()
  if [ -n "$COPY" ]; then
    copy_dir=$(CDPATH= cd -- "$(dirname -- "$COPY")" && pwd -P)
    if repo_root=$(git -C "$copy_dir" rev-parse --show-toplevel 2>/dev/null) && [ -f "$repo_root/.codespellignore" ]; then
      ignore_args=(-I "$repo_root/.codespellignore")
    fi
  fi
  if out=$("${codespell_cmd[@]}" "${ignore_args[@]}" "$FILE" 2>&1); then
    report spelling "ok"
  else
    report spelling "FAILED"
    printf '%s\n' "$out"
    failed=1
  fi
fi

# headings: outside fenced code blocks, every heading has a blank line before
# (unless it is the first line) and after (unless it is the last line).
if out=$(awk '
  /^(```|~~~)/ { fence = !fence }
  {
    line[NR] = $0
    heading[NR] = (!fence && $0 ~ /^#+ /)
  }
  END {
    bad = 0
    for (i = 1; i <= NR; i++) {
      if (!heading[i]) continue
      if (i > 1 && line[i - 1] != "") { printf "%d: no blank line before heading: %s\n", i, line[i]; bad = 1 }
      if (i < NR && line[i + 1] != "") { printf "%d: no blank line after heading: %s\n", i, line[i]; bad = 1 }
    }
    exit bad
  }' "$FILE"); then
  report headings "ok"
else
  report headings "FAILED"
  printf '%s\n' "$out"
  failed=1
fi

# identical
if [ -n "$COPY" ]; then
  if cmp -s "$FILE" "$COPY"; then
    report identical "ok"
  else
    report identical "FAILED: $FILE differs from $COPY"
    failed=1
  fi
fi

if [ "$failed" -ne 0 ]; then
  exit "$EXIT_FAIL"
fi
if [ "$not_run" -ne 0 ]; then
  exit "$EXIT_ENV"
fi
exit "$EXIT_OK"
