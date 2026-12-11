#!/usr/bin/env bash
#
# pre-push-check.sh - run the workspace gates on a repository change before a push.
#
# Usage: scripts/pre-push-check.sh --repo <checkout> [--base <git-rev>]
#
# Checks HEAD of <checkout> (under jj, HEAD is @-) against the merge base of
# HEAD and the upstream default branch, or against <git-rev>:
#   working copy  no tracked change outside HEAD (it would not be pushed)
#   commits       no merge commit, a Signed-off-by trailer, an ASCII message,
#                 no GitHub issue or pull request cross-reference in the message
#   ascii         the added lines of the changed files (vendor/ excluded)
#   tests         check-test-diff --upstream: changed or removed upstream tests
#   go imports    go-import-check, when Go files or go.mod changed
#   yaml          new duplicate keys in the changed YAML files
# Every gate runs; the summary lists each result.
# Exit status: 0 all gates pass, 1 a gate failed, 2 usage or environment error.

set -euo pipefail

usage() { sed -n '5,17p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }

repo="" base_arg=""
while [ $# -gt 0 ]; do
  case $1 in
    --repo) [ $# -ge 2 ] && [ -n "$2" ] || usage; repo=$2; shift 2 ;;
    --repo=*) repo=${1#--repo=}; shift ;;
    --base) [ $# -ge 2 ] && [ -n "$2" ] || usage; base_arg=$2; shift 2 ;;
    --base=*) base_arg=${1#--base=}; shift ;;
    -h|--help) usage ;;
    *) printf 'Unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done
[ -n "$repo" ] || usage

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

printf 'repository: %s\nHEAD:       %s %s\nbase:       %s (merge base with %s)\n' \
  "$top" "${head:0:12}" "$(g log -1 --format=%s HEAD)" "${base:0:12}" "${base_ref#refs/remotes/}"
count=$(g rev-list --count "$base..HEAD")
printf 'commits:    %s\n\n' "$count"

results=()
failed=0
record() { # <gate> <status> <detail>
  results+=("$(printf '%-13s %-4s %s' "$1" "$2" "$3")")
  [ "$2" != FAIL ] || failed=1
}
section() { printf '== %s\n' "$1"; }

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

# Commits: linear history, DCO signoff, ASCII-only message.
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
    if ! out=$(printf '%s\n' "$msg" | bash "$ws/agent-skills/commit-message/issue-ref-check.sh" - 2>&1); then
      printf '%s: %s\n' "${c:0:12}" "$out"
      commit_fail=1
    fi
    if ! out=$(printf '%s\n' "$msg" | bash "$ws/agent-skills/ascii-scanner/ascii-checker.sh" --commit-message - 2>&1); then
      printf '%s: message is not ASCII-only\n%s\n' "${c:0:12}" "$out"
      commit_fail=1
    fi
  done
  if [ "$commit_fail" -eq 0 ]; then
    record commits ok "$count commit(s): linear, signed off, ASCII messages, no issue cross-reference"
  else
    record commits FAIL "see the commits section"
  fi
fi

# ASCII: only the lines the change adds.
section "ascii"
if bash "$ws/agent-skills/ascii-scanner/ascii-added-lines.sh" --base "$base" --repo "$top"; then
  record ascii ok "added lines are ASCII-only"
else
  record ascii FAIL "non-ASCII or invisible characters in added lines"
fi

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

printf '\n== summary\n'
printf '%s\n' "${results[@]}"
exit "$failed"
