#!/usr/bin/env bash
# Tests for scripts/pre-push-check.sh.
# Run: bash scripts/tests/test_pre_push_check.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../pre-push-check.sh"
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

SOB='Signed-off-by: Test User <test@example.com>'

new_repo() { # <dir>: a repository whose upstream/master has one test file
  local repo=$1
  mkdir -p "$repo"
  git -C "$repo" init -q -b master
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'package x\n\nfunc TestA(t *testing.T) {\n\t_ = 1\n}\n' > "$repo/a_test.txt"
  mkdir -p "$repo/pkg"
  printf 'def test_a():\n    assert 1\n' > "$repo/pkg/test_a.py"
  printf 'a: 1\n' > "$repo/config.yaml"
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "chore: base" -m "$SOB"
  git -C "$repo" update-ref refs/remotes/upstream/master HEAD
}

commit() { # <repo> <message> <body>
  git -C "$1" add -A
  git -C "$1" commit -q -m "$2" -m "$3"
}

# A clean change: a new file, signed off.
r=$TMP/clean; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "longhorn/longhorn-1

Add a file.

$SOB"
expect "clean change passes" 0 "commits       ok" --repo "$r"
expect "yaml skipped when unchanged" 0 "yaml          skip" --repo "$r"

# No signoff.
r=$TMP/nosob; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "longhorn/longhorn-1"
expect "missing signoff fails" 1 "no Signed-off-by trailer" --repo "$r"

# GitHub cross-references in the message.
for ref in "longhorn/longhorn#1" "Fix #12." "https://github.com/longhorn/longhorn/issues/1"; do
  r=$TMP/ref-${#ref}; new_repo "$r"
  printf 'hello\n' > "$r/new.txt"
  commit "$r" "feat: add new" "$ref

$SOB"
  expect "cross-reference fails: $ref" 1 "GitHub cross-reference" --repo "$r"
done
# Non-ASCII commit message.
r=$TMP/msg; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "$(printf 'caf\xc3\xa9\n\n%s' "$SOB")"
expect "non-ASCII message fails" 1 "message is not ASCII-only" --repo "$r"

# Non-ASCII added line.
r=$TMP/ascii; new_repo "$r"
printf 'caf\xc3\xa9\n' > "$r/new.txt"
commit "$r" "feat: add new" "$SOB"
expect "non-ASCII added line fails" 1 "ascii         FAIL" --repo "$r"

# A changed upstream test case.
r=$TMP/test; new_repo "$r"
printf 'def test_a():\n    assert 2\n' > "$r/pkg/test_a.py"
commit "$r" "test: change a" "$SOB"
expect "changed upstream test fails" 1 "tests         FAIL" --repo "$r"

# A new test file is fine.
r=$TMP/newtest; new_repo "$r"
printf 'def test_b():\n    assert 1\n' > "$r/pkg/test_b.py"
commit "$r" "test: add b" "$SOB"
expect "new test file passes" 0 "tests         ok" --repo "$r"

# A new duplicate YAML key.
r=$TMP/yaml; new_repo "$r"
printf 'a: 1\na: 2\n' > "$r/config.yaml"
commit "$r" "fix: change config" "$SOB"
expect "new duplicate YAML key fails" 1 "yaml          FAIL" --repo "$r"

# A tracked change outside HEAD.
r=$TMP/dirty; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "$SOB"
printf 'more\n' >> "$r/new.txt"
expect "uncommitted tracked change fails" 1 "working copy  FAIL" --repo "$r"

# A merge commit.
r=$TMP/merge; new_repo "$r"
git -C "$r" checkout -q -b side
printf 'side\n' > "$r/side.txt"
commit "$r" "feat: side" "$SOB"
git -C "$r" checkout -q master
printf 'main\n' > "$r/main.txt"
commit "$r" "feat: main" "$SOB"
git -C "$r" merge -q --no-edit -m "merge side" -m "$SOB" side
expect "merge commit fails" 1 "merge commit:" --repo "$r"

# No commit since the base.
r=$TMP/empty; new_repo "$r"
expect "no commit fails" 1 "no commit between the base and HEAD" --repo "$r"

# No upstream ref, and an explicit base.
r=$TMP/noref; new_repo "$r"
git -C "$r" update-ref -d refs/remotes/upstream/master
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "$SOB"
expect "no upstream ref is a usage error" 2 "no upstream ref found" --repo "$r"
expect "explicit base works" 0 "commits:    1" --repo "$r" --base HEAD~1

# Usage errors.
expect "missing --repo" 2 "Usage"
expect "not a checkout" 2 "not a Git checkout" --repo "$TMP/none"

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
