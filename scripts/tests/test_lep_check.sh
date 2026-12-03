#!/usr/bin/env bash
# Tests for scripts/lep-check.sh. Run: bash scripts/tests/test_lep_check.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../lep-check.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

expect() { # <name> <expected status> <expected text or ""> <args...>
  local name=$1 want=$2 text=$3 got out
  shift 3
  set +e
  out=$(bash "$CHECK" "$@" 2>&1)
  got=$?
  set -e
  # Status 3 (spelling could not run) stands in for 0 on a host without codespell.
  if [ "$want" -eq 0 ] && [ "$got" -eq 3 ]; then got=0; fi
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

printf '# Title\n\nText.\n\n## Part\n\nMore text.\n' > "$TMP/good.md"
cp "$TMP/good.md" "$TMP/copy.md"
printf '# Title\n\nText.\n## Part\n\nMore text.\n' > "$TMP/no-blank-before.md"
printf '# Title\nText.\n' > "$TMP/no-blank-after.md"
printf '# Title\n\n```\n# not a heading\ncode\n```\n' > "$TMP/fenced.md"
printf '# Title\n\nCaf\303\251.\n' > "$TMP/non-ascii.md"
printf '# Title\n\nOther text.\n' > "$TMP/different.md"

expect "clean file passes"                 0 "headings  ok"            "$TMP/good.md"
expect "identical copy passes"             0 "identical ok"            "$TMP/good.md" "$TMP/copy.md"
expect "missing blank line before heading" 1 "no blank line before"    "$TMP/no-blank-before.md"
expect "missing blank line after heading"  1 "no blank line after"     "$TMP/no-blank-after.md"
expect "hash line in a code fence is fine" 0 "headings  ok"            "$TMP/fenced.md"
expect "non-ASCII text fails"              1 "ascii     FAILED"        "$TMP/non-ascii.md"
expect "copy that differs fails"           1 "identical FAILED"        "$TMP/good.md" "$TMP/different.md"
expect "missing file is a usage error"     2 "no such file"            "$TMP/absent.md"
expect "no argument is a usage error"      2 "Usage:"

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
