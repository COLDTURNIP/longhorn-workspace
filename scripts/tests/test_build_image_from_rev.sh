#!/usr/bin/env bash
# Tests for scripts/build-image-from-rev.sh, with a fake scripts/package that
# records what it sees instead of building.
# Run: bash scripts/tests/test_build_image_from_rev.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
BUILD="$SCRIPT_DIR/../build-image-from-rev.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0
export TMPDIR=$TMP/tmp
mkdir -p "$TMPDIR"

check() { # <name> <condition...>
  local name=$1
  shift
  if "$@"; then
    printf 'ok   %s\n' "$name"
  else
    printf 'FAIL %s\n' "$name"
    fails=$((fails + 1))
  fi
}

repo=$TMP/repo
mkdir -p "$repo/scripts"
git -C "$repo" init -q -b master
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf '#!/bin/bash\n' > "$repo/scripts/version"
cat > "$repo/scripts/package" <<'SH'
#!/bin/bash
{
  echo "branch=$(git rev-parse --abbrev-ref HEAD)"
  echo "status=$(git status --porcelain --untracked-files=no | wc -l)"
  echo "commits=$(git rev-list --count HEAD)"
  echo "image=$REPO/$IMAGE_NAME:$TAG"
  echo "content=$(cat file.txt)"
} > "$PACKAGE_OUT"
SH
echo one > "$repo/file.txt"
git -C "$repo" add -A
git -C "$repo" commit -q -m one
first=$(git -C "$repo" rev-parse HEAD)
echo two > "$repo/file.txt"
git -C "$repo" commit -q -am two
echo uncommitted > "$repo/file.txt"
before=$(git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD; git -C "$repo" branch --show-current)

export PACKAGE_OUT=$TMP/out
bash "$BUILD" "$repo" "$first" quay.io/someone/longhorn-manager:t1 >/dev/null

check "builds the asked revision, not the working copy" grep -qx 'content=one' "$PACKAGE_OUT"
check "detached HEAD, never the branch master" grep -qx 'branch=HEAD' "$PACKAGE_OUT"
check "clean tree" grep -qx 'status=0' "$PACKAGE_OUT"
check "one commit of history" grep -qx 'commits=1' "$PACKAGE_OUT"
check "image split into REPO, IMAGE_NAME, TAG" grep -qx 'image=quay.io/someone/longhorn-manager:t1' "$PACKAGE_OUT"
check "build directory removed" test -z "$(ls -A "$TMPDIR")"
after=$(git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD; git -C "$repo" branch --show-current)
check "checkout untouched" test "$before" = "$after"

cat > "$TMP/change.patch" <<'PATCH'
diff --git a/file.txt b/file.txt
--- a/file.txt
+++ b/file.txt
@@ -1 +1 @@
-two
+patched
PATCH
bash "$BUILD" --patch "$TMP/change.patch" "$repo" HEAD lh/x:t2 >/dev/null
check "--patch is applied and the tree is dirty" grep -qx 'content=patched' "$PACKAGE_OUT"
check "--patch dirty status" grep -qx 'status=1' "$PACKAGE_OUT"

kept=$(bash "$BUILD" --keep "$repo" HEAD lh/x:t3 | sed -n 's/^build directory kept: //p')
check "--keep leaves the directory" test -d "$kept"
rm -rf "$kept"

# A Dockerfile that copies bin/ from the context gets "make build" first.
mkdir -p "$repo/package"
printf 'FROM scratch\nCOPY --chmod=0755 bin/tool /usr/local/bin/\n' > "$repo/package/Dockerfile"
printf 'build:\n\tmkdir -p bin && echo built > bin/tool\n' > "$repo/Makefile"
sed -i 's#^} > "$PACKAGE_OUT"#  echo "bin=$(cat bin/tool 2>/dev/null)"\n} > "$PACKAGE_OUT"#' "$repo/scripts/package"
git -C "$repo" checkout -q -- file.txt
git -C "$repo" add -A
git -C "$repo" commit -q -m dockerfile
bash "$BUILD" "$repo" HEAD lh/x:t4 >/dev/null
check "make build runs before scripts/package when the Dockerfile copies bin/" grep -qx 'bin=built' "$PACKAGE_OUT"
rm "$repo/package/Dockerfile"
git -C "$repo" commit -q -am "no bin copy"
bash "$BUILD" "$repo" HEAD lh/x:t5 >/dev/null
check "no make build otherwise" grep -qx 'bin=' "$PACKAGE_OUT"

set +e
out=$(bash "$BUILD" "$repo" nosuchrev lh/x:t 2>&1); got=$?
set -e
check "unknown revision is refused" test "$got" -eq 2 -a -n "$(printf '%s' "$out" | grep 'unknown revision')"
set +e
out=$(bash "$BUILD" "$TMP" HEAD lh/x:t 2>&1); got=$?
set -e
check "a checkout without scripts/package is refused" test "$got" -eq 2
set +e
out=$(bash "$BUILD" "$repo" HEAD noslash 2>&1); got=$?
set -e
check "an image without repo and tag is refused" test "$got" -eq 2

if [ "$fails" -ne 0 ]; then
  printf '%d test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
