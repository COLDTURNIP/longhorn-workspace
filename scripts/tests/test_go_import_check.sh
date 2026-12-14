#!/usr/bin/env bash
# Tests for agent-skills/go-import-check/scripts/check.py.
# Run: bash scripts/tests/test_go_import_check.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../../agent-skills/go-import-check/scripts/check.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

expect() { # <name> <expected status> <expected text or ""> <repo>
  local name=$1 want=$2 text=$3 repo=$4 got out
  set +e
  out=$(python3 -I "$CHECK" --base HEAD "$repo" 2>&1)
  got=$?
  set -e
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

expect_head() { # <name> <expected status> <expected text or ""> <repo> <check.py args...>
  local name=$1 want=$2 text=$3 repo=$4 got out before after
  shift 4
  before=$(git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD)
  set +e
  out=$(python3 -I "$CHECK" "$@" "$repo" 2>&1)
  got=$?
  set -e
  after=$(git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD)
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; } ||
    [ "$before" != "$after" ]; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    [ "$before" = "$after" ] || printf 'the checkout changed\n'
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

write_file() { # <path> <import block lines...>: a Go file with one import block
  local path=$1
  shift
  { printf 'package pkg\n\nimport (\n'; printf '%s\n' "$@"; printf ')\n\nfunc use() {}\n'; } > "$path"
}

new_repo() { # <dir>: pkg/a.go with groups in the team order is the base
  local repo=$1
  mkdir -p "$repo/pkg"
  git -C "$repo" init -q -b master
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'module example.com/x\n\ngo 1.22\n' > "$repo/go.mod"
  write_file "$repo/pkg/a.go" \
    '	"fmt"' '	"os"' '' \
    '	"github.com/sirupsen/logrus"' '' \
    '	"example.com/x/util"' '' \
    '	xtypes "example.com/x/types"'
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "chore: base"
}

# A repository without its own checker gets the longhorn-manager checker.
r=$TMP/add; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '	"strings"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	lhnet "github.com/longhorn/go-common-libs/net"' '' \
  '	"example.com/x/util"' '' \
  '	xtypes "example.com/x/types"'
expect "new imports in the team order pass" 0 "Go import check passed for 1 file(s)" "$r"

r=$TMP/remove; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '' \
  '	"example.com/x/util"'
expect "removed imports pass" 0 "Go import check passed" "$r"

r=$TMP/fix; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"github.com/sirupsen/logrus"' '	"fmt"' '' \
  '	xtypes "example.com/x/types"' '	"example.com/x/util"' '	"os"'
git -C "$r" commit -q -am "chore: a base block that the checker rejects"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '' \
  '	xtypes "example.com/x/types"'
expect "existing imports that move into the team order pass" 0 "Go import check passed" "$r"

r=$TMP/mixed; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"github.com/pkg/errors"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '' \
  '	xtypes "example.com/x/types"'
expect "a group of mixed categories fails" 1 "import group contains mixed categories" "$r"

r=$TMP/alias-group; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "an aliased import in the group without alias fails" 1 "import group contains mixed categories" "$r"

r=$TMP/order; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"github.com/sirupsen/logrus"' '' \
  '	"fmt"' '	"os"' '' \
  '	"example.com/x/util"'
expect "groups in the wrong order fail" 1 "import groups are in the wrong order" "$r"

r=$TMP/duplicate; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '' \
  '	"example.com/x/util"'
expect "a duplicate import fails" 1 'duplicate import "example.com/x/util"' "$r"

r=$TMP/blank-alias; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '' \
  '	_ "embed"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	. "example.com/x/util"'
expect "blank and dot imports in their alias groups pass" 0 "Go import check passed" "$r"

r=$TMP/blank-mixed; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	_ "embed"' '	"fmt"' '' \
  '	"github.com/sirupsen/logrus"'
expect "a blank import in the group without alias fails" 1 "import group contains mixed categories" "$r"

r=$TMP/newfile; new_repo "$r"
write_file "$r/pkg/b.go" '	"os"' '	"github.com/sirupsen/logrus"'
expect "a new file is checked too" 1 "pkg/b.go: import group contains mixed categories" "$r"

r=$TMP/vendor; new_repo "$r"
mkdir -p "$r/vendor/example.com/y"
write_file "$r/vendor/example.com/y/y.go" '	"os"' '	"github.com/sirupsen/logrus"'
expect "a vendor file is not checked" 0 "no changed Go files" "$r"

# A cgo preamble with C declarations does not hide the import block below it.
r=$TMP/cgo; new_repo "$r"
printf 'package pkg\n\n/*\n#include <stdio.h>\nconst char *name = "x";\n*/\nimport "C"\n\nimport (\n\t"os"\n\t"github.com/sirupsen/logrus"\n)\n\nfunc use() {}\n' > "$r/pkg/c.go"
expect "a mixed block below a cgo preamble fails" 1 "pkg/c.go: import group contains mixed categories" "$r"

# A repository with its own checker: that checker decides.
r=$TMP/own-fail; new_repo "$r"
mkdir -p "$r/.github/scripts"
printf 'import sys\nprint("own checker: bad import order")\nsys.exit(1)\n' > "$r/.github/scripts/check_go_imports.py"
git -C "$r" add -A; git -C "$r" commit -q -m "ci: add the import checker"
write_file "$r/pkg/a.go" '	"fmt"'
expect "the own checker fails the check" 1 "own checker: bad import order" "$r"

r=$TMP/own-pass; new_repo "$r"
mkdir -p "$r/.github/scripts"
printf 'import sys\nsys.exit(0)\n' > "$r/.github/scripts/check_go_imports.py"
git -C "$r" add -A; git -C "$r" commit -q -m "ci: add the import checker"
write_file "$r/pkg/a.go" \
  '	"github.com/sirupsen/logrus"' '	"fmt"'
expect "the own checker decides over the longhorn-manager checker" 0 "with its own .github/scripts/check_go_imports.py" "$r"

r=$TMP/unchanged; new_repo "$r"
expect "no changed Go file passes" 0 "no changed Go files" "$r"

# --head <rev>: the files of <base>..<rev> at <rev>; the working tree is not read.
r=$TMP/head-bad; new_repo "$r"
write_file "$r/pkg/a.go" '	"os"' '	"github.com/sirupsen/logrus"'
git -C "$r" commit -q -am "feat: a block that the checker rejects"
git -C "$r" checkout -q HEAD~1
expect_head "--head checks the content at the head, not the working tree" 1 \
  "pkg/a.go: import group contains mixed categories" "$r" --base master~1 --head master

r=$TMP/head-good; new_repo "$r"
write_file "$r/pkg/a.go" '	"fmt"' '	"os"'
git -C "$r" commit -q -am "feat: a block in the team order"
write_file "$r/pkg/a.go" '	"os"' '	"github.com/sirupsen/logrus"'
write_file "$r/pkg/b.go" '	"os"' '	"github.com/sirupsen/logrus"'
expect_head "--head ignores uncommitted and untracked files" 0 \
  "1 Go file(s) in HEAD~1..HEAD" "$r" --base HEAD~1 --head HEAD

r=$TMP/head-subdir; new_repo "$r"
mkdir -p "$r/pkg/deep/er"
write_file "$r/pkg/deep/er/c.go" '	"fmt"' '' '	"example.com/x/util"'
git -C "$r" add -A; git -C "$r" commit -q -m "feat: a new package"
git -C "$r" rm -q pkg/a.go; git -C "$r" commit -q -m "chore: remove a.go"
expect_head "--head keeps the paths and skips deleted files" 0 \
  "Go import check passed for 1 file(s)" "$r" --base master~2 --head master

r=$TMP/head-own; new_repo "$r"
mkdir -p "$r/.github/scripts"
printf 'import sys\nprint("own checker at head")\nsys.exit(1)\n' > "$r/.github/scripts/check_go_imports.py"
write_file "$r/pkg/a.go" '	"fmt"'
git -C "$r" add -A; git -C "$r" commit -q -m "ci: add the import checker"
git -C "$r" checkout -q HEAD~1
expect_head "--head runs the own checker of the head" 1 "own checker at head" "$r" \
  --base master~1 --head master

r=$TMP/head-none; new_repo "$r"
expect_head "--head with no changed Go file passes" 0 "no changed Go files in HEAD..HEAD" \
  "$r" --base HEAD --head HEAD

r=$TMP/head-unknown; new_repo "$r"
expect_head "an unknown --head stops with status 2" 2 "cannot resolve head" "$r" --head no-such-rev

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
