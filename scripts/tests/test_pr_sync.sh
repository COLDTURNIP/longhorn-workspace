#!/usr/bin/env bash
# Offline tests for scripts/pr-sync.sh. A fake gh keeps one pull request in
# $STATE (a JSON file), so no request reaches GitHub.
# Run: bash scripts/tests/test_pr_sync.sh
set -uo pipefail
export LC_ALL=C

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SCRIPT=$src/scripts/pr-sync.sh
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
mkdir -p "$T/bin"
export STATE=$T/state.json EDITS=$T/edits

cat > "$T/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "pr view")
    [ -f "$STATE" ] || { echo "no pull request" >&2; exit 1; }
    cat "$STATE" ;;
  "pr edit")
    shift 2; num=$1; shift; title="" bodyfile=""
    while [ $# -gt 0 ]; do case $1 in --title) title=$2; shift 2 ;; --body-file) bodyfile=$2; shift 2 ;; *) shift ;; esac; done
    jq --arg t "$title" --rawfile b "$bodyfile" '.title = $t | .body = $b' "$STATE" > "$STATE.new"; mv "$STATE.new" "$STATE"
    echo edit >> "$EDITS" ;;
  "pr create")
    shift 2; title="" bodyfile="" base="" head="" draft=false
    while [ $# -gt 0 ]; do case $1 in --title) title=$2; shift 2 ;; --body-file) bodyfile=$2; shift 2 ;;
      --base) base=$2; shift 2 ;; --head) head=$2; shift 2 ;; --draft) draft=true; shift ;; *) shift ;; esac; done
    jq -n --arg t "$title" --rawfile b "$bodyfile" --arg base "$base" --arg h "${head#*:}" --arg o "${head%%:*}" --argjson d "$draft" \
      '{title: $t, body: $b, state: "OPEN", isDraft: $d, baseRefName: $base, headRefName: $h, headRepositoryOwner: {login: $o}, url: "https://github.com/o/r/pull/42"}' > "$STATE"
    echo create >> "$EDITS"; echo "https://github.com/o/r/pull/42" ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

pass=0; failed=0
check() { # check <name> <status>
  if [ "$2" -eq 0 ]; then pass=$((pass + 1)); else failed=$((failed + 1)); printf 'FAIL %s\n' "$1"; fi
}
remote() { # remote <title> <body>
  jq -n --arg t "$1" --arg b "$2" '{title: $t, body: $b, state: "OPEN", isDraft: false, baseRefName: "master",
    headRefName: "feat", headRepositoryOwner: {login: "me"}, url: "https://github.com/o/r/pull/7"}' > "$STATE"
}
draft() { # draft <number> <title> <body> [<remote_body_sha>]
  printf -- '---\nrepo: o/r\nnumber: %s\ntitle: %s\nbase: master\nhead: me:feat\nremote_body_sha: %s\n---\n%s\n' "$1" "$2" "${4:-}" "$3" > "$T/pr.md"
}
edits() { [ -f "$EDITS" ] && wc -l < "$EDITS" || echo 0; }

# A dry run changes nothing on GitHub and records the remote state.
rm -f "$EDITS"; remote "old title" "#### Body
old"; draft 7 "new title" "#### Body
old"
out=$(bash "$SCRIPT" "$T/pr.md" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 0 ] && grep -q "title: 'old title' -> 'new title'" <<<"$out" && grep -q '^url: https://github.com/o/r/pull/7$' "$T/pr.md"
check "dry run shows the title change and writes no edit" $?

# --apply updates title and body and records the body sha.
draft 7 "new title" "#### Body
new"
remote "old title" "#### Body
new"
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 1 ] && [ "$(jq -r .title "$STATE")" = "new title" ] && grep -q '^remote_body_sha: [0-9a-f]\{64\}$' "$T/pr.md" && grep -q '^synced_at: ' "$T/pr.md"
check "apply updates the title and records the sync" $?

# A body change on GitHub after the last sync stops the sync.
rm -f "$EDITS"
jq '.body = "#### Body\nchanged by a reviewer"' "$STATE" > "$STATE.new"; mv "$STATE.new" "$STATE"
sed -i 's/^#### Body$/#### Body/; $ s/new/newer/' "$T/pr.md"
out=$(bash "$SCRIPT" "$T/pr.md" --apply 2>&1); rc=$?
[ $rc -eq 1 ] && [ "$(edits)" = 0 ] && [ -f "$T/pr.md.remote.md" ] && grep -q 'changed by a reviewer' "$T/pr.md.remote.md"
check "a remote body change stops the apply" $?

# --force-body pushes the local body after the merge.
bash "$SCRIPT" "$T/pr.md" --apply --force-body >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 1 ] && grep -q newer <<<"$(jq -r .body "$STATE")" && [ ! -f "$T/pr.md.remote.md" ]
check "force-body pushes the merged body" $?

# Without a sync record, a body that differs from GitHub stops the sync.
rm -f "$EDITS"; remote "t" "#### Body
posted"; draft 7 "t" "#### Body
local"
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 1 ] && [ "$(edits)" = 0 ]
check "a first sync with a different remote body stops" $?

# Without a sync record, an equal body only records the sync.
remote "t" "#### Body
same"; draft 7 "t" "#### Body
same"
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 0 ] && grep -q '^remote_body_sha: [0-9a-f]' "$T/pr.md"
check "a first sync with an equal body records it without an edit" $?

# A draft heading or a Title line in the body is refused.
draft 7 "t" "# o/r#7 body (draft)

Title: t

#### Body
same"
bash "$SCRIPT" "$T/pr.md" >/dev/null 2>&1; rc=$?
[ $rc -eq 1 ]
check "a draft preamble in the body is refused" $?

# The script rejects a skill:// reference or a workspace path in the body
# before it edits or creates the pull request.
for ref in "Read skill://jj-vcs first." "See repo/longhorn-manager/controller." \
  "Built in worktree/ws-1." "Notes: (ticket/lh-1-x/spec.md)" "See ./repo/longhorn-manager." \
  "Notes: [spec](./ticket/lh-1-x/spec.md)"; do
  rm -f "$EDITS"; body="#### Body
$ref"
  remote "old" "$body"; draft 7 "new" "$body"
  out=$(bash "$SCRIPT" "$T/pr.md" --apply 2>&1); rc=$?
  [ $rc -eq 1 ] && [ "$(edits)" = 0 ] && [ "$(jq -r .title "$STATE")" = old ] &&
    grep -q 'names skill:// or a workspace path' <<<"$out" && grep -qF -- "$ref" <<<"$out"
  check "the script rejects a workspace reference in the body: $ref" $?
done
rm -f "$EDITS" "$STATE"; draft "" "feat: x" "#### Body
See skill://jj-vcs."
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 1 ] && [ "$(edits)" = 0 ] && [ ! -f "$STATE" ]
check "the script does not create a pull request with a workspace reference" $?

# The script accepts text that only looks like a workspace path.
rm -f "$EDITS"; body="#### Body
Build in /src/spdk_repo/spdk, as the o/repo/ tree shows."
remote "old" "$body"; draft 7 "new" "$body"
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 1 ] && [ "$(jq -r .title "$STATE")" = new ]
check "path-like text in the body passes" $?

# For a longhorn/* repository, the body needs the AI disclosure line.
rm -f "$EDITS"; body="#### Body
new"
remote "old" "$body"; draft 7 "new" "$body"; sed -i 's|^repo: o/r$|repo: longhorn/r|' "$T/pr.md"
out=$(bash "$SCRIPT" "$T/pr.md" --apply 2>&1); rc=$?
[ $rc -eq 1 ] && [ "$(edits)" = 0 ] && [ "$(jq -r .title "$STATE")" = old ] && grep -q 'no AI disclosure line' <<<"$out"
check "a longhorn body without the AI disclosure line is refused" $?
rm -f "$EDITS"; body="#### Body
new

AI assistance: AI Collective was used to write the change. I have reviewed, understood, and tested all of the changes."
remote "old" "$body"; draft 7 "new" "$body"; sed -i 's|^repo: o/r$|repo: longhorn/r|' "$T/pr.md"
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 1 ] && [ "$(jq -r .title "$STATE")" = new ]
check "a longhorn body with the AI disclosure line passes" $?

# Without a number: dry run shows the plan; apply creates and records the number.
rm -f "$EDITS" "$STATE"; draft "" "feat: x" "#### Body
new pr"
bash "$SCRIPT" "$T/pr.md" >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 0 ] && [ ! -f "$STATE" ]
check "dry run of a create writes nothing" $?
bash "$SCRIPT" "$T/pr.md" --apply >/dev/null 2>&1; rc=$?
[ $rc -eq 0 ] && [ "$(edits)" = 1 ] && grep -q '^number: 42$' "$T/pr.md" && [ "$(jq -r .isDraft "$STATE")" = true ] && grep -q '^remote_body_sha: [0-9a-f]' "$T/pr.md"
check "apply creates a draft pull request and records its number" $?

printf '%d passed, %d failed\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
