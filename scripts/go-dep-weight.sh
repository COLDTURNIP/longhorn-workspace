#!/usr/bin/env bash
# Report what a change costs in Go dependencies: linked packages, binary size,
# vendored files and lines, and new direct requirements in go.mod.
#
# Usage: scripts/go-dep-weight.sh [--no-build] [--pkg <package>] <repo-dir> <base-rev> [<head-rev>]
#
#   <repo-dir>   a Git or colocated Jujutsu checkout, such as repo/longhorn-manager
#   <base-rev>   the revision to compare against, such as the upstream trunk commit
#   <head-rev>   the revision to measure; default: the files in <repo-dir> as they
#                are now, uncommitted changes included
#   --pkg        the main package to measure (default: .)
#   --no-build   skip the two builds (each takes minutes); report packages and
#                vendor only
#
# The binary is a static, stripped build (CGO_ENABLED=0, -trimpath,
# -ldflags='-s -w'), so the size compares code, not debug data.
# Exit codes: 0 report printed, 2 usage error, 1 a measurement failed.

set -euo pipefail

usage() {
  sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

build=1
pkg=.
while [ $# -gt 0 ]; do
  case $1 in
    --no-build) build=0; shift ;;
    --pkg) [ $# -ge 2 ] || usage; pkg=$2; shift 2 ;;
    -h|--help) usage ;;
    --) shift; break ;;
    -*) printf 'unknown option: %s\n' "$1" >&2; usage ;;
    *) break ;;
  esac
done
[ $# -ge 2 ] && [ $# -le 3 ] || usage
repo=$1
base=$2
head=${3:-}

command -v go >/dev/null || { echo "go is not in PATH" >&2; exit 1; }
git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || { echo "not a Git checkout: $repo" >&2; exit 2; }
git -C "$repo" rev-parse --verify --quiet "$base^{commit}" >/dev/null || { echo "unknown revision: $base" >&2; exit 2; }
if [ -n "$head" ]; then
  git -C "$repo" rev-parse --verify --quiet "$head^{commit}" >/dev/null || { echo "unknown revision: $head" >&2; exit 2; }
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# tree <rev> <dir>: extract a revision into dir.
tree() {
  mkdir -p "$2"
  git -C "$repo" archive "$1" | tar -x -C "$2"
}

base_dir=$tmp/base
tree "$base" "$base_dir"
if [ -n "$head" ]; then
  head_dir=$tmp/head
  tree "$head" "$head_dir"
  head_label=$(git -C "$repo" rev-parse --short "$head")
else
  head_dir=$(cd "$repo" && pwd -P)
  head_label="working copy"
fi
base_label=$(git -C "$repo" rev-parse --short "$base")

modflag() {
  if [ -d "$1/vendor" ]; then echo "-mod=vendor"; else echo "-mod=readonly"; fi
}

packages() {
  (cd "$1" && go list "$(modflag "$1")" -deps "$pkg" | wc -l)
}

binary_size() {
  local out=$tmp/bin-$2
  (cd "$1" && CGO_ENABLED=0 go build "$(modflag "$1")" -trimpath -ldflags='-s -w' -o "$out" "$pkg")
  stat -c %s "$out"
}

vendor_files() {
  if [ -d "$1/vendor" ]; then find "$1/vendor" -type f | wc -l; else echo 0; fi
}

vendor_lines() {
  if [ -d "$1/vendor" ]; then
    find "$1/vendor" -type f -print0 | xargs -0 -r cat | wc -l
  else
    echo 0
  fi
}

# direct_requires <dir>: module paths go.mod requires directly.
direct_requires() {
  awk '
    /^require[ \t]*\(/ { block = 1; next }
    block && /^\)/      { block = 0; next }
    /^require[ \t]+[^(]/ { if ($0 !~ /\/\/ indirect/) print $2; next }
    block && NF >= 2 && $1 !~ /^\/\// { if ($0 !~ /\/\/ indirect/) print $1 }
  ' "$1/go.mod" | sort
}

delta() {
  local a=$1 b=$2
  local d=$((b - a))
  if [ "$a" -gt 0 ]; then
    awk -v a="$a" -v d="$d" 'BEGIN { printf "%+d (%+.1f%%)", d, 100 * d / a }'
  else
    printf '%+d' "$d"
  fi
}

row() {
  printf '| %s | %s | %s | %s |\n' "$1" "$2" "$3" "$(delta "$2" "$3")"
}

# Measure into variables first, so that a failed measurement stops the script
# instead of printing a wrong number.
base_pkgs=$(packages "$base_dir")
head_pkgs=$(packages "$head_dir")
if [ "$build" -eq 1 ]; then
  base_bytes=$(binary_size "$base_dir" base)
  head_bytes=$(binary_size "$head_dir" head)
fi
base_vfiles=$(vendor_files "$base_dir")
head_vfiles=$(vendor_files "$head_dir")
base_vlines=$(vendor_lines "$base_dir")
head_vlines=$(vendor_lines "$head_dir")

printf 'Go dependency weight of %s: %s -> %s (package %s)\n\n' "$repo" "$base_label" "$head_label" "$pkg"
printf '| Measure | Base | Head | Change |\n| --- | --- | --- | --- |\n'
row "linked packages" "$base_pkgs" "$head_pkgs"
if [ "$build" -eq 1 ]; then
  row "binary bytes (static, stripped)" "$base_bytes" "$head_bytes"
else
  printf '| binary bytes (static, stripped) | not built | not built | - |\n'
fi
row "vendored files" "$base_vfiles" "$head_vfiles"
row "vendored lines" "$base_vlines" "$head_vlines"

added=$(comm -13 <(direct_requires "$base_dir") <(direct_requires "$head_dir"))
printf '\nNew direct requirements in go.mod:'
if [ -n "$added" ]; then printf '\n'; printf '  %s\n' $added; else printf ' none\n'; fi
