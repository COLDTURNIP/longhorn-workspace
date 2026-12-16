# shellcheck shell=bash disable=SC2034
# Sourced by the scripts of the copilot-pr-review skill.
#
# parse_target <target> sets owner, name, number, and slug (owner/name).
# A target is owner/name#<number>, name#<number>, #<number>, or <number>.
# For name#<number>, the owner is $PR_REVIEW_OWNER, else the owner of the
# repository of the current directory (gh repo view). For #<number> and
# <number>, the repository is that of the current directory.
# Returns 1 for a bad target, 2 when gh cannot find the repository.
parse_target() {
  local target=$1 repo nwo
  case $target in
    *'#'*'#'*) return 1 ;;
    *'#'*) repo=${target%%#*}; number=${target##*#} ;;
    *) repo=""; number=$target ;;
  esac
  case $number in '' | *[!0-9]* | 0*) return 1 ;; esac
  case $repo in
    */*/* | /* | */) return 1 ;;
    */*) owner=${repo%%/*}; name=${repo#*/} ;;
    '')
      nwo=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || return 2
      owner=${nwo%%/*}; name=${nwo#*/} ;;
    *)
      name=$repo; owner=${PR_REVIEW_OWNER:-}
      if [ -z "$owner" ]; then
        owner=$(gh repo view --json owner --jq .owner.login 2>/dev/null) || return 2
      fi ;;
  esac
  [ -n "$owner" ] && [ -n "$name" ] || return 1
  slug=$owner/$name
}

# resolve_target <program> <target>: parse_target, or print an error and exit.
resolve_target() {
  local rc=0
  parse_target "$2" || rc=$?
  case $rc in
    0) ;;
    1) echo "$1: bad target '$2' (owner/name#<number>, name#<number>, or <number>)" >&2; exit 2 ;;
    *) echo "$1: cannot find the repository of '$2'; give owner/name#<number>" >&2; exit 2 ;;
  esac
}

# A jq definition: is_copilot is true for a login of the Copilot reviewer.
# GraphQL names it copilot-pull-request-reviewer, REST adds [bot], and some
# views show Copilot. Use the exact names: a human login can contain
# "copilot".
COPILOT_JQ='def is_copilot: (. // "") | test("^(copilot-pull-request-reviewer(\\[bot\\])?|Copilot)$");'
