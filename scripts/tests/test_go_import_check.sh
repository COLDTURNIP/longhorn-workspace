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

new_repo() { # <dir>: pkg/a.go with three import groups is the base
  local repo=$1
  mkdir -p "$repo/pkg"
  git -C "$repo" init -q -b master
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'module example.com/x\n\ngo 1.22\n' > "$repo/go.mod"
  write_file "$repo/pkg/a.go" \
    '	"fmt"' '	"os"' '' \
    '	"github.com/sirupsen/logrus"' '' \
    '	"example.com/x/util"' '	xtypes "example.com/x/types"'
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "chore: base"
}

# A repository without its own checker: existing imports stay in place.
r=$TMP/add; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '	"strings"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	lhnet "github.com/longhorn/go-common-libs/net"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "new imports beside the existing ones pass" 0 "Go import check passed" "$r"

r=$TMP/remove; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "removed imports pass" 0 "Go import check passed" "$r"

r=$TMP/move; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	xtypes "example.com/x/types"' '' \
  '	"example.com/x/util"'
expect "an existing import that moves fails" 1 'xtypes "example.com/x/types" moved above "example.com/x/util"' "$r"

r=$TMP/split; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "a split of an existing group fails" 1 '"fmt" and "os" were in one group and are now apart' "$r"

r=$TMP/merge; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"os"' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "a merge of two existing groups fails" 1 'were in two groups and are now in one' "$r"

r=$TMP/origin; new_repo "$r"
write_file "$r/pkg/a.go" \
  '	"fmt"' '	"github.com/pkg/errors"' '	"os"' '' \
  '	"github.com/sirupsen/logrus"' '' \
  '	"example.com/x/util"' '	xtypes "example.com/x/types"'
expect "a new import in a group of another origin gets a note" 0 'note: pkg/a.go: new third-party import "github.com/pkg/errors" is in a group of standard library imports' "$r"

r=$TMP/newfile; new_repo "$r"
write_file "$r/pkg/b.go" '	"os"' '	"fmt"'
expect "a new file passes" 0 "Go import check passed" "$r"

# A cgo preamble with C declarations does not hide the import block below it.
cgo_file() { # <path> <first import> <second import>
  printf 'package pkg\n\n/*\n#include <stdio.h>\nconst char *name = "x";\n*/\nimport "C"\n\nimport (\n\t"%s"\n\t"%s"\n)\n\nfunc use() {}\n' "$2" "$3" > "$1"
}
r=$TMP/cgo; new_repo "$r"
cgo_file "$r/pkg/c.go" fmt os
git -C "$r" add -A; git -C "$r" commit -q -m "chore: add a cgo file"
cgo_file "$r/pkg/c.go" os fmt
expect "a moved import below a cgo preamble fails" 1 '"os" moved above "fmt"' "$r"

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
  '	xtypes "example.com/x/types"' '	"example.com/x/util"' '' \
  '	"fmt"' '	"os"'
expect "the own checker passes a moved import" 0 "with its own checker" "$r"

r=$TMP/unchanged; new_repo "$r"
expect "no changed Go file passes" 0 "no changed Go files" "$r"

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
