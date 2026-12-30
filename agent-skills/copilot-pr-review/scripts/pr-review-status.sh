#!/usr/bin/env bash
# Show the review state of pull requests: the head, the sections of the body
# that are empty, the latest Copilot review and the commit it reviewed, and
# every unresolved review thread. A Copilot review of an older commit with
# the same tree as the head (an equal-tree fold) covers the head.
#
# Usage: pr-review-status.sh <target> [<target> ...]
#   <target> is owner/name#<number>, name#<number> (owner from
#   $PR_REVIEW_OWNER or the current repository), or <number> (the current
#   repository).
#
# For each thread: the first comment id (use it with pr-copilot.sh), the
# author kind (copilot or human), outdated or not, the path and line, and the
# start of each comment.
#
# Exit codes: 0 done, 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,16p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
[ $# -ge 1 ] || usage
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-review-status: needs gh and jq" >&2; exit 2; }
# shellcheck source=SCRIPTDIR/target.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/target.sh"

query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){
  url headRefOid isDraft body
  commits(last:1){nodes{commit{oid tree{oid}}}}
  reviews(last:20){nodes{author{login} state submittedAt body commit{oid tree{oid}}}}
  }}}'
# Review threads are paged: a pull request can have more than 100.
threads_query='query($o:String!,$r:String!,$n:Int!,$after:String){repository(owner:$o,name:$r){pullRequest(number:$n){
  reviewThreads(first:100,after:$after){pageInfo{hasNextPage endCursor} nodes{isResolved isOutdated
    comments(first:20){nodes{databaseId author{login} path line originalLine body}}}}}}}'

for arg in "$@"; do
  resolve_target pr-review-status "$arg"
  json=$(gh api graphql -f query="$query" -F o="$owner" -F r="$name" -F n="$number" 2>/dev/null) ||
    { echo "pr-review-status: cannot read $owner/$name#$number" >&2; exit 2; }
  # The pages go to a file: a jq argument holds at most 128 KiB.
  pages=$(mktemp)
  after=""
  while :; do
    args=(-F o="$owner" -F r="$name" -F n="$number")
    [ -n "$after" ] && args+=(-f after="$after")
    page=$(gh api graphql -f query="$threads_query" "${args[@]}" 2>/dev/null) ||
      { echo "pr-review-status: cannot read the threads of $owner/$name#$number" >&2; exit 2; }
    jq -c '.data.repository.pullRequest.reviewThreads.nodes' <<<"$page" >>"$pages"
    [ "$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' <<<"$page")" = true ] || break
    after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' <<<"$page")
  done
  json=$(jq -c --slurpfile t "$pages" '.data.repository.pullRequest.reviewThreads = {nodes: ($t | add // [])}' <<<"$json")
  rm -f -- "$pages"
  jq -r "$COPILOT_JQ"'
    def kind: if is_copilot then "copilot" else "human" end;
    def oneline: gsub("<[^>]+>"; "") | gsub("\\s+"; " ") | .[0:220];
    # The titles of the headings that have no text below them. A template
    # comment and an "Issue #" line without a number are not text; a heading
    # of a lower level is.
    def empty_sections: gsub("(?s)<!--.*?-->"; "") | split("\n")
      | reduce .[] as $line ({done: [], cur: null};
          if ($line | test("^#{1,6} ")) then
            ($line | capture("^(?<marks>#+)").marks | length) as $level
            | (if .cur then (if $level > .cur.level then .cur.text += "sections" else . end) | .done += [.cur] else . end)
            | .cur = {title: ($line | sub("^#+ *"; "") | sub(":? *\\r?$"; "")), level: $level, text: ""}
          elif .cur then .cur.text += ($line | gsub("\\s"; ""))
          else . end)
      | (if .cur then .done + [.cur] else .done end)
      | map(select(.text | test("^(Issue#?)?$")) | .title);
    # Lines of a local draft that were posted with the body: a "(draft)"
    # heading or a "Title" line before the first heading of the template.
    def draft_preamble: split("\n")
      | (map(test("^#{2,6} |^<!--")) | index(true)) as $start
      | .[0:($start // 0)]
      | map(select(test("^#+ .*\\(draft\\)\\s*$|^Title\\b")));
    .data.repository.pullRequest as $pr
    | ($pr.commits.nodes[-1].commit.tree.oid // null) as $head_tree
    | def against_head:
        if .commit.oid == $pr.headRefOid then " (current head)"
        elif $head_tree != null and .commit.tree.oid == $head_tree
        then " (same tree as head \($pr.headRefOid[0:8]): the review covers the head; no new request)"
        else " (OLD head; PENDING: no Copilot review of head \($pr.headRefOid[0:8]) yet)" end;
    "== \($pr.url)  head \($pr.headRefOid[0:8])\(if $pr.isDraft then "  (draft)" else "" end)",
      ( ($pr.body // "") | empty_sections
        | if length > 0 then "body: empty sections: " + join("; ") else "body: no empty section" end ),
      ( ($pr.body // "") | draft_preamble
        | if length > 0 then "body: DRAFT PREAMBLE posted: " + join(" | ") else empty end ),
      ( [$pr.reviews.nodes[] | select(.author.login | is_copilot)] | last
        | if . == null then "copilot: no review"
          else "copilot: \(.submittedAt) on \(.commit.oid[0:8])\(against_head): "
               + ((.body | gsub("<[^>]+>"; "") | split("\n") | map(select(test("[A-Za-z]"))) | .[0] // "") | gsub("^#+ *"; ""))
          end ),
      ( [$pr.reviews.nodes[] | select(.author.login | is_copilot | not) | "\(.author.login):\(.state)"] | unique
        | if length > 0 then "humans: " + join(", ") else empty end ),
      ( [$pr.reviewThreads.nodes[] | select(.isResolved | not)] as $open
        | "open threads: \($open | length)",
          ( $open[] | .comments.nodes as $c
            | "- \($c[0].databaseId) \($c[0].author.login | kind)\(if .isOutdated then " outdated" else "" end) \($c[0].path):\($c[0].line // $c[0].originalLine)",
              ( $c[] | "    [\(.author.login)] \(.body | oneline)" ) ) )
  ' <<<"$json"
done
