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
  # A case that does not test the review gate skips it. RAW=1 passes the
  # arguments as they are.
  case "${RAW:-0} $* " in
    1\ *|*" --review "*|*" --no-review "*) ;;
    *" --repo "*) set -- "$@" --no-review "not under test" ;;
  esac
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

AI='Co-authored-by: ExampleAI <noreply@example.com>'
SIGN='Signed-off-by: Test User <test@example.com>'
# The trailers of a commit that passes: the AI trailer, then the signoff.
SOB="$AI
$SIGN"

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

# AI attribution trailer: missing, after the signoff, without an address, or
# an AI name as the signoff fails; any tool name, Assisted-by, and several
# trailers pass.
ai_case() { # <name> <want> <text> <trailers>
  local r=$TMP/ai-$RANDOM
  new_repo "$r"
  printf 'hello\n' > "$r/new.txt"
  commit "$r" "feat: add new" "longhorn/longhorn-1

Add a file.

$4"
  expect "$1" "$2" "$3" --repo "$r"
}
ai_case "missing AI trailer fails" 1 "no AI trailer directly before Signed-off-by" "$SIGN"
ai_case "AI trailer after signoff fails" 1 "no AI trailer directly before Signed-off-by" "$SIGN
$AI"
ai_case "AI trailer without an address fails" 1 "no AI trailer directly before Signed-off-by" "Co-authored-by: ExampleAI
$SIGN"
ai_case "AI trailer with a model name passes" 0 "commits       ok" "Co-authored-by: Claude Opus 5.5 <noreply@anthropic.com>
$SIGN"
ai_case "AI name as signoff fails" 1 "an AI name in a Signed-off-by line" "$AI
Signed-off-by: Claude <noreply@anthropic.com>"
ai_case "two AI trailers pass" 0 "commits       ok" "Co-authored-by: OtherAI <bot@example.org>
$AI
$SIGN"
ai_case "Assisted-by trailer passes" 0 "commits       ok" "Assisted-by: ExampleAI
$SIGN"
ai_case "human co-author before AI trailer passes" 0 "commits       ok" "Co-authored-by: Other Person <other@example.com>
$AI
$SIGN"

# GitHub cross-references in the message.
for ref in "longhorn/longhorn#1" "Fix #12." "https://github.com/longhorn/longhorn/issues/1"; do
  r=$TMP/ref-${#ref}; new_repo "$r"
  printf 'hello\n' > "$r/new.txt"
  commit "$r" "feat: add new" "$ref

$SOB"
  expect "cross-reference fails: $ref" 1 "GitHub cross-reference" --repo "$r"
done
# The commits gate rejects a skill:// reference or a workspace path.
i=0
for ref in "Read skill://jj-vcs first." "See repo/longhorn-manager/controller." \
  "Built in worktree/ws-1." "Notes: (ticket/lh-1-x/spec.md)" "See ./repo/longhorn-manager." \
  "Notes: [spec](./ticket/lh-1-x/spec.md)"; do
  i=$((i + 1)); r=$TMP/path-$i; new_repo "$r"
  printf 'hello\n' > "$r/new.txt"
  commit "$r" "feat: add new" "$ref

$SOB"
  expect "workspace reference fails: $ref" 1 "names skill:// or a workspace path" --repo "$r"
done
# The commits gate accepts text that only looks like a workspace path.
r=$TMP/path-ok; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "Build in /src/spdk_repo/spdk, as the o/repo/ tree shows.

$SOB"
expect "path-like text in the message passes" 0 "commits       ok" --repo "$r"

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

# The review gate: a record that names the tree of HEAD, or a reason.
r=$TMP/review; new_repo "$r"
printf 'hello\n' > "$r/new.txt"
commit "$r" "feat: add new" "$SOB"
tree=$(git -C "$r" rev-parse 'HEAD^{tree}')
RAW=1 expect "no review flag fails" 1 "review        FAIL no --review" --repo "$r"
printf 'Notes.\n- Review review tree %s: no finding.\n' "${tree:0:8}" > "$TMP/review-ok.md"
expect "review record of the tree passes" 0 "review        ok" --repo "$r" --review "$TMP/review-ok.md"
printf -- '- Review review tree 00000000: no finding.\n' > "$TMP/review-old.md"
expect "review record of another tree fails" 1 "no Review line for tree ${tree:0:8}" --repo "$r" --review "$TMP/review-old.md"
expect "missing review file fails" 1 "no such file" --repo "$r" --review "$TMP/none.md"
printf -- '- Review review tree %s: <result>\n' "${tree:0:8}" > "$TMP/review-template.md"
expect "review line without a result fails" 1 "no Review line for tree ${tree:0:8}" --repo "$r" --review "$TMP/review-template.md"
expect "no-review shows the reason" 0 "review        skip no review: pin only" --repo "$r" --no-review "pin only"
expect "review and no-review exclude each other" 2 "exclude each other" --repo "$r" --review "$TMP/review-ok.md" --no-review "pin only"

new_go_repo() { # <dir>: a Go repository whose upstream/master has gopkg/foo.go and its test
  local repo=$1
  new_repo "$repo"
  printf 'module example.com/x\n\ngo 1.22\n' > "$repo/go.mod"
  mkdir -p "$repo/gopkg"
  printf 'package gopkg\n\n// Foo returns one.\nfunc Foo() int { return 1 }\n' > "$repo/gopkg/foo.go"
  printf 'package gopkg\n\nimport "testing"\n\nfunc TestFoo(t *testing.T) {\n\tif Foo() != 1 {\n\t\tt.Fatal("want 1")\n\t}\n}\n' > "$repo/gopkg/foo_test.go"
  commit "$repo" "chore: add gopkg" "$SOB"
  git -C "$repo" update-ref refs/remotes/upstream/master HEAD
}

# An added Go test file that is named after a feature, not after a source file.
r=$TMP/testfile; new_go_repo "$r"
printf 'package gopkg\n\nimport "testing"\n\nfunc TestFeatureWorks(t *testing.T) {\n\t_ = Foo()\n}\n' > "$r/gopkg/feature_test.go"
commit "$r" "test: add a feature test" "$SOB"
expect "test file named after a feature fails" 1 "test files    FAIL" --repo "$r"
expect "test name with no package symbol gets a note" 1 "note: gopkg/feature_test.go: TestFeatureWorks" --repo "$r"

# An added source file with its own test file, and a file of test helpers.
r=$TMP/testfile-ok; new_go_repo "$r"
printf 'package gopkg\n\n// Bar returns two.\nfunc Bar() int { return 2 }\n' > "$r/gopkg/bar.go"
printf 'package gopkg\n\nimport "testing"\n\nfunc TestBar(t *testing.T) {\n\tif Bar() != 2 {\n\t\tt.Fatal("want 2")\n\t}\n}\n' > "$r/gopkg/bar_test.go"
printf 'package gopkg\n\nfunc fakeValue() int { return 2 }\n' > "$r/gopkg/fake_test.go"
commit "$r" "feat: add bar" "$SOB"
expect "test file named after its source passes" 0 "test files    ok" --repo "$r"

# An upstream line that changes only in its non-ASCII characters.
r=$TMP/upstream-text; new_go_repo "$r"
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "chore: add baz" "$SOB"
git -C "$r" update-ref refs/remotes/upstream/master HEAD
printf 'package gopkg\n\n// Baz maps a -> b.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "style: use ASCII" "$SOB"
expect "character-only change of an upstream line fails" 1 "upstream text FAIL" --repo "$r"

# An upstream line that the change rewrites keeps its non-ASCII character.
r=$TMP/upstream-kept; new_go_repo "$r"
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "chore: add baz" "$SOB"
git -C "$r" update-ref refs/remotes/upstream/master HEAD
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b, and b \xe2\x86\x92 c.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "docs: say more about baz" "$SOB"
expect "rewritten upstream line keeps its character" 0 "ascii         ok" --repo "$r"
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b \xe2\x80\x94 always.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "docs: say more about baz again" "$SOB"
expect "new non-ASCII character in a rewritten line fails" 1 "ascii         FAIL" --repo "$r"

# A new line in the hunk of a rewritten line does not keep that character.
r=$TMP/upstream-new-line; new_go_repo "$r"
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "chore: add baz" "$SOB"
git -C "$r" update-ref refs/remotes/upstream/master HEAD
printf 'package gopkg\n\n// Baz maps a \xe2\x86\x92 b, always.\n// A new line: c \xe2\x86\x92 d.\nfunc Baz() int { return 3 }\n' > "$r/gopkg/baz.go"
commit "$r" "docs: say more about baz" "$SOB"
expect "new line beside a rewritten line fails" 1 "gopkg/baz.go:4:" --repo "$r"

# An upstream line that changes only in spacing gets a note and passes.
r=$TMP/spacing; new_go_repo "$r"
printf 'package gopkg\n\n// Foo returns one.\nfunc Foo() int  { return 1 }\n' > "$r/gopkg/foo.go"
commit "$r" "style: change spacing" "$SOB"
expect "spacing-only change gets a note" 0 "note: gopkg/foo.go: 1 existing line(s) change only in spacing" --repo "$r"

# A new field that nothing reads, and a new function that only a test calls.
if command -v go >/dev/null 2>&1; then
  r=$TMP/unread-field; new_go_repo "$r"
  printf 'package gopkg\n\ntype box struct {\n\tsize  int\n\tcolor string\n}\n\nfunc newBox() *box { return &box{size: 1, color: "red"} }\n\n// Size returns the size of a new box.\nfunc Size() int { return newBox().size }\n' > "$r/gopkg/box.go"
  commit "$r" "feat: add box" "$SOB"
  expect "new field that nothing reads fails" 1 "field box.color: nothing outside tests reads it" --repo "$r"

  r=$TMP/unread-func; new_go_repo "$r"
  printf 'package gopkg\n\n// Foo returns one.\nfunc Foo() int { return 1 }\n\nfunc onlyForTests() int { return 1 }\n' > "$r/gopkg/foo.go"
  printf '\nfunc TestFooHelper(t *testing.T) {\n\tif onlyForTests() != Foo() {\n\t\tt.Fatal("want equal")\n\t}\n}\n' >> "$r/gopkg/foo_test.go"
  commit "$r" "feat: add a helper" "$SOB"
  expect "new function that only a test calls fails" 1 "func onlyForTests: only tests call it" --repo "$r"

  r=$TMP/unread-ok; new_go_repo "$r"
  printf 'package gopkg\n\n// Foo returns one.\nfunc Foo() int { return one() }\n\nfunc one() int { return 1 }\n' > "$r/gopkg/foo.go"
  commit "$r" "refactor: use a helper" "$SOB"
  expect "new function with a caller passes" 0 "unread        ok" --repo "$r"

  # Reads that are not a plain selector on a local value still count.
  r=$TMP/unread-reads; new_go_repo "$r"
  cat > "$r/gopkg/reads.go" <<'EOF'
package gopkg

import "sync"

type pair[T any] struct{ left T }

// Left returns the left value.
func Left[T any](p pair[T]) T { return p.left }

type entry struct{ size int }

var cache sync.Map

// Put stores a size.
func Put(k string, n int) { cache.Store(k, &entry{size: n}) }

// Size reads a size through a value of an imported type.
func Size(k string) int {
	v, _ := cache.Load(k)
	return v.(*entry).size
}

type key struct {
	name string
	id   int
}

// Seen reports whether the key is in the set.
func Seen(set map[key]bool, n string, i int) bool { return set[key{name: n, id: i}] }

type inner struct{ depth int }

type outer struct{ in inner }

// Same compares two values with a struct inside.
func Same(d int) bool { return outer{in: inner{depth: d}} == outer{} }
EOF
  commit "$r" "feat: add reads" "$SOB"
  expect "generic, imported-value, map-key, and nested reads pass" 0 "unread        ok" --repo "$r"
else
  printf 'skip unread gate tests: go is not installed\n'
fi

# Size: notes on the changed lines, the last push, and the Shape budget.
r=$TMP/size; new_repo "$r"
printf 'a\nb\n' > "$r/new.txt"
commit "$r" "feat: add new" "longhorn/longhorn-1

$SOB"
expect "size counts the changed lines" 0 "size          ok   notes only: 2 changed lines outside vendor/" --repo "$r"
mkdir -p "$r/vendor"; printf 'v\nv\nv\n' > "$r/vendor/v.txt"
commit "$r" "build: vendor" "longhorn/longhorn-1

$SOB"
expect "size skips vendor/" 0 "notes only: 2 changed lines outside vendor/" --repo "$r"
git -C "$r" update-ref refs/remotes/origin/master HEAD
expect "size says when origin is at HEAD" 0 "origin/master: already at HEAD" --repo "$r"
printf 'c\nd\ne\n' >> "$r/new.txt"
commit "$r" "fix: grow" "longhorn/longhorn-1

$SOB"
expect "size reports the growth since the last push" 0 "this push: +3" --repo "$r"
tree=$(git -C "$r" rev-parse --short=8 'HEAD^{tree}')
printf '**Shape:** a.go; 0 new files; about 3 lines of code and 1 line of tests.\n\nReview x tree %s: ok\n' "$tree" > "$TMP/size-ticket.md"
expect "size notes a change over the Shape budget" 0 "over the Shape budget of about 4" --repo "$r" --review "$TMP/size-ticket.md"
printf 'Shape: about 40 lines of code.\n\nReview x tree %s: ok\n' "$tree" > "$TMP/size-ticket2.md"
expect "size inside the Shape budget" 0 "Shape budget about 40" --repo "$r" --review "$TMP/size-ticket2.md"
printf 'Review x tree %s: ok\n' "$tree" > "$TMP/size-ticket3.md"
expect "size notes a ticket with no Shape line" 0 "note: no Shape: line" --repo "$r" --review "$TMP/size-ticket3.md"

# Remote: origin is read with git ls-remote. A tip with a commit of another
# committer that HEAD does not contain fails; a tip of own commits passes.
r=$TMP/remote; new_repo "$r"
git init -q --bare "$TMP/remote-origin.git"
git -C "$r" remote add origin "$TMP/remote-origin.git"
printf 'a\n' > "$r/new.txt"
commit "$r" "feat: add new" "longhorn/longhorn-1

$SOB"
expect "remote passes a branch that origin does not have" 0 "remote        ok   origin/master does not exist" --repo "$r"
git -C "$r" push -q origin master
printf 'b\n' >> "$r/new.txt"
commit "$r" "fix: grow" "longhorn/longhorn-1

$SOB"
expect "remote passes an own tip" 0 "remote        ok   origin/master" --repo "$r"
# A reviewer pushes a commit from another clone.
git clone -q "$TMP/remote-origin.git" "$TMP/remote-reviewer"
printf 'c\n' > "$TMP/remote-reviewer/reviewer.txt"
git -C "$TMP/remote-reviewer" add -A
git -C "$TMP/remote-reviewer" -c user.email=reviewer@example.com -c user.name=Reviewer commit -q -m "fix: reviewer" -m "longhorn/longhorn-1

$SOB"
git -C "$TMP/remote-reviewer" push -q origin master
expect "remote fails when the origin tip is not fetched" 1 "which this checkout does not have" --repo "$r"
git -C "$r" fetch -q origin
expect "remote fails when origin has a commit of another committer" 1 "commits of another committer" --repo "$r"

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
