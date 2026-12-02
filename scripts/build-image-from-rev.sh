#!/usr/bin/env bash
# Build the container image of one revision of a Longhorn repository without
# touching its checkout: no file, branch, bookmark, or working copy changes.
#
# Usage: scripts/build-image-from-rev.sh [--patch <file>] [--keep]
#            <checkout> <rev> <repo>/<name>:<tag>
#
#   <checkout>      a repository with scripts/version and scripts/package,
#                   such as repo/longhorn-manager or worktree/<key>/longhorn-ui
#   <rev>           a Git revision of that checkout
#   <image>         passed to scripts/package as REPO, IMAGE_NAME, and TAG
#   --patch <file>  apply this patch first (the build is then "-dirty"); for
#                   a throwaway test image that is never committed
#   --keep          keep the build directory and print its path
#
# Why: scripts/version and scripts/build run git (a "git archive" export
# fails), and scripts/build adds -cover on a branch named master. So the
# revision is fetched with depth 1 into a new temporary repository and
# checked out on a detached HEAD. The build context then holds one commit,
# not the history, and the directory is removed afterwards.
#
# When the Dockerfile copies bin/ from the build context, "make build" runs
# first. Other variables of scripts/package (TARGET_PLATFORMS, PUSH, ...) pass
# through from the environment.
set -euo pipefail

usage() { sed -n '5,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf '%s\n' "$*" >&2; exit 2; }

patch= keep=0
while [ $# -gt 0 ]; do
  case $1 in
    --patch) [ $# -ge 2 ] || usage; patch=$(realpath "$2"); shift 2 ;;
    --keep) keep=1; shift ;;
    -h|--help) usage ;;
    -*) die "unknown option: $1" ;;
    *) break ;;
  esac
done
[ $# -eq 3 ] || usage
checkout=$(realpath "$1") rev=$2 image=$3

[ -f "$checkout/scripts/version" ] && [ -f "$checkout/scripts/package" ] ||
  die "$checkout has no scripts/version and scripts/package"
[ -z "$patch" ] || [ -f "$patch" ] || die "no such patch: $patch"
case $image in */*:*) ;; *) die "image must be <repo>/<name>:<tag>: $image" ;; esac
tag=${image##*:} rest=${image%:*}
name=${rest##*/} repo=${rest%/*}

commit=$(git -C "$checkout" rev-parse --verify --quiet "$rev^{commit}") ||
  die "unknown revision $rev in $checkout"

dir=$(mktemp -d "${TMPDIR:-/tmp}/build-image-XXXXXX")
if [ "$keep" -eq 0 ]; then trap 'rm -rf "$dir"' EXIT; fi

git -C "$dir" init -q
git -C "$dir" fetch -q --depth=1 "$checkout" "$commit"
git -C "$dir" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
if [ -n "$patch" ]; then
  git -C "$dir" apply "$patch"
fi

branch=$(git -C "$dir" rev-parse --abbrev-ref HEAD)
[ "$branch" = HEAD ] || die "internal error: not on a detached HEAD ($branch)"
state=clean
[ -z "$(git -C "$dir" status --porcelain --untracked-files=no)" ] || state=dirty
printf 'building %s from %s at %s (%s%s)\n' "$image" "${checkout#"$PWD"/}" "$commit" "$state" \
  "${patch:+, patch ${patch##*/}}"

# A Dockerfile that copies bin/ from the build context (longhorn-engine,
# longhorn-instance-manager)
# needs the binaries of "make build" first; the others build in a stage.
if grep -qsE '^COPY( +--[^ ]+)* +bin/' "$dir/package/Dockerfile" "$dir/Dockerfile"; then
  printf 'the Dockerfile copies bin/ from the context: running make build first\n'
  make -C "$dir" build
fi
(cd "$dir" && REPO=$repo IMAGE_NAME=$name TAG=$tag bash scripts/package)

if command -v docker >/dev/null && [ "${PUSH:-false}" != true ]; then
  printf 'image %s: %s\n' "$image" "$(docker image inspect --format '{{.Id}}' "$image" 2>/dev/null || echo 'not in the local Docker')"
fi
[ "$keep" -eq 0 ] || printf 'build directory kept: %s\n' "$dir"
