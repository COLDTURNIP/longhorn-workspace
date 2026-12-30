#!/usr/bin/env bash
#
# pre-push-check.sh - run the workspace gates on a repository change before a push.
#
# Usage: scripts/pre-push-check.sh --repo <checkout> [--base <git-rev>]
#          (--review <file> | --no-review <reason>)
#
# Checks HEAD of <checkout> (under jj, HEAD is @-) against the merge base of
# HEAD and the upstream default branch, or against <git-rev>:
#   working copy  no tracked change outside HEAD (it would not be pushed)
#   commits       no merge commit, a Signed-off-by trailer directly after
#                 the AI trailer, an ASCII message,
#                 no GitHub issue or pull request cross-reference in the message,
#                 no skill:// and no workspace path (repo/, worktree/,
#                 ticket/) in the message
#   review        <file> holds the record of the review of this tree, a line
#                 "Review <repository> tree <first 8 digits of the tree id of
#                 HEAD>: <result>". --no-review <reason> skips the gate and
#                 shows the reason, for a push that changes only go.mod,
#                 go.sum, vendor/, or commit messages.
#   ascii         the added lines of the changed files (vendor/ excluded)
#   upstream text no existing line rewritten only to replace its non-ASCII
#                 characters; notes on spacing-only and blank-line changes
#   tests         check-test-diff --upstream: changed or removed upstream tests
#   test files    an added Go test file is named after a source file
#   test names    notes: added Go test functions not named after a symbol
#   unread        no new unexported field that nothing reads outside tests,
#                 no new unexported function that only tests call
#   go imports    go-import-check, when Go files or go.mod changed
#   yaml          new duplicate keys in the changed YAML files
#   size          notes only: the changed lines of <base>..HEAD outside
#                 vendor/, the change since the last push of the branch
#                 (origin/<branch> of a branch or jj bookmark at HEAD), and
#                 the line budget of the "Shape:" line of the --review file
#   remote        the branch tip on origin (git ls-remote) holds no commit
#                 of another committer that HEAD does not contain, so a
#                 force-push keeps the work of a reviewer who pushed to the
#                 branch; skip when origin or a branch at HEAD is missing
# Every gate runs; the summary lists each result. A note does not fail a gate.
# Exit status: 0 all gates pass, 1 a gate failed, 2 usage or environment error.

set -euo pipefail

usage() { sed -n '5,39p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }

repo="" base_arg="" review_file="" no_review=""
while [ $# -gt 0 ]; do
  case $1 in
    --repo) [ $# -ge 2 ] && [ -n "$2" ] || usage; repo=$2; shift 2 ;;
    --repo=*) repo=${1#--repo=}; shift ;;
    --base) [ $# -ge 2 ] && [ -n "$2" ] || usage; base_arg=$2; shift 2 ;;
    --base=*) base_arg=${1#--base=}; shift ;;
    --review) [ $# -ge 2 ] && [ -n "$2" ] || usage; review_file=$2; shift 2 ;;
    --review=*) review_file=${1#--review=}; shift ;;
    --no-review) [ $# -ge 2 ] && [ -n "$2" ] || usage; no_review=$2; shift 2 ;;
    --no-review=*) no_review=${1#--no-review=}; shift ;;
    -h|--help) usage ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done
[ -n "$repo" ] || usage
[ -z "$review_file" ] || [ -z "$no_review" ] || {
  printf -- '--review and --no-review exclude each other\n' >&2; usage; }

ws=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || {
  printf 'not a Git checkout: %s\n' "$repo" >&2; exit 2; }
g() { git -C "$top" "$@"; }

if [ -n "$base_arg" ]; then
  base_ref=$base_arg
else
  base_ref=""
  for candidate in refs/remotes/upstream/HEAD refs/remotes/upstream/master \
    refs/remotes/upstream/main refs/remotes/origin/HEAD; do
    if g rev-parse --verify --quiet "$candidate^{commit}" >/dev/null; then
      base_ref=$candidate; break
    fi
  done
  [ -n "$base_ref" ] || { printf 'no upstream ref found in %s; pass --base <git-rev>\n' "$top" >&2; exit 2; }
fi
base=$(g merge-base HEAD "$base_ref" 2>/dev/null) || {
  printf 'no merge base of HEAD and %s in %s\n' "$base_ref" "$top" >&2; exit 2; }
head=$(g rev-parse HEAD)
tree=$(g rev-parse "HEAD^{tree}")

printf 'repository: %s\nHEAD:       %s %s\ntree:       %s\nbase:       %s (merge base with %s)\n' \
  "$top" "${head:0:12}" "$(g log -1 --format=%s HEAD)" "${tree:0:12}" "${base:0:12}" "${base_ref#refs/remotes/}"
count=$(g rev-list --count "$base..HEAD")
printf 'commits:    %s\n\n' "$count"

results=()
failed=0
record() { # <gate> <status> <detail>
  results+=("$(printf '%-13s %-4s %s' "$1" "$2" "$3")")
  [ "$2" != FAIL ] || failed=1
}
section() { printf '== %s\n' "$1"; }
diff_gate() { # <gate in the summary> <gate of diff_gates.py> <ok detail> <FAIL detail>
  local rc
  set +e
  python3 -I "$ws/scripts/lib/diff_gates.py" "$2" --repo "$top" --base "$base"
  rc=$?
  set -e
  case $rc in
    0) record "$1" ok "$3" ;;
    1) record "$1" FAIL "$4" ;;
    3) record "$1" skip "did not run; see its section" ;;
    *) record "$1" FAIL "diff_gates.py exit $rc" ;;
  esac
}

# Working copy: a tracked change outside HEAD is not part of the push.
section "working copy"
if g diff --quiet HEAD --; then
  record "working copy" ok "no tracked change outside HEAD"
else
  g diff --stat HEAD -- | tail -n 5
  record "working copy" FAIL "tracked changes are not in HEAD; commit them or start a new change"
fi
untracked=$(g ls-files --others --exclude-standard | wc -l)
[ "$untracked" -eq 0 ] || printf 'note: %s untracked file(s); the other gates read them too\n' "$untracked"

# Commits: linear history, DCO signoff after the AI trailer, ASCII-only
# message, no reference that only the workspace can resolve. A path counts
# only at the start of a word or after ./, so spdk_repo/ or owner/repo/ do
# not match. Keep the expression equal to the one in scripts/pr-sync.sh.
workspace_ref_re='skill://|(^|[^[:alnum:]_./-])(\./)?(repo|worktree|ticket)/'
ai_trailer_re='^(Co-authored-by: [^<>]*[^<> ] <[^<>@ ]+@[^<>@ ]+>|Assisted-by: [^<>]*[^<> ])$'
# Names of AI tools that must not certify the DCO in a Signed-off-by line.
ai_signoff_re='^Signed-off-by: .*(AI Collective|Claude|Copilot|ChatGPT|GPT-|Codex|Gemini|Cursor|anthropic[.]com|openai[.]com)'
section "commits"
if [ "$count" -eq 0 ]; then
  record commits FAIL "no commit between the base and HEAD"
else
  commit_fail=0
  merges=$(g rev-list --merges "$base..HEAD")
  if [ -n "$merges" ]; then
    printf 'merge commit: %s\n' $merges
    commit_fail=1
  fi
  for c in $(g rev-list --reverse "$base..HEAD"); do
    msg=$(g log -1 --format=%B "$c")
    if ! printf '%s\n' "$msg" | grep -Eq '^Signed-off-by: .+ <[^<>@ ]+@[^<>@ ]+>$'; then
      printf '%s: no Signed-off-by trailer\n' "${c:0:12}"
      commit_fail=1
    fi
    # AI attribution (longhorn/longhorn CONTRIBUTING.md, "AI-Assisted
    # Contributions"): the workspace trailer, on the line directly before
    # the first Signed-off-by line.
    ai_ok=$(printf '%s\n' "$msg" | awk -v re="$ai_trailer_re" '
      /^Signed-off-by: / { if (!seen) { ok = (prev ~ re) }; seen = 1 }
      { prev = $0 }
      END { print (ok ? 1 : 0) }')
    if [ "$ai_ok" != 1 ]; then
      printf '%s: no AI trailer directly before Signed-off-by; want "Co-authored-by: <AI tool name> <email>" (or "Assisted-by: <AI tool name>")\n' "${c:0:12}"
      commit_fail=1
    fi
    if printf '%s\n' "$msg" | grep -Eiq "$ai_signoff_re"; then
      printf '%s: an AI name in a Signed-off-by line\n' "${c:0:12}"
      commit_fail=1
    fi
    if ! out=$(printf '%s\n' "$msg" | bash "$ws/agent-skills/commit-message/issue-ref-check.sh" - 2>&1); then
      printf '%s: %s\n' "${c:0:12}" "$out"
      commit_fail=1
    fi
    if ! out=$(printf '%s\n' "$msg" | bash "$ws/agent-skills/ascii-scanner/ascii-checker.sh" --commit-message - 2>&1); then
      printf '%s: message is not ASCII-only\n%s\n' "${c:0:12}" "$out"
      commit_fail=1
    fi
    set +e
    out=$(printf '%s\n' "$msg" | grep -nE "$workspace_ref_re")
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      printf '%s: message names skill:// or a workspace path; use longhorn/<repository> or a public link\n%s\n' \
        "${c:0:12}" "$(sed 's/^/  /' <<<"$out")"
      commit_fail=1
    elif [ "$rc" -ne 1 ]; then
      printf '%s: grep exit %s in the workspace path check\n' "${c:0:12}" "$rc"
      commit_fail=1
    fi
  done
  if [ "$commit_fail" -eq 0 ]; then
    record commits ok "$count commit(s): linear, signed off, AI trailer, ASCII messages, no issue cross-reference, no workspace path"
  else
    record commits FAIL "see the commits section"
  fi
fi

# Review: the record of the review of this tree, or the reason there is none.
section "review"
if [ -n "$no_review" ]; then
  printf 'no review: %s\n' "$no_review"
  record review skip "no review: $no_review"
elif [ -z "$review_file" ]; then
  printf 'Review the feature commits (repo/AGENTS.md, "Review and pull request text"),\nwrite this line into the ticket Comments, and pass --review <ticket file>:\n  Review %s tree %s: <result>\n' \
    "$(basename "$top")" "${tree:0:8}"
  record review FAIL "no --review <file> and no --no-review <reason>"
elif [ ! -f "$review_file" ]; then
  record review FAIL "no such file: $review_file"
elif line=$(grep -E -m 1 "Review .*${tree:0:8}[0-9a-f]*: *[^ <]" "$review_file"); then
  printf '%s\n' "$line"
  record review ok "record for tree ${tree:0:8} in $review_file"
else
  printf 'no line "Review ... %s: <result>" with a result in %s; a changed tree needs a new review\n' "${tree:0:8}" "$review_file"
  record review FAIL "no Review line for tree ${tree:0:8} in $review_file"
fi

# ASCII: only the lines the change adds.
section "ascii"
if bash "$ws/agent-skills/ascii-scanner/ascii-added-lines.sh" --base "$base" --repo "$top"; then
  record ascii ok "added lines are ASCII-only"
else
  record ascii FAIL "non-ASCII or invisible characters in added lines"
fi

# Upstream text: an existing line keeps its bytes when the change does not need it.
section "upstream text"
diff_gate "upstream text" upstream-text "no existing line lost only its non-ASCII characters; read any note" \
  "existing lines changed only in characters; restore them"

# Tests: an existing upstream test case needs the user's explicit approval.
section "tests"
set +e
bash "$ws/agent-skills/check-test-diff/check_test_diff.sh" --repo "$top" --upstream --base "$base"
rc=$?
set -e
case $rc in
  0) record tests ok "no upstream test lost or changed lines; read any listed added hunks" ;;
  1) record tests FAIL "upstream test files changed; each needs the user's explicit approval" ;;
  *) record tests FAIL "check-test-diff exit $rc" ;;
esac

# Test files: tests live in the test file of the source file they test.
section "test files"
diff_gate "test files" test-files "each added Go test file matches a source file" \
  "an added Go test file matches no source file; move its tests, or the user approves it"

# Test names: notes for the reviewer; they do not fail the gate.
section "test names"
diff_gate "test names" test-names "notes only; read the section" "unexpected finding"

# Unread: a new field or function has a user outside the tests.
section "unread"
diff_gate unread unread "no new write-only field and no new test-only function" \
  "a new field or function has no user outside tests; remove it, or the user approves it"

# Go imports: only when Go source or go.mod changed.
section "go imports"
go_changed=$( { g diff --name-only "$base" -- '*.go' 'go.mod' ':(exclude)vendor';
  g ls-files --others --exclude-standard -- '*.go'; } | wc -l)
if [ "$go_changed" -eq 0 ]; then
  record "go imports" skip "no Go file or go.mod changed"
elif python3 -I "$ws/agent-skills/go-import-check/scripts/check.py" --base "$base" "$top"; then
  record "go imports" ok "$go_changed changed Go path(s)"
else
  record "go imports" FAIL "go-import-check failed"
fi

# YAML: duplicate keys that the base does not already have.
section "yaml"
mapfile -t yaml_files < <(g diff --name-only --diff-filter=ACMR "$base" -- '*.yaml' '*.yml' ':(exclude)vendor')
if [ ${#yaml_files[@]} -eq 0 ]; then
  record yaml skip "no YAML file changed"
else
  abs=()
  for f in "${yaml_files[@]}"; do abs+=("$top/$f"); done
  if bash "$ws/scripts/yaml-duplicate-key-check.sh" --base "$base" "${abs[@]}"; then
    record yaml ok "${#yaml_files[@]} changed YAML file(s)"
  else
    record yaml FAIL "new duplicate keys"
  fi
fi

# Size: notes that make the growth of a change visible; never a failure.
section "size"
changed_lines() { # <from> <to>: insertions plus deletions outside vendor/
  g diff --shortstat "$1" "$2" -- . ':(exclude)vendor' |
    awk '{ n = 0; for (i = 1; i < NF; i++) if ($(i + 1) ~ /^(insertion|deletion)/) n += $i; print n } END { if (NR == 0) print 0 }'
}
size_now=$(changed_lines "$base" HEAD)
size_detail="$size_now changed lines outside vendor/"
printf 'base..HEAD: %s changed lines outside vendor/\n' "$size_now"
pushed=""
for b in $(g for-each-ref --points-at HEAD --format='%(refname:short)' refs/heads); do
  if g rev-parse --verify --quiet "refs/remotes/origin/$b^{commit}" >/dev/null; then
    pushed=$b; break
  fi
done
if [ -n "$pushed" ]; then
  pushed_head=$(g rev-parse "refs/remotes/origin/$pushed")
  if [ "$pushed_head" = "$head" ]; then
    printf 'origin/%s: already at HEAD\n' "$pushed"
  else
    pushed_base=$(g merge-base "$pushed_head" "$base_ref" 2>/dev/null || true)
    if [ -n "$pushed_base" ]; then
      size_pushed=$(changed_lines "$pushed_base" "$pushed_head")
      delta=$((size_now - size_pushed))
      [ "$delta" -lt 0 ] || delta="+$delta"
      printf 'origin/%s: %s changed lines; this push: %s\n' "$pushed" "$size_pushed" "$delta"
      size_detail="$size_detail; last push $size_pushed ($delta)"
    fi
  fi
else
  printf 'no origin branch of a branch at HEAD: first push, or a detached HEAD\n'
fi
if [ -n "$review_file" ] && [ -f "$review_file" ]; then
  if shape=$(grep -m 1 -E '^\*{0,2}Shape:' "$review_file"); then
    # grep finds no count in a Shape: line without one; that is a note, not a failure.
    budget=$({ grep -oE '[0-9]+ lines?' <<<"$shape" || true; } | awk '{ n += $1 } END { print n + 0 }')
    if [ "$budget" -gt 0 ]; then
      printf 'Shape budget: about %s lines (%s)\n' "$budget" "$review_file"
      if [ "$size_now" -gt "$budget" ]; then
        printf 'note: %s changed lines are more than the Shape budget of about %s; trim the change, or give the reason in the ticket Comments\n' "$size_now" "$budget"
        size_detail="$size_detail; over the Shape budget of about $budget"
      else
        size_detail="$size_detail; Shape budget about $budget"
      fi
    else
      printf 'note: the Shape: line of %s has no line count\n' "$review_file"
    fi
  else
    printf 'note: no Shape: line in %s (docs/agents/issue-tracker.md)\n' "$review_file"
  fi
fi
record size ok "notes only: $size_detail"

# Remote: a force-push replaces the branch on origin. jj imports a commit
# that a reviewer pushed as the origin position, so --force-with-lease does
# not stop it. Read the tip from origin itself.
section "remote"
remote_branch=""
for b in $(g for-each-ref --points-at HEAD --format='%(refname:short)' refs/heads); do
  remote_branch=$b; break
done
if ! g remote get-url origin >/dev/null 2>&1; then
  record remote skip "no origin remote"
elif [ -z "$remote_branch" ]; then
  record remote skip "no branch or jj bookmark at HEAD"
elif ! remote_tip=$(timeout 60 git -C "$top" ls-remote origin "refs/heads/$remote_branch" 2>/dev/null | cut -f1); then
  record remote FAIL "cannot read origin/$remote_branch (git ls-remote); approve the SSH key, then run again"
elif [ -z "$remote_tip" ]; then
  record remote ok "origin/$remote_branch does not exist: first push"
elif [ "$remote_tip" = "$head" ]; then
  record remote ok "origin/$remote_branch is at HEAD"
elif ! g cat-file -e "$remote_tip^{commit}" 2>/dev/null; then
  record remote FAIL "origin/$remote_branch is at ${remote_tip:0:12}, which this checkout does not have; fetch it and compare before the push"
else
  me=$(g config user.email 2>/dev/null || true)
  [ -n "$me" ] || me=$(jj -R "$top" config get user.email 2>/dev/null || true)
  others=$(g log --format='%h %ce %s' "$head..$remote_tip" | awk -v me="$me" '$2 != me')
  if [ -n "$others" ]; then
    printf 'origin/%s (%s) has commits of another committer that HEAD does not contain:\n%s\n' \
      "$remote_branch" "${remote_tip:0:12}" "$others"
    record remote FAIL "origin/$remote_branch has commits of another committer; rebase onto them or ask the user"
  else
    record remote ok "origin/$remote_branch (${remote_tip:0:12}) holds only own commits"
  fi
fi

printf '\n== summary\n'
printf '%s\n' "${results[@]}"
exit "$failed"
