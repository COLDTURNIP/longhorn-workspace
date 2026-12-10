#!/usr/bin/env bash
# Request a Copilot review, or reply to and resolve a Copilot review thread.
#
# Usage:
#   scripts/pr-copilot.sh request <repository>#<number>
#   scripts/pr-copilot.sh reply <repository>#<number> <comment-id> <body-file> [--no-resolve]
#   scripts/pr-copilot.sh wait <repository>#<number> [--timeout <seconds>]
#
# <repository> is the name under longhorn/, or owner/name. <comment-id> is the
# first comment id of the thread (scripts/pr-review-status.sh prints it).
# "reply" refuses a thread whose first comment is not from Copilot: threads of
# human reviewers get drafts for the user, never a post from an agent.
# "wait" returns when Copilot has reviewed the current head (default timeout
# 1800 seconds); run it in the background (hc run --bg) and read its output.
#
# Exit codes: 0 done, 1 refused or timed out, 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,16p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
[ $# -ge 2 ] || usage
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-copilot: needs gh and jq" >&2; exit 2; }

action=$1; target=$2; shift 2
case $target in *'#'*) ;; *) usage ;; esac
repo=${target%%#*}; number=${target##*#}
case $repo in */*) owner=${repo%%/*}; name=${repo#*/} ;; *) owner=longhorn; name=$repo ;; esac
slug=$owner/$name

copilot_review_on_head() {
  gh api graphql -F o="$owner" -F r="$name" -F n="$number" -f query='query($o:String!,$r:String!,$n:Int!){
    repository(owner:$o,name:$r){pullRequest(number:$n){headRefOid reviews(last:20){nodes{author{login} commit{oid}}}}}}' \
    --jq '.data.repository.pullRequest as $p | [$p.reviews.nodes[] | select((.author.login | test("(?i)copilot")) and .commit.oid == $p.headRefOid)] | length'
}

case $action in
  request)
    [ $# -eq 0 ] || usage
    gh api -X POST "repos/$slug/pulls/$number/requested_reviewers" \
      -f 'reviewers[]=copilot-pull-request-reviewer[bot]' --jq '"requested Copilot on \(.html_url)"' 2>/dev/null ||
      { echo "pr-copilot: request failed for $slug#$number" >&2; exit 2; }
    ;;
  reply)
    [ $# -ge 2 ] || usage
    comment_id=$1; body_file=$2; shift 2
    resolve=true
    [ "${1:-}" = --no-resolve ] && resolve=false
    [ -s "$body_file" ] || { echo "pr-copilot: empty or missing body file $body_file" >&2; exit 2; }
    thread=$(gh api graphql -F o="$owner" -F r="$name" -F n="$number" -f query='query($o:String!,$r:String!,$n:Int!){
      repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100){nodes{id isResolved
        comments(first:1){nodes{databaseId author{login}}}}}}}}' \
      --jq ".data.repository.pullRequest.reviewThreads.nodes[] | select(.comments.nodes[0].databaseId == $comment_id)") ||
      { echo "pr-copilot: cannot read threads of $slug#$number" >&2; exit 2; }
    [ -n "$thread" ] || { echo "pr-copilot: no thread starts with comment $comment_id" >&2; exit 2; }
    author=$(jq -r '.comments.nodes[0].author.login' <<<"$thread")
    if ! grep -qi copilot <<<"$author"; then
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
    timeout=1800
    [ "${1:-}" = --timeout ] && { timeout=${2:?}; shift 2; }
    [ $# -eq 0 ] || usage
    deadline=$(( $(date +%s) + timeout ))
    while :; do
      if [ "$(copilot_review_on_head)" -gt 0 ]; then
        echo "Copilot reviewed the current head of $slug#$number"
        exit 0
      fi
      [ "$(date +%s)" -lt "$deadline" ] || { echo "pr-copilot: timed out waiting for Copilot on $slug#$number" >&2; exit 1; }
      sleep 30
    done
    ;;
  *) usage ;;
esac
