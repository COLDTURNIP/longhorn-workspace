#!/usr/bin/env bash
# Tests for scripts/verify-citations.py. Run: bash scripts/tests/test_verify_citations.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../verify-citations.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

expect() { # <name> <expected status> <expected text or ""> <args...>
  local name=$1 want=$2 text=$3 got out
  shift 3
  set +e
  out=$(python3 -I "$CHECK" "$@" 2>&1)
  got=$?
  set -e
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

# A throwaway repository stands in for a checkout.
repo=$TMP/demo
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'package main\n\nfunc main() {\n\tserve()\n}\n' > "$repo/main.go"
git -C "$repo" add -A
git -C "$repo" commit -q -m one
rev=$(git -C "$repo" rev-parse --short HEAD)
co=(--checkout "acme/demo=$repo")

cite() { printf '%s\n' "$1" > "$TMP/$2.md"; }

cite "Main calls serve [code: acme/demo@$rev:main.go:4 \`serve\`]." good
cite "Range [code: acme/demo@$rev:main.go:3-5 \`serve\`]." range
cite "Wrong line [code: acme/demo@$rev:main.go:1 \`serve\`]." wrong-line
cite "Past the end [code: acme/demo@$rev:main.go:40 \`serve\`]." past-end
cite "No file [code: acme/demo@$rev:absent.go:1 \`serve\`]." no-file
cite "No commit [code: acme/demo@deadbeef:main.go:4 \`serve\`]." no-commit
cite "No identifier [code: acme/demo@$rev:main.go:4]." no-ident
cite "Unknown repo [code: acme/other@$rev:main.go:4 \`serve\`]." no-checkout
cite "Broken [code: acme/demo main.go]." malformed
cite 'Docs say so [web: https://example.org/page "a verbatim passage"].' web
cite "Therefore X [inference: from the claim above]." inference
cat "$TMP/good.md" "$TMP/range.md" "$TMP/web.md" > "$TMP/mixed.md"

expect "resolving citation passes"         0 "1 code, 0 web, 0 inference; 0 failed" "${co[@]}" "$TMP/good.md"
expect "line range passes"                 0 "0 failed"                            "${co[@]}" "$TMP/range.md"
expect "identifier on another line fails"  1 "is not on main.go:1-1"               "${co[@]}" "$TMP/wrong-line.md"
expect "line past the end fails"           1 "outside main.go"                     "${co[@]}" "$TMP/past-end.md"
expect "missing file fails"                1 "does not exist at"                   "${co[@]}" "$TMP/no-file.md"
expect "unknown commit fails"              1 "commit deadbeef not in"              "${co[@]}" "$TMP/no-commit.md"
expect "missing identifier fails"          1 "no identifier"                       "${co[@]}" "$TMP/no-ident.md"
expect "repository without checkout fails" 1 "no checkout of acme/other"           "${co[@]}" "$TMP/no-checkout.md"
expect "malformed citation fails"          1 "malformed citation"                  "${co[@]}" "$TMP/malformed.md"
expect "web citation is listed"            0 "web citations to verify"             "${co[@]}" "$TMP/web.md"
expect "inference is counted"              0 "0 code, 0 web, 1 inference"          "${co[@]}" "$TMP/inference.md"
expect "sample draws from passed and web"  0 "sample for the audit (2 of 3)"       "${co[@]}" --sample 2 --seed 1 "$TMP/mixed.md"
expect "no report is a usage error"        2 "Usage:"
expect "bad --checkout is a usage error"   2 "OWNER/REPO=DIR"                      --checkout nope "$TMP/good.md"

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
