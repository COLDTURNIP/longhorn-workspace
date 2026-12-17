#!/usr/bin/env bash
# Offline tests for scripts/pr-review-status.sh. A fake gh on PATH prints
# the JSON of a pull request from $FAKE_PR, so no request reaches GitHub.
# Run from the skill directory: bash tests/test_pr_review_status.sh
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../scripts/pr-review-status.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
mkdir -p "$TEMP/bin"
fails=0

cat >"$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2" = "api graphql" ] || { echo "fake gh: unexpected $*" >&2; exit 1; }
printf '{"data":{"repository":{"pullRequest":%s}}}\n' "$FAKE_PR"
FAKE_GH
chmod +x "$TEMP/bin/gh"
export PATH="$TEMP/bin:$PATH"

check() { # <name> <status of the check>
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$2" <<<"$1"; }

# pr <head oid> <head tree> <reviews JSON>
pr() {
  printf '{"url":"https://github.com/o/r/pull/7","headRefOid":"%s","isDraft":false,"body":"",' "$1"
  printf '"commits":{"nodes":[{"commit":{"oid":"%s","tree":{"oid":"%s"}}}]},' "$1" "$2"
  printf '"reviews":{"nodes":%s},"reviewThreads":{"nodes":[]}}' "$3"
}
review() { # <login> <commit oid> <tree oid>
  printf '{"author":{"login":"%s"},"state":"COMMENTED","submittedAt":"2026-12-16T00:00:00Z","body":"Overview","commit":{"oid":"%s","tree":{"oid":"%s"}}}' "$1" "$2" "$3"
}
# Each check reads the status of the command before it.
set +e

out=$(FAKE_PR=$(pr headsha11 treeA "[$(review copilot-pull-request-reviewer headsha11 treeA)]") bash "$SCRIPT" o/r#7)
has "$out" "copilot: 2026-12-16T00:00:00Z on headsha1 (current head): Overview"
check "a review of the head is on the current head" $?

out=$(FAKE_PR=$(pr foldsha11 treeA "[$(review copilot-pull-request-reviewer oldsha111 treeA)]") bash "$SCRIPT" o/r#7)
has "$out" "on oldsha11 (same tree as head foldsha1: the review covers the head; no new request)" && ! has "$out" "PENDING"
check "a review of a commit with the head tree covers the head" $?

out=$(FAKE_PR=$(pr newsha111 treeB "[$(review copilot-pull-request-reviewer oldsha111 treeA)]") bash "$SCRIPT" o/r#7)
has "$out" "on oldsha11 (OLD head; PENDING: no Copilot review of head newsha11 yet)"
check "a review of another tree is pending" $?

out=$(FAKE_PR=$(pr headsha11 treeA "[$(review my-copilot-fan headsha11 treeA)]") bash "$SCRIPT" o/r#7)
has "$out" "copilot: no review" && has "$out" "humans: my-copilot-fan:COMMENTED"
check "a human login with copilot is not a Copilot review" $?

FAKE_PR='{"url":"https://github.com/o/r/pull/7","headRefOid":"newsha111","isDraft":false,"body":"","commits":{"nodes":[]},"reviews":{"nodes":['"$(review copilot-pull-request-reviewer oldsha111 treeA)"']},"reviewThreads":{"nodes":[]}}' \
  bash "$SCRIPT" o/r#7 >"$TEMP/out" 2>&1; s=$?
[ "$s" -eq 0 ] && grep -qF "PENDING" "$TEMP/out"
check "without the head tree, an old review is pending" $?

body_pr() { # <body as a JSON string>
  printf '{"url":"https://github.com/o/r/pull/7","headRefOid":"headsha11","isDraft":false,"body":%s,"commits":{"nodes":[]},"reviews":{"nodes":[]},"reviewThreads":{"nodes":[]}}' "$1"
}
out=$(FAKE_PR=$(body_pr '"# o/r#7 body (draft)\n\nTitle: feat: x\n\n#### Which issue(s) this PR fixes:\nIssue o/r#1\n"') bash "$SCRIPT" o/r#7)
has "$out" "body: DRAFT PREAMBLE posted: # o/r#7 body (draft) | Title: feat: x"
check "a posted draft heading and title line are reported" $?

out=$(FAKE_PR=$(body_pr '"#### Which issue(s) this PR fixes:\nIssue o/r#1\n\n#### What this PR does\nTitle case is fine here.\n"') bash "$SCRIPT" o/r#7)
! has "$out" "DRAFT PREAMBLE"
check "a body that starts with the template has no preamble" $?

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
