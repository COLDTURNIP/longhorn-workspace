#!/usr/bin/env bash
# Tests for scripts/go-dep-weight.sh. Run: bash scripts/tests/test_go_dep_weight.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../go-dep-weight.sh"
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
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

# A module with no requirement; the head commit imports one more standard
# package.
repo=$TMP/repo
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'module example.com/m\n\ngo 1.22\n' > "$repo/go.mod"
printf 'package main\n\nfunc main() {}\n' > "$repo/main.go"
git -C "$repo" add -A
git -C "$repo" commit -q -m base
base=$(git -C "$repo" rev-parse HEAD)

printf 'package main\n\nimport "net/http"\n\nfunc main() { _ = http.StatusOK }\n' > "$repo/main.go"
git -C "$repo" add -A
git -C "$repo" commit -q -m head
head=$(git -C "$repo" rev-parse HEAD)

expect "committed head: more linked packages" 0 "| linked packages | [0-9]* | [0-9]* | +"  --no-build "$repo" "$base" "$head"
expect "binary is measured when built"        0 "| binary bytes (static, stripped) | [0-9]"   "$repo" "$base" "$head"
expect "--no-build skips the binary"          0 "not built"                                  --no-build "$repo" "$base" "$head"
expect "no new requirement says none"         0 "New direct requirements in go.mod: none"    --no-build "$repo" "$base" "$head"
expect "unknown revision is a usage error"    2 "unknown revision"                           "$repo" "$base" deadbeef
expect "not a checkout is a usage error"      2 "not a Git checkout"                         "$TMP/nowhere" "$base"
expect "no argument is a usage error"         2 "Usage:"

# A direct and an indirect requirement, vendored but not imported, left
# uncommitted so that the working copy is measured.
printf 'module example.com/m\n\ngo 1.22\n\nrequire example.com/dep v1.0.0\n\nrequire example.com/ind v1.0.0 // indirect\n' > "$repo/go.mod"
mkdir -p "$repo/vendor/example.com/dep"
printf '# example.com/dep v1.0.0\n## explicit; go 1.22\n# example.com/ind v1.0.0\n## explicit; go 1.22\n' > "$repo/vendor/modules.txt"
printf 'package dep\n\nconst X = 1\n' > "$repo/vendor/example.com/dep/dep.go"

expect "working copy: vendored files counted" 0 "| vendored files | 0 | 2 | +2"       --no-build "$repo" "$head"
expect "working copy: vendored lines counted" 0 "| vendored lines | 0 | 7 | +7"       --no-build "$repo" "$head"
expect "direct requirement is listed"         0 "^  example.com/dep$"                 --no-build "$repo" "$head"
out=$(bash "$CHECK" --no-build "$repo" "$head" 2>&1)
if printf '%s' "$out" | grep -q 'example.com/ind'; then
  printf 'FAIL indirect requirement is not listed\n%s\n' "$out"
  fails=$((fails + 1))
else
  printf 'ok   indirect requirement is not listed\n'
fi

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
