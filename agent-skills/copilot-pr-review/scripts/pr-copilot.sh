#!/usr/bin/env bash
# Request a Copilot review, wait for it, or reply to and resolve a Copilot
# review thread.
#
# Usage:
#   pr-copilot.sh request <target>
#   pr-copilot.sh wait <target> [--timeout <seconds>] [--since <time>] [--bg]
#   pr-copilot.sh reply <target> <comment-id> <body-file> [--no-resolve]
#
# <target> is owner/name#<number>; name#<number> takes the owner from
# $PR_REVIEW_OWNER, else from the current repository; <number> is a pull
# request of the current repository.
# "request" skips the request when Copilot is already a requested reviewer.
# A new request records its time in $PR_COPILOT_STATE_DIR (default
# ~/.local/state/pr-copilot).
# "wait" polls every 30 seconds until Copilot has reviewed the current head
# (default timeout 1800 seconds). It counts only a review submitted after
# <time> (UTC, 2026-12-24T06:00:00Z), else after the recorded time of the
# last request, so a new review of an unchanged head is not mistaken for the
# old one. A wait that ends with a review removes the recorded time. GitHub
# sends no event for a review, so a wait always polls. With --bg, it runs
# the same wait in a background hc terminal labeled pr=<owner/name#number>
# and returns at once; without hc, it polls in the foreground.
# "reply" refuses a thread whose first comment is not from Copilot: threads
# of human reviewers get drafts for the user, never a post from an agent.
# <comment-id> is the first comment id of the thread (pr-review-status.sh).
#
# Exit codes: 0 done, 1 refused or timed out, 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,28p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
[ $# -ge 2 ] || usage
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-copilot: needs gh and jq" >&2; exit 2; }
# shellcheck source=SCRIPTDIR/target.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/target.sh"

action=$1; target=$2; shift 2
case $action in request | wait | reply) ;; *) usage ;; esac
resolve_target pr-copilot "$target"
target="$slug#$number"

state_file="${PR_COPILOT_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pr-copilot}/${slug//\//_}_$number.requested"

# copilot_review_on_head [<since>]: the number of Copilot reviews of the
# head, submitted after <since> when it is not empty.
copilot_review_on_head() {
  gh api graphql -F o="$owner" -F r="$name" -F n="$number" -f query='query($o:String!,$r:String!,$n:Int!){
    repository(owner:$o,name:$r){pullRequest(number:$n){headRefOid reviews(last:20){nodes{author{login} commit{oid} submittedAt}}}}}' \
    --jq "$COPILOT_JQ"'.data.repository.pullRequest as $p | [$p.reviews.nodes[] | select((.author.login | is_copilot) and .commit.oid == $p.headRefOid and ((.submittedAt // "") > "'"${1:-}"'"))] | length'
}

hc_usable() {
  command -v hc >/dev/null && hc ls >/dev/null 2>&1
}

# wait_in_hc <timeout>: start the wait in an hc terminal and print what to
# run next. Returns 1 when hc cannot start it.
wait_in_hc() {
  local timeout=$1 since=$2 term started addr info v
  # The name keeps the number and a hash of the repository (names have at
  # most 32 characters); the label keeps the full target.
  term="copilot-$number-$(printf '%s' "$slug" | tr 'A-Z' 'a-z' | cksum | cut -d' ' -f1)"
  # An hc terminal does not get the environment of this shell. Give it the
  # variables that gh and this script read through a private file that the
  # terminal removes, so that a token never shows in a command line. The
  # EXIT trap removes it when the terminal does not start (envfile is
  # global for the trap).
  envfile=$(mktemp "${TMPDIR:-/tmp}/pr-copilot-env.XXXXXX")
  trap 'rm -f -- "$envfile"' EXIT
  chmod 600 "$envfile"
  for v in PATH HOME GH_TOKEN GITHUB_TOKEN GH_HOST GH_CONFIG_DIR GH_ENTERPRISE_TOKEN PR_COPILOT_POLL_SECONDS PR_COPILOT_STATE_DIR XDG_STATE_HOME; do
    if [ -n "${!v+x}" ]; then
      declare -p "$v" | sed 's/^declare -[a-z-]* /export /' >>"$envfile"
    fi
  done
  # shellcheck disable=SC2016
  if started=$(hc run --bg --json --name "$term" --label "pr=$target" --cwd "$PWD" -- \
      bash -c 'if ! . "$1"; then rm -f -- "$1"; echo "pr-copilot: cannot load $1" >&2; exit 2; fi
               rm -f -- "$1"; exec bash "$2" wait "$3" --timeout "$4" ${5:+--since "$5"}' \
      pr-copilot-wait "$envfile" "$(realpath -- "${BASH_SOURCE[0]}")" "$target" "$timeout" "$since" 2>&1); then
    trap - EXIT   # the terminal removes the file now
    addr=$(jq -r '.address // empty' <<<"$started" 2>/dev/null || true)
    echo "waiting in hc terminal ${addr:-$term} ($term)"
  elif grep -q name_taken <<<"$started"; then
    info=$(hc get "$term" 2>/dev/null || true)
    if [ "$(jq -r '"\(.state)|\(.labels.pr // "")"' <<<"$info" 2>/dev/null)" = "live|$target" ]; then
      # A wait of an earlier round for the same pull request still runs. It
      # reads the head again at each poll, so it also waits for this head.
      addr=$(jq -r .address <<<"$info")
      echo "a wait for $target already runs in hc terminal $addr ($term)"
    else
      echo "pr-copilot: the hc terminal $term is not a wait for $target; tell the user" >&2
      return 1
    fi
  else
    echo "pr-copilot: hc could not start $term: $started" >&2
    return 1
  fi
  addr=${addr:-$term}
  echo "next: hc wait $addr   (alone in its tool call; reason \"timeout\" is a check-in: wait again)"
  echo "      exit_code 0: Copilot reviewed the head; 1: timed out; 2: gh error"
  echo "then: hc read $addr --lines 5; hc rm $addr"
}

case $action in
  request)
    [ $# -eq 0 ] || usage
    requested=$(gh pr view "$number" -R "$slug" --json reviewRequests \
      --jq "$COPILOT_JQ"'[.reviewRequests[] | select(.login | is_copilot)] | length' 2>/dev/null) ||
      { echo "pr-copilot: cannot read the review requests of $target" >&2; exit 2; }
    if [ "$requested" -gt 0 ]; then
      echo "Copilot is already a requested reviewer of $target; no new request"
      exit 0
    fi
    gh pr edit "$number" -R "$slug" --add-reviewer @copilot >/dev/null 2>&1 ||
      { echo "pr-copilot: request failed for $target" >&2; exit 2; }
    mkdir -p -- "$(dirname -- "$state_file")"
    date -u +%Y-%m-%dT%H:%M:%SZ >"$state_file"
    echo "requested Copilot on https://github.com/$slug/pull/$number"
    ;;
  reply)
    [ $# -ge 2 ] || usage
    comment_id=$1; body_file=$2; shift 2
    case $comment_id in '' | *[!0-9]*) usage ;; esac
    resolve=true
    if [ $# -gt 0 ]; then
      [ "$1" = --no-resolve ] && [ $# -eq 1 ] || usage
      resolve=false
    fi
    [ -s "$body_file" ] || { echo "pr-copilot: empty or missing body file $body_file" >&2; exit 2; }
    # Page through all review threads: a pull request can have more than 100.
    thread=""; after=""
    while :; do
      args=(-F o="$owner" -F r="$name" -F n="$number")
      [ -n "$after" ] && args+=(-f after="$after")
      page=$(gh api graphql "${args[@]}" -f query='query($o:String!,$r:String!,$n:Int!,$after:String){
        repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100,after:$after){
          pageInfo{hasNextPage endCursor} nodes{id isResolved comments(first:1){nodes{databaseId author{login}}}}}}}}') ||
        { echo "pr-copilot: cannot read threads of $target" >&2; exit 2; }
      thread=$(jq -c ".data.repository.pullRequest.reviewThreads.nodes[] | select(.comments.nodes[0].databaseId == $comment_id)" <<<"$page")
      [ -n "$thread" ] && break
      [ "$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' <<<"$page")" = true ] || break
      after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' <<<"$page")
    done
    [ -n "$thread" ] || { echo "pr-copilot: no thread starts with comment $comment_id" >&2; exit 2; }
    author=$(jq -r '.comments.nodes[0].author.login // "ghost"' <<<"$thread")
    if [ "$(jq -r "$COPILOT_JQ"'.comments.nodes[0].author.login | is_copilot' <<<"$thread")" != true ]; then
      echo "pr-copilot: thread $comment_id is from $author, not Copilot; write a draft for the user instead" >&2
      exit 1
    fi
    gh api "repos/$slug/pulls/$number/comments/$comment_id/replies" -F body=@"$body_file" --jq '"replied: \(.html_url)"' 2>/dev/null ||
      { echo "pr-copilot: reply failed" >&2; exit 2; }
    if $resolve; then
      gh api graphql -F id="$(jq -r .id <<<"$thread")" \
        -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}' \
        --jq '"resolved: \(.data.resolveReviewThread.thread.isResolved)"' 2>/dev/null ||
        { echo "pr-copilot: resolve failed" >&2; exit 2; }
    fi
    ;;
  wait)
    timeout=1800; bg=false; since=""
    while [ $# -gt 0 ]; do
      case $1 in
        --timeout) [ $# -ge 2 ] || usage; timeout=$2; shift 2 ;;
        --since) [ $# -ge 2 ] || usage; since=$2; shift 2 ;;
        --bg) bg=true; shift ;;
        *) usage ;;
      esac
    done
    case $timeout in '' | *[!0-9]*) usage ;; esac
    time_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    [ -z "$since" ] || [[ $since =~ $time_re ]] || usage
    if $bg; then
      if hc_usable; then
        wait_in_hc "$timeout" "$since" || exit 2
        exit 0
      fi
      echo "pr-copilot: hc is not available; waiting in the foreground" >&2
    fi
    recorded=false
    if [ -z "$since" ] && [ -s "$state_file" ]; then
      since=$(head -n 1 -- "$state_file")
      [[ $since =~ $time_re ]] || { echo "pr-copilot: bad time in $state_file" >&2; exit 2; }
      recorded=true
    fi
    deadline=$(( $(date +%s) + timeout ))
    while :; do
      count=$(copilot_review_on_head "$since") || { echo "pr-copilot: cannot read the reviews of $target" >&2; exit 2; }
      if [ "$count" -gt 0 ]; then
        ! $recorded || rm -f -- "$state_file"
        echo "Copilot reviewed the current head of $target${since:+ after $since}"
        exit 0
      fi
      [ "$(date +%s)" -lt "$deadline" ] || { echo "pr-copilot: timed out waiting for Copilot on $target" >&2; exit 1; }
      sleep "${PR_COPILOT_POLL_SECONDS:-30}"
    done
    ;;
esac
