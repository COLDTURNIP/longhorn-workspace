#!/usr/bin/env bash
# Tests for the upstream mode of agent-skills/check-test-diff/check_test_diff.sh
# with scripts/lib/test_case_diff.go.
# Run: bash scripts/tests/test_check_test_diff.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../../agent-skills/check-test-diff/check_test_diff.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

expect() { # <name> <expected status> <expected text or ""> <repo>
  local name=$1 want=$2 text=$3 repo=$4 got out
  set +e
  out=$(bash "$CHECK" --repo "$repo" --upstream --base base 2>&1)
  got=$?
  set -e
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -qF -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

# The base test file: an import block, a helper, a table test, and a test.
base_file() {
  cat <<'EOF'
package pkg

import (
	"testing"

	. "gopkg.in/check.v1"

	"example.com/x/util"
)

func helper(v int) int { return util.Double(v) }

func TestDouble(t *testing.T) {
	testCases := []struct {
		name string
		in   int
		want int
	}{
		{name: "one", in: 1, want: 2},
		{name: "two", in: 2, want: 4},
	}
	for _, tc := range testCases {
		if got := helper(tc.in); got != tc.want {
			t.Errorf("%v: got %v", tc.name, got)
		}
	}
}

func TestCheck(c *C) {
	c.Assert(helper(3), Equals, 6)
}
EOF
}

new_repo() { # <dir>: the base commit, with the tag "base"
  local repo=$1
  mkdir -p "$repo/pkg"
  git -C "$repo" init -q -b master
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  base_file > "$repo/pkg/a_test.go"
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "chore: base"
  git -C "$repo" tag base
}

edit() { # <repo> <python expression on s>: rewrite pkg/a_test.go
  python3 -I - "$1/pkg/a_test.go" "$2" <<'EOF'
import sys
path, expr = sys.argv[1], sys.argv[2]
s = open(path).read()
s = eval(expr, {"s": s})
open(path, "w").write(s)
EOF
}

r=$TMP/same; new_repo "$r"
expect "no change passes" 0 "OK: no upstream test file" "$r"

r=$TMP/moved; new_repo "$r"
edit "$r" 's.replace("\t\"testing\"\n\n\t. \"gopkg.in/check.v1\"\n", "\t\"testing\"\n\t. \"gopkg.in/check.v1\"\n")'
expect "moved import passes" 0 "moved imports or unchanged existing declarations" "$r"

r=$TMP/newimport; new_repo "$r"
edit "$r" 's.replace("\t\"testing\"\n", "\t\"os\"\n\t\"testing\"\n") + "\nfunc TestNew(t *testing.T) { _ = os.Args }\n"'
expect "new import and new test function pass" 0 "only additions" "$r"

r=$TMP/newrow; new_repo "$r"
edit "$r" 's.replace("{name: \"two\", in: 2, want: 4},\n", "{name: \"two\", in: 2, want: 4},\n\t\t{name: \"three\", in: 3, want: 6},\n")'
expect "new table row passes" 0 "only additions" "$r"

r=$TMP/comment; new_repo "$r"
edit "$r" 's.replace("func TestCheck(c *C) {\n", "func TestCheck(c *C) {\n\t// a comment\n")'
expect "comment in an existing function passes" 0 "only additions" "$r"

r=$TMP/rowchanged; new_repo "$r"
edit "$r" 's.replace("{name: \"two\", in: 2, want: 4}", "{name: \"two\", in: 2, want: 5}")'
expect "changed table row fails" 1 "func TestDouble: changed" "$r"

r=$TMP/rowgrown; new_repo "$r"
edit "$r" 's.replace("{name: \"one\", in: 1, want: 2},", "{name: \"one\", in: 1,\n\t\t\twant: 2, name2: \"x\"},")'
expect "line added inside an existing row fails" 1 "func TestDouble: changed" "$r"

r=$TMP/rowremoved; new_repo "$r"
edit "$r" 's.replace("\t\t{name: \"one\", in: 1, want: 2},\n", "")'
expect "removed table row fails" 1 "func TestDouble: changed" "$r"

r=$TMP/runner; new_repo "$r"
edit "$r" 's.replace("t.Errorf(\"%v: got %v\", tc.name, got)", "t.Fatalf(\"%v: got %v\", tc.name, got)")'
expect "changed runner fails" 1 "func TestDouble: changed" "$r"

r=$TMP/helper; new_repo "$r"
edit "$r" 's.replace("return util.Double(v)", "return 2 * v")'
expect "changed helper fails" 1 "func helper: changed" "$r"

r=$TMP/removedtest; new_repo "$r"
edit "$r" 's[:s.index("func TestCheck")]'
expect "removed test function fails" 1 "func TestCheck: removed" "$r"

r=$TMP/alias; new_repo "$r"
edit "$r" 's.replace(". \"gopkg.in/check.v1\"", "check \"gopkg.in/check.v1\"")'
expect "renamed import fails" 1 "import . gopkg.in/check.v1: removed or renamed" "$r"

r=$TMP/deleted; new_repo "$r"
rm "$r/pkg/a_test.go"
expect "deleted test file fails" 1 "pkg/a_test.go (deleted)" "$r"

r=$TMP/nogo; new_repo "$r"
edit "$r" 's.replace("\t\"testing\"\n\n\t. \"gopkg.in/check.v1\"\n", "\t\"testing\"\n\t. \"gopkg.in/check.v1\"\n")'
set +e
out=$(PATH=/usr/bin:/bin bash -c 'command -v go >/dev/null && exit 9; bash "$0" --repo "$1" --upstream --base base' "$CHECK" "$r" 2>&1)
got=$?
set -e
if [ "$got" -eq 9 ]; then
  printf 'skip without go: go is in /usr/bin\n'
elif [ "$got" -eq 1 ] && printf '%s' "$out" | grep -qF 'pkg/a_test.go (-1 +0; declaration check did not run, line counts only)'; then
  printf 'ok   without go, the line counts decide\n'
else
  printf 'FAIL without go, the line counts decide: status %s\n%s\n' "$got" "$out"
  fails=$((fails + 1))
fi

if [ "$fails" -gt 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
