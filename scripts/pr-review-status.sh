#!/usr/bin/env bash
# Show the review state of pull requests: the head, the sections of the body
# that are empty, the latest Copilot review and the commit it reviewed, and
# every unresolved review thread.
#
# Usage: scripts/pr-review-status.sh <repository>#<number> [<repository>#<number> ...]
#   <repository> is the name under longhorn/ (for example longhorn-manager),
#   or owner/name.
#
# For each thread: the first comment id (use it with pr-copilot.sh), the
# author kind (copilot or human), outdated or not, the path and line, and the
# start of each comment.
#
# Exit codes: 0 done, 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,14p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
[ $# -ge 1 ] || usage
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-review-status: needs gh and jq" >&2; exit 2; }

query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){
  url headRefOid isDraft body
  reviews(last:20){nodes{author{login} state submittedAt body commit{oid}}}
  reviewThreads(first:100){nodes{isResolved isOutdated
    comments(first:20){nodes{databaseId author{login} path line originalLine body}}}}}}}'

for arg in "$@"; do
  case $arg in *'#'*) ;; *) usage ;; esac
  repo=${arg%%#*}; number=${arg##*#}
  case $repo in */*) owner=${repo%%/*}; name=${repo#*/} ;; *) owner=longhorn; name=$repo ;; esac
  json=$(gh api graphql -f query="$query" -F o="$owner" -F r="$name" -F n="$number" 2>/dev/null) ||
    { echo "pr-review-status: cannot read $owner/$name#$number" >&2; exit 2; }
  jq -r '
    def kind: if test("(?i)copilot") then "copilot" else "human" end;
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
    .data.repository.pullRequest as $pr
    | "== \($pr.url)  head \($pr.headRefOid[0:8])\(if $pr.isDraft then "  (draft)" else "" end)",
      ( ($pr.body // "") | empty_sections
        | if length > 0 then "body: empty sections: " + join("; ") else "body: no empty section" end ),
      ( [$pr.reviews.nodes[] | select(.author.login | test("(?i)copilot"))] | last
        | if . == null then "copilot: no review"
          else "copilot: \(.submittedAt) on \(.commit.oid[0:8])\(if .commit.oid == $pr.headRefOid then " (current head)" else " (OLD head; PENDING: no Copilot review of head \($pr.headRefOid[0:8]) yet)" end): "
               + ((.body | gsub("<[^>]+>"; "") | split("\n") | map(select(test("[A-Za-z]"))) | .[0] // "") | gsub("^#+ *"; ""))
          end ),
      ( [$pr.reviews.nodes[] | select(.author.login | test("(?i)copilot") | not) | "\(.author.login):\(.state)"] | unique
        | if length > 0 then "humans: " + join(", ") else empty end ),
      ( [$pr.reviewThreads.nodes[] | select(.isResolved | not)] as $open
        | "open threads: \($open | length)",
          ( $open[] | .comments.nodes as $c
            | "- \($c[0].databaseId) \($c[0].author.login | kind)\(if .isOutdated then " outdated" else "" end) \($c[0].path):\($c[0].line // $c[0].originalLine)",
              ( $c[] | "    [\(.author.login)] \(.body | oneline)" ) ) )
  ' <<<"$json"
done
