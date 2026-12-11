#!/usr/bin/env bash
# issue-ref-check.sh - find GitHub issue and pull request references in a
# commit message that GitHub turns into a cross-reference.
#
# Usage: issue-ref-check.sh [<file>|-]
#   Reads the message from <file>, or from stdin when <file> is "-" or absent.
#
# GitHub adds an entry to the timeline of the referenced issue or pull request
# for each commit that holds the reference, so each push, rebase, or amend of
# that commit adds one more entry. These forms are refused:
#   <owner>/<repo>#<number>   longhorn/longhorn#13050
#   #<number>                 #13050
#   GH-<number>               GH-13050
#   a GitHub issue, pull request, or discussion URL
# Write <owner>/<repo>-<number> instead, for example longhorn/longhorn-13050.
#
# Exit status: 0 no reference, 1 a reference was found (the lines are printed),
# 2 usage error.
set -euo pipefail

case ${1:--} in
  -h|--help) sed -n '2,19p' "${BASH_SOURCE[0]}" | cut -c3-; exit 0 ;;
esac
[ $# -le 1 ] || { echo "usage: issue-ref-check.sh [<file>|-]" >&2; exit 2; }
src=${1:--}
if [ "$src" = - ]; then
  msg=$(cat)
else
  [ -r "$src" ] || { echo "issue-ref-check.sh: cannot read $src" >&2; exit 2; }
  msg=$(cat -- "$src")
fi

pattern='[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+'
pattern+='|(^|[^A-Za-z0-9_./&#-])#[0-9]+'
pattern+='|(^|[^A-Za-z0-9_-])GH-[0-9]+'
pattern+='|github\.com/[^/[:space:]]+/[^/[:space:]]+/(issues|pull|discussions)/[0-9]+'

if hits=$(printf '%s\n' "$msg" | grep -nE -- "$pattern"); then
  printf 'GitHub cross-reference in the commit message; write <owner>/<repo>-<number>, such as longhorn/longhorn-13050:\n'
  printf '%s\n' "$hits" | sed 's/^/  line /'
  exit 1
fi
exit 0
