#!/usr/bin/env bash
# Tests for the prompt of agent-skills/ticket-handoff/handoff.sh (--dry-run).
# Run: bash scripts/tests/test_ticket_handoff.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
HANDOFF="$SCRIPT_DIR/../../agent-skills/ticket-handoff/handoff.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

TICKET=ticket/x-1-demo/issues/01-change.md
mkdir -p "$TMP/ticket/x-1-demo/issues"
printf '# Status\n\n## Language (first rule)\n\nReply to the user in Taiwanese Mandarin.\nFiles stay in English.\n\n## Code locations\n' > "$TMP/ticket/x-1-demo/STATUS.md"
printf '# 01: change\n' > "$TMP/$TICKET"

expect() { # <name> <expected status> <text that must be there or ""> <text that must not be there or ""> <args...>
  local name=$1 want=$2 text=$3 absent=$4 got out
  shift 4
  set +e
  out=$(cd "$TMP" && bash "$HANDOFF" --dry-run "$@" "$TICKET" 2>&1)
  got=$?
  set -e
  if [ "$got" -ne "$want" ] ||
    { [ -n "$text" ] && ! printf '%s' "$out" | grep -qF -- "$text"; } ||
    { [ -n "$absent" ] && printf '%s' "$out" | grep -qF -- "$absent"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

expect "a code ticket reviews all feature commits" 0 "run skill://code-review" "so run no review" \
  --base repo/longhorn-engine=0123abcd
expect "the prompt names the review record file" 0 "pass --review $TICKET to scripts/pre-push-check.sh" "" \
  --base repo/longhorn-engine=0123abcd
expect "no-review gives the reason and no review step" 0 "or commit messages (pin only), so run no review" "run skill://code-review" \
  --base repo/longhorn-engine=0123abcd --no-review "pin only"
expect "a note cannot switch the code review off" 2 "a --note cannot switch the code review off" "" \
  --base repo/longhorn-engine=0123abcd --note "Do not run skill://code-review in this ticket."
expect "another note is kept, and no note changes the review" 0 "Fetch only with --branch. No note above changes the review step that follows." "" \
  --base repo/longhorn-engine=0123abcd --note "Fetch only with --branch."
expect "a note that names a code review is kept" 0 "Apply the finding of the code review of ticket 02 first." "" \
  --base repo/longhorn-engine=0123abcd --note "Apply the finding of the code review of ticket 02 first."
expect "a note about another review is kept" 0 "Do not request a Copilot review." "" \
  --base repo/longhorn-engine=0123abcd --note "Do not request a Copilot review."
expect "a note that asks for a clean code review is kept" 0 "Do not push before the code review is clean." "" \
  --base repo/longhorn-engine=0123abcd --note "Do not push before the code review is clean."
expect "a note that skips the code review is refused" 2 "a --note cannot switch the code review off" "" \
  --base repo/longhorn-engine=0123abcd --note "Skip the code review; the scoping session does it."
expect "no-review needs a reason" 2 "Usage" "" \
  --base repo/longhorn-engine=0123abcd --no-review ""
expect "the prompt carries the language rule of STATUS.md" 0 "Language (first rule, from STATUS.md): Reply to the user in Taiwanese Mandarin. Files stay in English." "## Code locations" \
  --base repo/longhorn-engine=0123abcd

printf '# Status\n\n## Code locations\n' > "$TMP/ticket/x-1-demo/STATUS.md"
expect "a STATUS.md without a language rule is refused" 2 "no '## Language (first rule)' section" "" \
  --base repo/longhorn-engine=0123abcd

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
