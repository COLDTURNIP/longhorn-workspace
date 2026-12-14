#!/usr/bin/env bash
# Print every inline review thread of a pull request, with the full text of
# each comment. Read-only: it only reads with gh api graphql.
#
# Usage: scripts/pr-threads.sh <repository>#<number> [--out <file>]
#   <repository> is the name under longhorn/ (for example longhorn-manager),
#   or owner/name. --out writes to <file> instead of stdout.
#
# For each thread: open or resolved, outdated or current, the path and line.
# For each comment: the comment id, the id it replies to, the author, the
# time, outdated or not, and the full body. Use the first comment id of a
# thread with scripts/pr-copilot.sh.
#
# Exit codes: 0 done, 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,14p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
target=""; out=""
while [ $# -gt 0 ]; do
  case $1 in
    --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) [ -z "$target" ] || usage; target=$1; shift ;;
  esac
done
case $target in *?'#'[0-9]*) ;; *) usage ;; esac
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-threads: needs gh and jq" >&2; exit 2; }

repo=${target%%#*}; number=${target##*#}
case $number in *[!0-9]*) usage ;; esac
case $repo in */*) owner=${repo%%/*}; name=${repo#*/} ;; *) owner=longhorn; name=$repo ;; esac

# The thread and comment fields of scripts/pr-review-status.sh, plus the
# reply link, the time, and the paging cursor.
query='query($o:String!,$r:String!,$n:Int!,$after:String){repository(owner:$o,name:$r){pullRequest(number:$n){
  url headRefOid
  reviewThreads(first:50,after:$after){pageInfo{hasNextPage endCursor} nodes{isResolved isOutdated path line originalLine
    comments(first:100){nodes{databaseId author{login} path line originalLine outdated createdAt replyTo{databaseId} body}}}}}}}'

threads='[]'; after=""; header=""
while :; do
  args=(-f query="$query" -F o="$owner" -F r="$name" -F n="$number")
  [ -n "$after" ] && args+=(-f after="$after")
  json=$(gh api graphql "${args[@]}" 2>/dev/null) ||
    { echo "pr-threads: cannot read $owner/$name#$number" >&2; exit 2; }
  jq -e '.data.repository.pullRequest != null' >/dev/null <<<"$json" ||
    { echo "pr-threads: no pull request $owner/$name#$number" >&2; exit 2; }
  [ -n "$header" ] || header=$(jq -c '.data.repository.pullRequest | {url, headRefOid}' <<<"$json")
  threads=$(jq -c --argjson acc "$threads" '$acc + .data.repository.pullRequest.reviewThreads.nodes' <<<"$json")
  [ "$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' <<<"$json")" = true ] || break
  after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' <<<"$json")
done

report=$(jq -r --argjson pr "$header" '
  def flag(c; t; f): if c then t else f end;
  length as $total
  | "== \($pr.url)  head \($pr.headRefOid[0:8])",
    "threads: \($total), open: \(map(select(.isResolved | not)) | length)",
    ( to_entries[] | .key as $i | .value as $t
      | "",
        "--- thread \($i + 1)/\($total): \(flag($t.isResolved; "resolved"; "open")), \(flag($t.isOutdated; "outdated"; "current")), \($t.path):\($t.line // $t.originalLine // "-")",
        ( $t.comments.nodes[]
          | "comment \(.databaseId) reply-to \(.replyTo.databaseId // "-") author \(.author.login // "ghost") at \(.createdAt)\(flag(.outdated; " outdated"; "")) \(.path):\(.line // .originalLine // "-")",
            ( .body | gsub("\r"; "") | split("\n") | map("    " + .) | join("\n") ) ) )
' <<<"$threads")

if [ -n "$out" ]; then
  printf '%s\n' "$report" >"$out"
  echo "pr-threads: wrote $(jq 'length' <<<"$threads") thread(s) of $owner/$name#$number to $out"
else
  printf '%s\n' "$report"
fi
