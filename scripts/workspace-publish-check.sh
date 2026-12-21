#!/usr/bin/env bash
# Check that a push of the workspace repository publishes no local context.
#
# Usage: scripts/workspace-publish-check.sh [--base <git-rev>] [<rev>]
#   <rev> defaults to HEAD (under jj, pass @-). --base defaults to the
#   remote branch origin/main.
#
# Gates, on the commits <base>..<rev>:
#   paths     the tree of <rev> tracks no file under a local-only path:
#             docs/ (except docs/agents/), ticket/, worktree/, repo/ (except
#             their AGENTS.md and the listed examples), tool/ (except
#             tool/repo_update.sh), GLOSSARY.md, .safety-ref, .env
#   content   added lines and commit messages hold no home path, private key,
#             credential assignment, or private or CGNAT IPv4 address
#   ascii     added lines are ASCII-only (ascii-added-lines.sh)
#   refs      commit messages hold no GitHub issue or pull request cross-reference
#             (agent-skills/commit-message/issue-ref-check.sh)
#   untracked no untracked file under agent-skills/, agents/, scripts/, or
#             docs/agents/ in the working copy (jj tracks new files there
#             only after `jj file track`)
#   scripts   a tracked text file of <rev> names no workspace script that
#             was removed or moved: a path scripts/<file> or
#             agent-skills/<skill>/scripts/<file> that exists in the history
#             of <rev> must also exist in its tree (a bare scripts/<file> in
#             a skill file is relative to the skill directory)
#
# Exit codes: 0 all gates pass, 1 a gate fails, 2 usage error.
set -euo pipefail

usage() { sed -n '2,25p' "${BASH_SOURCE[0]}" | cut -c3- >&2; exit 2; }
base=origin/main
rev=HEAD
while [ $# -gt 0 ]; do
  case $1 in
    --base) [ $# -ge 2 ] || usage; base=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) rev=$1; shift ;;
  esac
done

ws=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ws"
resolve() { # a git revision, or a jj revision such as @-
  if git rev-parse --verify -q "$1^{commit}" 2>/dev/null; then return; fi
  if command -v jj >/dev/null && [ -d "$ws/.jj" ]; then
    jj log -R "$ws" --ignore-working-copy --no-graph -r "$1" -T 'commit_id ++ "\n"' 2>/dev/null | head -n 1
  fi
}
base_id=$(resolve "$base"); rev_id=$(resolve "$rev")
[ -n "$base_id" ] || { echo "unknown base $base" >&2; exit 2; }
[ -n "$rev_id" ] || { echo "unknown rev $rev" >&2; exit 2; }
base=$base_id; rev=$rev_id
fail=0

# paths
allowed='^(repo/AGENTS\.md|repo/repo-list\.example\.json|ticket/AGENTS\.md|worktree/AGENTS\.md|tool/repo_update\.sh|docs/agents/[^/]+\.md)$'
blocked=$(git ls-tree -r --name-only "$rev" |
  grep -E '^(docs/|ticket/|worktree/|repo/|tool/|GLOSSARY\.md$|\.safety-ref$|\.env$)' |
  grep -Ev "$allowed" || true)
if [ -n "$blocked" ]; then
  echo "FAIL  paths: local-only files are tracked:"; sed 's/^/        /' <<<"$blocked"; fail=1
else
  echo "ok    paths: no local-only file is tracked"
fi

# content
pattern='(/home/[a-z_][a-z0-9_-]*/|/Users/[A-Za-z]|-----BEGIN [A-Z ]*PRIVATE KEY-----|(password|passwd|secret|token|api[_-]?key)[[:space:]]*[:=][[:space:]]*[^[:space:]<$"'"'"'{]{6,}|(^|[^0-9.])(10\.[0-9]{1,3}|192\.168|172\.(1[6-9]|2[0-9]|3[01])|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.[0-9]{1,3}(\.[0-9]{1,3})?([^0-9.]|$))'
added=$(git diff "$base" "$rev" -- . | grep -E '^\+' | grep -Ev '^\+\+\+ ' | grep -nE -i "$pattern" || true)
messages=$(git log --format='%h %B' "$base..$rev" | grep -nE -i "$pattern" || true)
if [ -n "$added$messages" ]; then
  echo "FAIL  content: possible local context:"
  [ -n "$added" ] && sed 's/^/        diff: /' <<<"$added" | cut -c1-200
  [ -n "$messages" ] && sed 's/^/        message: /' <<<"$messages" | cut -c1-200
  fail=1
else
  echo "ok    content: no home path, key, credential, or private address added"
fi

# ascii
if bash "$ws/agent-skills/ascii-scanner/ascii-added-lines.sh" --base "$base" --repo "$ws" >/dev/null 2>&1; then
  echo "ok    ascii: added lines are ASCII-only"
else
  echo "FAIL  ascii: run agent-skills/ascii-scanner/ascii-added-lines.sh --base $base --repo $ws"; fail=1
fi

# refs
refs=''
for c in $(git rev-list --reverse "$base..$rev"); do
  if ! out=$(git log -1 --format=%B "$c" | bash "$ws/agent-skills/commit-message/issue-ref-check.sh" - 2>&1); then
    refs+="${c:0:12}: $out"$'\n'
  fi
done
if [ -n "$refs" ]; then
  echo "FAIL  refs: write <owner>/<repo>-<number>, such as longhorn/longhorn-13050:"; printf '%s' "$refs" | sed 's/^/        /'; fail=1
else
  echo "ok    refs: no GitHub issue or pull request cross-reference in a commit message"
fi

# untracked
if command -v jj >/dev/null && [ -d "$ws/.jj" ]; then
  untracked=$(jj -R "$ws" status 2>/dev/null | sed -n 's/^? //p' | grep -E '^(agent-skills|agents|scripts|docs/agents)/' || true)
else
  untracked=$(git ls-files --others --exclude-standard -- agent-skills agents scripts docs/agents)
fi
if [ -n "$untracked" ]; then
  echo "FAIL  untracked: files that the push would miss (jj file track <path>):"; sed 's/^/        /' <<<"$untracked"; fail=1
else
  echo "ok    untracked: no untracked file under the published paths"
fi

# scripts
# A bare scripts/<file> in a file under agent-skills/<skill>/ is relative to
# that skill directory; elsewhere it is relative to the workspace root.
known=$(git log --format= --name-only "$rev" -- scripts agent-skills | grep -E '^(agent-skills/[^/]+/)?scripts/' | sort -u)
missing=$(git grep -I -o -E '(agent-skills/[a-z0-9-]+/)?scripts/[A-Za-z0-9_./-]+\.(sh|py)' "$rev" -- . 2>/dev/null |
  sed "s/^$rev://" | while IFS=: read -r file path; do
    case $path in
      agent-skills/*) echo "$path" ;;
      *) case $file in agent-skills/*/*) skill=${file#agent-skills/}; echo "agent-skills/${skill%%/*}/$path" ;; *) echo "$path" ;; esac ;;
    esac
  done | sort -u | grep -Fx -f <(printf '%s\n' "$known") | while read -r path; do
    git cat-file -e "$rev:$path" 2>/dev/null || echo "$path"
  done || true)
if [ -n "$missing" ]; then
  echo "FAIL  scripts: tracked files name removed or moved scripts:"; sed 's/^/        /' <<<"$missing"; fail=1
else
  echo "ok    scripts: no tracked file names a removed or moved script"
fi

exit $fail
