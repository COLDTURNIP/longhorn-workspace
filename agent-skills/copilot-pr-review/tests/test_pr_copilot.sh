#!/usr/bin/env bash
# Offline tests for scripts/pr-copilot.sh. A fake gh answers with
# representative GitHub JSON and applies the --jq filter of the script with
# jq, as the real gh does. A fake hc runs the background wait in an empty
# environment, as a real hc terminal does. No request reaches GitHub.
# Run from the skill directory: bash tests/test_pr_copilot.sh
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../scripts/pr-copilot.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
mkdir -p "$TEMP/bin" "$TEMP/bin-nohc" "$TEMP/state"
export FAKE_STATE="$TEMP/state" GH_FAKE_LOG="$TEMP/gh.log" HC_FAKE_LOG="$TEMP/hc.log"
export PR_COPILOT_POLL_SECONDS=0 TMPDIR="$TEMP" PR_COPILOT_STATE_DIR="$TEMP/pcstate"
unset PR_REVIEW_OWNER GH_TOKEN
fails=0

cat >"$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
# Answers with JSON and applies --jq, as the real gh does.
set -euo pipefail
printf '%s\n' "$*" >>"$GH_FAKE_LOG"
state() { cat "$FAKE_STATE/$1" 2>/dev/null || echo "$2"; }
filter='.'
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[i]}" = --jq ] && filter=${args[i + 1]}
done
answer() { jq -r "$filter" <<<"$1"; }
HEAD=headsha
case "$1 $2" in
  "repo view") answer '{"nameWithOwner":"cur/here","owner":{"login":"cur"}}' ;;
  "pr view") answer "{\"reviewRequests\":$(state requests '[]')}" ;;
  "pr edit") ;;
  "api graphql")
    case " $* " in
      *"resolveReviewThread"*) answer '{"data":{"resolveReviewThread":{"thread":{"isResolved":true}}}}' ;;
      *"reviewThreads"*)
        t() { printf '{"id":"T%s","isResolved":false,"comments":{"nodes":[{"databaseId":%s,"author":{"login":"%s"}}]}}' "$1" "$1" "$2"; }
        answer "{\"data\":{\"repository\":{\"pullRequest\":{\"reviewThreads\":{\"nodes\":[$(t 11 copilot-pull-request-reviewer),$(t 12 alice),$(t 13 my-copilot-fan)]}}}}}" ;;
      *"headRefOid"*)
        # reviewed_after: the number of polls that see no Copilot review on
        # the head. Before that, Copilot reviewed an old head only, and a
        # human with "copilot" in the login reviewed the head.
        n=$(state polls 0); echo $((n + 1)) >"$FAKE_STATE/polls"
        reviews='{"author":{"login":"copilot-pull-request-reviewer"},"commit":{"oid":"oldsha"},"submittedAt":"2026-01-01T00:00:00Z"},{"author":{"login":"my-copilot-fan"},"commit":{"oid":"headsha"},"submittedAt":"2026-06-01T00:00:00Z"}'
        # old_head_review: Copilot already reviewed the head before the
        # last request (a request after replies, with no push).
        if [ -e "$FAKE_STATE/old_head_review" ]; then
          reviews="$reviews,{\"author\":{\"login\":\"copilot-pull-request-reviewer\"},\"commit\":{\"oid\":\"$HEAD\"},\"submittedAt\":\"2026-01-01T00:00:00Z\"}"
        fi
        if [ "$n" -ge "$(state reviewed_after 999)" ]; then
          reviews="$reviews,{\"author\":{\"login\":\"copilot-pull-request-reviewer\"},\"commit\":{\"oid\":\"$HEAD\"},\"submittedAt\":\"2026-06-01T00:00:00Z\"}"
        fi
        answer "{\"data\":{\"repository\":{\"pullRequest\":{\"headRefOid\":\"$HEAD\",\"reviews\":{\"nodes\":[$reviews]}}}}}" ;;
    esac ;;
  "api repos/"*) answer '{"html_url":"https://github.com/o/r/pull/7#discussion_r1"}' ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
FAKE_GH
cp "$TEMP/bin/gh" "$TEMP/bin-nohc/gh"

cat >"$TEMP/bin/hc" <<'FAKE_HC'
#!/usr/bin/env bash
# run: start nothing; run the command at once in an empty environment, as a
# new hc terminal gets no environment of the caller.
set -euo pipefail
printf '%s\n' "$*" >>"$HC_FAKE_LOG"
case $1 in
  ls) [ ! -e "$FAKE_STATE/hc_down" ] ;;
  run)
    [ ! -e "$FAKE_STATE/hc_fail" ] || { echo '{"error":{"kind":"spawn_failed"}}'; exit 1; }
    if [ -e "$FAKE_STATE/hc_taken" ]; then
      echo '{"error":{"kind":"name_taken","message":"a live terminal is already named"}}'; exit 1
    fi
    shift
    while [ "$1" != -- ]; do shift; done
    shift
    for a in "$@"; do
      case $a in */pr-copilot-env.*)
        cp -p "$a" "$FAKE_STATE/envfile"
        [ ! -e "$FAKE_STATE/hc_drop_env" ] || rm -f -- "$a" ;;
      esac
    done
    set +e
    env -i HOME="$HOME" PATH=/usr/bin:/bin GH_FAKE_LOG="$GH_FAKE_LOG" FAKE_STATE="$FAKE_STATE" \
      "$@" >"$FAKE_STATE/child.out" 2>&1
    echo $? >"$FAKE_STATE/child.rc"
    echo '{"address":"t9","name":"x","state":"live"}' ;;
  get) cat "$FAKE_STATE/hc_get" ;;
  *) exit 1 ;;
esac
FAKE_HC
chmod +x "$TEMP/bin/gh" "$TEMP/bin-nohc/gh" "$TEMP/bin/hc"
BASE_PATH=$PATH
export PATH="$TEMP/bin:$BASE_PATH"

check() { # <name> <status of the check>
  if [ "$2" -eq 0 ]; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$2" <<<"$1"; }
line_of() { grep -n -- "$1" "$GH_FAKE_LOG" | head -1 | cut -d: -f1; }
reset() {
  rm -rf -- "${FAKE_STATE:?}"/* "$GH_FAKE_LOG" "$HC_FAKE_LOG" "$TEMP"/pr-copilot-env.* "$PR_COPILOT_STATE_DIR"
  touch "$GH_FAKE_LOG" "$HC_FAKE_LOG"
}
# Each check reads the status of the command before it.
set +e

# request
reset; echo '[{"__typename":"User","login":"my-copilot-fan"}]' >"$FAKE_STATE/requests"
out=$(bash "$SCRIPT" request o/r#7)
check "request exits 0" $?
v=$(line_of '^pr view 7 -R o/r --json reviewRequests'); e=$(line_of '^pr edit 7 -R o/r --add-reviewer @copilot$')
[ -n "$v" ] && [ -n "$e" ] && [ "$v" -lt "$e" ]
check "request reads the review requests, then runs gh pr edit --add-reviewer @copilot" $?
has "$out" "requested Copilot on https://github.com/o/r/pull/7"; check "request prints the pull request" $?
grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$PR_COPILOT_STATE_DIR/o_r_7.requested"
check "request records its UTC time" $?

reset; echo '[{"__typename":"Bot","login":"copilot-pull-request-reviewer"}]' >"$FAKE_STATE/requests"
out=$(bash "$SCRIPT" request o/r#7)
check "request with a pending Copilot request exits 0" $?
! grep -q '^pr edit' "$GH_FAKE_LOG"; check "request skips a second request" $?
has "$out" "already a requested reviewer"; check "request says why it skips" $?

# targets
reset; bash "$SCRIPT" request r#7 >/dev/null
grep -q -- '-R cur/r ' "$GH_FAKE_LOG"; check "name#n takes the owner of the current repository" $?
reset; PR_REVIEW_OWNER=team bash "$SCRIPT" request r#7 >/dev/null
grep -q -- '-R team/r ' "$GH_FAKE_LOG"; check "name#n takes the owner from PR_REVIEW_OWNER" $?
reset; PR_REVIEW_OWNER=team bash "$SCRIPT" request 7 >/dev/null
grep -q -- '-R cur/here ' "$GH_FAKE_LOG"; check "a bare number takes the current repository" $?
reset; bad=0
for t in o/r#x o/r#8#9 o/r#0 a/b/c#7 /r#7 o/#7 '#'; do
  bash "$SCRIPT" request "$t" >/dev/null 2>&1; [ $? -eq 2 ] || bad=1
done
bash "$SCRIPT" nothing o/r#7 >/dev/null 2>&1; [ $? -eq 2 ] || bad=1
[ "$bad" -eq 0 ] && [ ! -s "$GH_FAKE_LOG" ]; check "a bad target or action exits 2 before any gh call" $?

# reply
reset; echo "Not valid: see decision D3." >"$TEMP/body.md"
out=$(bash "$SCRIPT" reply o/r#7 11 "$TEMP/body.md")
check "reply to a Copilot thread exits 0" $?
grep -q '^api repos/o/r/pulls/7/comments/11/replies' "$GH_FAKE_LOG" && grep -q 'resolveReviewThread' "$GH_FAKE_LOG"
check "reply posts and resolves" $?
reset; out=$(bash "$SCRIPT" reply o/r#7 11 "$TEMP/body.md" --no-resolve); s=$?
[ "$s" -eq 0 ] && has "$out" "replied: " && ! grep -q 'resolveReviewThread' "$GH_FAKE_LOG"
check "reply --no-resolve posts and does not resolve" $?
for id in 12 13; do
  reset; err=$(bash "$SCRIPT" reply o/r#7 "$id" "$TEMP/body.md" 2>&1 >/dev/null); s=$?
  [ "$s" -eq 1 ] && has "$err" "write a draft for the user" && ! grep -q '^api repos/' "$GH_FAKE_LOG"
  check "reply refuses the human thread $id and posts nothing" $?
done

# wait in the foreground
reset; echo 2 >"$FAKE_STATE/reviewed_after"
out=$(bash "$SCRIPT" wait o/r#7 --timeout 30)
check "wait exits 0 when Copilot reviewed the head" $?
[ "$(grep -c 'headRefOid' "$GH_FAKE_LOG")" -eq 3 ]
check "wait ignores a Copilot review of an old head and a human login with copilot" $?
[ ! -s "$HC_FAKE_LOG" ]; check "wait without --bg does not use hc" $?
reset
bash "$SCRIPT" wait o/r#7 --timeout 0 >/dev/null 2>&1; s=$?
[ "$s" -eq 1 ]; check "wait exits 1 on a timeout" $?

# wait for a review after the request (same head)
recorded="$PR_COPILOT_STATE_DIR/o_r_7.requested"
reset; touch "$FAKE_STATE/old_head_review"
out=$(bash "$SCRIPT" wait o/r#7 --timeout 30); s=$?
[ "$s" -eq 0 ] && [ "$(grep -c 'headRefOid' "$GH_FAKE_LOG")" -eq 1 ]
check "wait with no recorded request counts an earlier review of the head" $?
reset; touch "$FAKE_STATE/old_head_review"; echo 2 >"$FAKE_STATE/reviewed_after"
mkdir -p "$PR_COPILOT_STATE_DIR"; echo 2026-03-01T00:00:00Z >"$recorded"
out=$(bash "$SCRIPT" wait o/r#7 --timeout 30); s=$?
[ "$s" -eq 0 ] && [ "$(grep -c 'headRefOid' "$GH_FAKE_LOG")" -eq 3 ] && has "$out" "after 2026-03-01T00:00:00Z"
check "wait after a recorded request ignores the earlier review of the head" $?
[ ! -e "$recorded" ]; check "wait removes the recorded time after the review" $?
reset; touch "$FAKE_STATE/old_head_review"; echo 1 >"$FAKE_STATE/reviewed_after"
mkdir -p "$PR_COPILOT_STATE_DIR"; echo 2026-02-01T00:00:00Z >"$recorded"
out=$(bash "$SCRIPT" wait o/r#7 --timeout 30 --since 2026-03-01T00:00:00Z); s=$?
[ "$s" -eq 0 ] && [ "$(grep -c 'headRefOid' "$GH_FAKE_LOG")" -eq 2 ] && [ -e "$recorded" ]
check "wait --since ignores earlier reviews and keeps the recorded time" $?
reset; touch "$FAKE_STATE/old_head_review"
bash "$SCRIPT" wait o/r#7 --timeout 0 --since 2026-07-01T00:00:00Z >/dev/null 2>&1; s=$?
[ "$s" -eq 1 ]; check "wait --since after every review times out" $?
reset; bad=0
for t in yesterday '2026-03-01 00:00:00' '2026-03-01T00:00:00Z"' 2026-03-01T00:00:00; do
  bash "$SCRIPT" wait o/r#7 --since "$t" >/dev/null 2>&1; [ $? -eq 2 ] || bad=1
done
[ "$bad" -eq 0 ] && [ ! -s "$GH_FAKE_LOG" ]; check "wait --since rejects a malformed time before any gh call" $?
reset; mkdir -p "$PR_COPILOT_STATE_DIR"; echo 'x" or true' >"$recorded"
bash "$SCRIPT" wait o/r#7 --timeout 0 >/dev/null 2>&1; s=$?
[ "$s" -eq 2 ]; check "wait refuses a malformed recorded time" $?

# wait --bg with hc
reset; echo 1 >"$FAKE_STATE/reviewed_after"; fake_cred=fake-gh-value
out=$(GH_TOKEN="$fake_cred" bash "$SCRIPT" wait o/r#7 --bg --timeout 60)
check "wait --bg with hc exits 0" $?
grep -qE -- '^run --bg --json --name copilot-7-[0-9]+ --label pr=o/r#7 --cwd ' "$HC_FAKE_LOG"
check "wait --bg starts a terminal named for the number and labeled with the target" $?
! grep -qF -- "$fake_cred" "$HC_FAKE_LOG"; check "wait --bg keeps the token out of the command line" $?
grep -q '^export GH_TOKEN=' "$FAKE_STATE/envfile" && [ "$(stat -c %a "$FAKE_STATE/envfile")" = 600 ]
check "wait --bg gives the token to the terminal in a private file" $?
[ "$(cat "$FAKE_STATE/child.rc")" = 0 ] && grep -q 'Copilot reviewed the current head of o/r#7' "$FAKE_STATE/child.out"
check "the terminal loads the environment and runs the wait to its end" $?
! ls "$TEMP"/pr-copilot-env.* >/dev/null 2>&1; check "the terminal removes the environment file" $?
has "$out" "next: hc wait t9" && has "$out" "then: hc read t9 --lines 5; hc rm t9"
check "wait --bg prints the hc wait and hc read commands" $?
reset; touch "$FAKE_STATE/old_head_review"; echo 1 >"$FAKE_STATE/reviewed_after"
mkdir -p "$PR_COPILOT_STATE_DIR"; echo 2026-03-01T00:00:00Z >"$recorded"
bash "$SCRIPT" wait o/r#7 --bg --timeout 30 >/dev/null
[ "$(cat "$FAKE_STATE/child.rc")" = 0 ] && grep -q 'after 2026-03-01T00:00:00Z' "$FAKE_STATE/child.out" && [ ! -e "$recorded" ]
check "the terminal reads the recorded request time" $?
reset; touch "$FAKE_STATE/old_head_review"; echo 1 >"$FAKE_STATE/reviewed_after"
bash "$SCRIPT" wait o/r#7 --bg --timeout 30 --since 2026-03-01T00:00:00Z >/dev/null
[ "$(cat "$FAKE_STATE/child.rc")" = 0 ] && grep -q 'after 2026-03-01T00:00:00Z' "$FAKE_STATE/child.out"
check "wait --bg passes --since to the terminal" $?
reset; echo 99 >"$FAKE_STATE/reviewed_after"
bash "$SCRIPT" wait o/r#7 --bg --timeout 0 >/dev/null
[ "$(cat "$FAKE_STATE/child.rc")" = 1 ]; check "the terminal exits 1 on a timeout" $?
reset; touch "$FAKE_STATE/hc_drop_env"
bash "$SCRIPT" wait o/r#7 --bg --timeout 0 >/dev/null
[ "$(cat "$FAKE_STATE/child.rc")" = 2 ] && grep -q 'cannot load' "$FAKE_STATE/child.out"
check "the terminal stops with exit 2 when it cannot load the environment" $?

reset; touch "$FAKE_STATE/hc_taken"; echo '{"address":"t5","state":"live","labels":{"pr":"o/r#7"}}' >"$FAKE_STATE/hc_get"
out=$(bash "$SCRIPT" wait o/r#7 --bg)
check "wait --bg with a running wait for the same target exits 0" $?
has "$out" "already runs in hc terminal t5" && has "$out" "next: hc wait t5"; check "wait --bg reuses that wait" $?
! ls "$TEMP"/pr-copilot-env.* >/dev/null 2>&1; check "wait --bg removes the unused environment file" $?
reset; touch "$FAKE_STATE/hc_taken"; echo '{"address":"t5","state":"live","labels":{"pr":"x/r#7"}}' >"$FAKE_STATE/hc_get"
err=$(bash "$SCRIPT" wait o/r#7 --bg 2>&1 >/dev/null); s=$?
[ "$s" -eq 2 ] && has "$err" "is not a wait for o/r#7"; check "wait --bg refuses a terminal of another target" $?
reset; touch "$FAKE_STATE/hc_fail"
bash "$SCRIPT" wait o/r#7 --bg >/dev/null 2>&1; s=$?
[ "$s" -eq 2 ] && ! ls "$TEMP"/pr-copilot-env.* >/dev/null 2>&1
check "wait --bg exits 2 and removes the file when hc cannot start" $?

# wait --bg without hc
reset; touch "$FAKE_STATE/hc_down"; echo 1 >"$FAKE_STATE/reviewed_after"
out=$(bash "$SCRIPT" wait o/r#7 --bg --timeout 30 2>"$TEMP/err")
check "wait --bg with hc down exits 0 after the review" $?
grep -q 'hc is not available; waiting in the foreground' "$TEMP/err" && ! grep -q '^run' "$HC_FAKE_LOG"
check "wait --bg with hc down polls in the foreground" $?
if PATH="$TEMP/bin-nohc:/usr/bin:/bin" command -v hc >/dev/null; then
  printf 'skip wait --bg without an hc program (hc is in /usr/bin or /bin)\n'
else
  reset; echo 1 >"$FAKE_STATE/reviewed_after"
  PATH="$TEMP/bin-nohc:/usr/bin:/bin" bash "$SCRIPT" wait o/r#7 --bg --timeout 30 >/dev/null 2>"$TEMP/err"; s=$?
  [ "$s" -eq 0 ] && grep -q 'waiting in the foreground' "$TEMP/err"
  check "wait --bg without an hc program polls in the foreground" $?
fi

if [ "$fails" -ne 0 ]; then
  printf '%s test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
