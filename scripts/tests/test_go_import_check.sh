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

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
