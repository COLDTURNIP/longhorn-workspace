#!/usr/bin/env bash
# Check a pin of an unpublished sibling commit (skill://longhorn-build-system).
#
# Usage:
#   scripts/verify-pin.sh pin <consumer-checkout> <consumer-rev> <module> <fork-checkout> <fork-rev>
#   scripts/verify-pin.sh integration <checkout> <integration-rev> <pr-head> [<old-integration-rev>]
#
# pin: <module> is the upstream module path (github.com/longhorn/<repo>).
#   Checks that go.mod of <consumer-rev> replaces <module> with a fork
#   pseudo-version whose 12-character hash is <fork-rev> and whose time is the
#   UTC commit time of <fork-rev>, and that every vendored file of <module>
#   equals the same file in <fork-rev>.
# integration: checks that <integration-rev> has the same tree as <pr-head>,
#   that <old-integration-rev> (if given) is an ancestor of <integration-rev>,
#   and that origin has the bookmark <bookmark>-integration at
#   <integration-rev> when such a remote bookmark exists.
#
# Exit codes: 0 all checks pass, 1 a check fails, 2 usage error.
set -euo pipefail

usage() { sed -n '2,18p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
fail=0
ok() { printf 'ok    %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; fail=1; }

[ $# -ge 1 ] || usage
case $1 in
  pin)
    [ $# -eq 6 ] || usage
    consumer=$2; crev=$3; module=$4; fork=$5; frev=$6
    frev_full=$(git -C "$fork" rev-parse --verify "$frev^{commit}" 2>/dev/null) || { echo "unknown fork rev $frev" >&2; exit 2; }
    line=$(git -C "$consumer" show "$crev:go.mod" | grep -E "^\s*(replace\s+)?$module\s+=>" | head -n 1 || true)
    if [ -z "$line" ]; then
      bad "go.mod of $crev has no replace for $module"
    else
      version=$(awk '{print $NF}' <<<"$line")
      want_hash=${frev_full:0:12}
      want_time=$(TZ=UTC git -C "$fork" log -1 --format=%cd --date=format-local:%Y%m%d%H%M%S "$frev_full")
      if [[ $version == *"-$want_time-$want_hash" ]]; then
        ok "replace $module => ... $version (hash and UTC time match $want_hash)"
      else
        bad "replace $module => ... $version; want a version ending in -$want_time-$want_hash"
      fi
    fi
    prefix=vendor/$module
    count=0; diffs=0
    while IFS= read -r path; do
      rel=${path#"$prefix"/}
      count=$((count + 1))
      if ! cmp -s <(git -C "$consumer" show "$crev:$path") <(git -C "$fork" show "$frev_full:$rel" 2>/dev/null); then
        diffs=$((diffs + 1))
        [ $diffs -le 10 ] && printf '      differs: %s\n' "$rel"
      fi
    done < <(git -C "$consumer" ls-tree -r --name-only "$crev" -- "$prefix")
    if [ $count -eq 0 ]; then
      bad "no vendored files under $prefix in $crev"
    elif [ $diffs -eq 0 ]; then
      ok "$count vendored files of $module equal $want_hash"
    else
      bad "$diffs of $count vendored files of $module differ from $want_hash"
    fi
    ;;
  integration)
    [ $# -ge 4 ] && [ $# -le 5 ] || usage
    checkout=$2; irev=$3; head=$4; old=${5:-}
    if [ "$(git -C "$checkout" rev-parse "$irev^{tree}")" = "$(git -C "$checkout" rev-parse "$head^{tree}")" ]; then
      ok "tree of $irev equals tree of $head"
    else
      bad "tree of $irev differs from tree of $head"
    fi
    if [ -n "$old" ]; then
      if git -C "$checkout" merge-base --is-ancestor "$old" "$irev"; then
        ok "$old is an ancestor of $irev (moved forward)"
      else
        bad "$old is not an ancestor of $irev"
      fi
    fi
    irev_full=$(git -C "$checkout" rev-parse "$irev")
    remote=$(git -C "$checkout" for-each-ref --format='%(refname:short)' --points-at "$irev_full" 'refs/remotes/origin/*-integration' | head -n 1)
    if [ -n "$remote" ]; then
      ok "$remote points at $irev"
    else
      printf 'note  no fetched origin/*-integration ref points at %s (fetch with --branch, or check git ls-remote)\n' "$irev"
    fi
    ;;
  *) usage ;;
esac
exit $fail
