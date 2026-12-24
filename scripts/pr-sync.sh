#!/usr/bin/env bash
# Synchronize a pull request with its local Markdown file. Use it instead
# of gh pr create or gh pr edit for the title and the body.
#
# Usage: scripts/pr-sync.sh <file> [--apply] [--force-body]
#
# <file> is ticket/<folder>/drafts/pr-<repository>-<number>.md (or
# pr-<repository>-<topic>.md before the pull request exists). It starts
# with a front matter of "key: value" lines between two "---" lines, then
# the body text:
#
#   ---
#   repo: longhorn/longhorn-manager      (required)
#   number: 5184                         (empty: create the pull request)
#   title: feat(network): ...            (required; designed for reviewers,
#                                         need not equal a commit header)
#   base: master                         (required to create)
#   head: COLDTURNIP:<branch>            (required to create)
#   draft: true                          (create only; default true)
#   url:                                 (written by this script)
#   state:                               (written by this script)
#   synced_at:                           (written by this script)
#   remote_body_sha:                     (written by this script)
#   ---
#   <body text, as GitHub shows it>
#
# With a number: the script reads the pull request, writes its url, state,
# draft, base, and head into the front matter, and shows the title and body
# changes. The body on GitHub must be the body of the last sync
# (remote_body_sha), or equal to the local body when the file has no sync
# yet. Otherwise someone changed it on GitHub: the script writes the remote
# body to <file>.remote.md and stops. Merge that change into the file, then
# run again with --force-body.
# Without a number: the script shows the pull request it would create.
#
# Without --apply, nothing changes on GitHub (dry run). With --apply, the
# script creates the pull request or updates its title and body, checks
# that GitHub has the local body, and records number, url, state,
# synced_at, and remote_body_sha. Ask the user before each --apply.
#
# The body must not start with a heading or a line that names the draft
# (a "(draft)" heading or a "Title" line): such text belongs in the front
# matter or in the ticket.
#
# The body must not hold skill:// or a workspace path (repo/, worktree/,
# ticket/): a reader on GitHub cannot resolve them.
#
# For a longhorn/* repository, the body must hold a line that starts with
# "AI assistance: <AI tool names>" (longhorn/longhorn CONTRIBUTING.md,
# "AI-Assisted Contributions").
#
# Exit codes: 0 done (or no change), 1 refused (remote change, bad file,
# check failed), 2 usage or gh error.
set -euo pipefail

usage() { sed -n '2,51p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
file="" apply=0 force_body=0
while [ $# -gt 0 ]; do
  case $1 in
    --apply) apply=1 ;;
    --force-body) force_body=1 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) [ -z "$file" ] || usage; file=$1 ;;
  esac
  shift
done
[ -n "$file" ] || usage
[ -f "$file" ] || { echo "pr-sync: no file $file" >&2; exit 2; }
command -v gh >/dev/null && command -v jq >/dev/null || { echo "pr-sync: needs gh and jq" >&2; exit 2; }

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Split the file into the front matter and the body.
if [ "$(head -n 1 "$file")" != "---" ]; then
  echo "pr-sync: $file has no front matter (first line must be ---)" >&2; exit 1
fi
end=$(awk 'NR > 1 && $0 == "---" { print NR; exit }' "$file")
[ -n "$end" ] || { echo "pr-sync: $file has no closing --- of the front matter" >&2; exit 1; }
sed -n "2,$((end - 1))p" "$file" > "$tmp/meta"
tail -n +"$((end + 1))" "$file" > "$tmp/body.raw"

# normalize <in> <out>: drop CR and blank lines at the start and the end.
normalize() {
  sed 's/\r$//' "$1" | awk 'NF { started = 1 } started { lines[++n] = $0 }
    END { while (n > 0 && lines[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print lines[i] }' > "$2"
}
normalize "$tmp/body.raw" "$tmp/body"
sha() { sha256sum "$1" | cut -d' ' -f1; }

meta_get() { # meta_get <key>: the value, without surrounding quotes
  awk -v k="$1" 'index($0, k ":") == 1 { v = substr($0, length(k) + 2); sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
    if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2); print v; exit }' "$tmp/meta"
}
meta_set() { # meta_set <key> <value>: replace or append the key
  local k=$1 v=$2
  if grep -q "^$k:" "$tmp/meta"; then
    awk -v k="$k" -v v="$v" 'index($0, k ":") == 1 { print k ": " v; next } { print }' "$tmp/meta" > "$tmp/meta.new"
  else
    { cat "$tmp/meta"; printf '%s: %s\n' "$k" "$v"; } > "$tmp/meta.new"
  fi
  mv "$tmp/meta.new" "$tmp/meta"
}
write_file() {
  { echo "---"; cat "$tmp/meta"; echo "---"; cat "$tmp/body"; } > "$file.new"
  mv "$file.new" "$file"
}

repo=$(meta_get repo); number=$(meta_get number); title=$(meta_get title)
[ -n "$repo" ] && [[ $repo == */* ]] || { echo "pr-sync: front matter needs repo: <owner>/<name>" >&2; exit 1; }
[ -n "$title" ] || { echo "pr-sync: front matter needs title" >&2; exit 1; }
[ -s "$tmp/body" ] || { echo "pr-sync: the body is empty" >&2; exit 1; }
preamble=$(awk '/^#{2,6} |^<!--/ { exit } { print }' "$tmp/body" | grep -E '^#+ .*\(draft\)[[:space:]]*$|^Title\b' || true)
if [ -n "$preamble" ]; then
  echo "pr-sync: the body starts with draft notes; move them to the front matter or the ticket:" >&2
  sed 's/^/  /' <<<"$preamble" >&2; exit 1
fi
# A path counts only at the start of a word or after ./, so spdk_repo/ or
# owner/repo/ do not match. Keep the expression equal to the one in
# scripts/pre-push-check.sh.
rc=0
workspace_refs=$(grep -nE 'skill://|(^|[^[:alnum:]_./-])(\./)?(repo|worktree|ticket)/' "$tmp/body") || rc=$?
if [ "$rc" -eq 0 ]; then
  echo "pr-sync: the body names skill:// or a workspace path; use longhorn/<repository> or a public link:" >&2
  sed 's/^/  /' <<<"$workspace_refs" >&2; exit 1
elif [ "$rc" -ne 1 ]; then
  echo "pr-sync: grep exit $rc in the workspace path check" >&2; exit 1
fi
if [[ $repo == longhorn/* ]] && ! grep -Eq '^AI assistance: [^[:space:]]' "$tmp/body"; then
  echo "pr-sync: the body has no AI disclosure line; end it with \"AI assistance: <AI tool names> was used to <what it did>. ...\"" >&2
  exit 1
fi
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

if [ -z "$number" ]; then
  base=$(meta_get base); head=$(meta_get head); draft=$(meta_get draft)
  [ -n "$base" ] && [ -n "$head" ] || { echo "pr-sync: to create, the front matter needs base and head" >&2; exit 1; }
  [ "$draft" = false ] && draft_arg=() || draft_arg=(--draft)
  echo "== create a pull request in $repo"
  echo "title: $title"; echo "base: $base  head: $head  draft: ${draft:-true}"
  echo "body: $(wc -l < "$tmp/body") lines"
  if [ "$apply" -eq 0 ]; then echo "dry run: nothing changed (add --apply after the user's yes)"; exit 0; fi
  url=$(gh pr create -R "$repo" --base "$base" --head "$head" --title "$title" --body-file "$tmp/body" "${draft_arg[@]}") ||
    { echo "pr-sync: gh pr create failed" >&2; exit 2; }
  url=$(grep -Eo 'https://github.com/[^ ]+/pull/[0-9]+' <<<"$url" | tail -n 1)
  [ -n "$url" ] || { echo "pr-sync: no pull request URL in the gh output" >&2; exit 2; }
  number=${url##*/}
  meta_set number "$number"
fi

json=$(gh pr view "$number" -R "$repo" --json title,state,isDraft,baseRefName,headRefName,headRepositoryOwner,body,url 2>"$tmp/gh.err") ||
  { cat "$tmp/gh.err" >&2; echo "pr-sync: cannot read $repo#$number" >&2; exit 2; }
jq -r .body <<<"$json" > "$tmp/remote.raw"; normalize "$tmp/remote.raw" "$tmp/remote"
remote_title=$(jq -r .title <<<"$json")
meta_set url "$(jq -r .url <<<"$json")"
meta_set state "$(jq -r .state <<<"$json")"
meta_set draft "$(jq -r .isDraft <<<"$json")"
meta_set base "$(jq -r .baseRefName <<<"$json")"
meta_set head "$(jq -r '"\(.headRepositoryOwner.login):\(.headRefName)"' <<<"$json")"

recorded=$(meta_get remote_body_sha)
remote_sha=$(sha "$tmp/remote"); local_sha=$(sha "$tmp/body")
changed_on_github=0
if [ -n "$recorded" ]; then [ "$recorded" = "$remote_sha" ] || changed_on_github=1
elif [ "$remote_sha" != "$local_sha" ]; then changed_on_github=1
fi
if [ "$changed_on_github" -eq 1 ] && [ "$force_body" -eq 0 ]; then
  cp "$tmp/remote" "$file.remote.md"; write_file
  echo "pr-sync: the body on GitHub is not the body of the last sync; it is in $file.remote.md." >&2
  echo "  Merge that change into $file, then run again with --force-body. Diff (GitHub -> local):" >&2
  diff -u --label github --label local "$tmp/remote" "$tmp/body" >&2 || true
  exit 1
fi

echo "== $repo#$number ($(meta_get state), draft $(meta_get draft))"
todo=0
if [ "$remote_title" != "$title" ]; then echo "title: '$remote_title' -> '$title'"; todo=1; else echo "title: no change"; fi
if diff -u --label github --label local "$tmp/remote" "$tmp/body" > "$tmp/diff"; then echo "body: no change"
else echo "body:"; cat "$tmp/diff"; todo=1; fi

if [ "$apply" -eq 0 ]; then
  write_file
  [ "$todo" -eq 1 ] && echo "dry run: GitHub not changed (add --apply after the user's yes)"
  exit 0
fi
if [ "$todo" -eq 1 ]; then
  gh pr edit "$number" -R "$repo" --title "$title" --body-file "$tmp/body" >/dev/null ||
    { echo "pr-sync: gh pr edit failed" >&2; write_file; exit 2; }
  gh pr view "$number" -R "$repo" --json title,body > "$tmp/after.json" 2>"$tmp/gh.err" || { echo "pr-sync: cannot read back $repo#$number" >&2; exit 2; }
  jq -r .body "$tmp/after.json" > "$tmp/after.raw"; normalize "$tmp/after.raw" "$tmp/after"
  if ! cmp -s "$tmp/after" "$tmp/body" || [ "$(jq -r .title "$tmp/after.json")" != "$title" ]; then
    echo "pr-sync: GitHub does not show the local title and body after the edit" >&2; write_file; exit 1
  fi
fi
meta_set remote_body_sha "$local_sha"
meta_set synced_at "$(now)"
write_file
rm -f -- "$file.remote.md"
echo "synced: $(meta_get url)"
