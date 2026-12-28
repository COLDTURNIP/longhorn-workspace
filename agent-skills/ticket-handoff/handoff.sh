#!/usr/bin/env bash
# Hand one ticket file to a fresh Pi session in a new Herdr app tab, run by
# herdr-core (hc), with a handoff prompt that tells it where to start, what it
# owns, and how to report to this session when it is done.
#
# Usage: agent-skills/ticket-handoff/handoff.sh [options] <ticket-file>
#
#   <ticket-file>          ticket/<folder>/issues/NN-<slug>.md
#   --agent <name>         hc name of the new agent (default: impl-NN)
#   --notify <address>     hc address that receives the report (default: this
#                          terminal, $HC_TERMINAL_ID)
#   --base <repo>=<rev>    a checkout and the commit to build on, such as
#                          repo/longhorn-manager=709282a7; repeatable
#   --push                 the user allows pushing the ticket bookmark to origin
#                          (without it: the scoping session pushes after review)
#   --verify-only          the ticket changes no repository file; the --base
#                          revisions are what it verifies
#   --rewrite              the user approved rewriting and force-pushing (with
#                          lease) the bookmarks the ticket names
#   --shared-status        another ticket runs at the same time; STATUS.md is
#                          shared
#   --cluster              the ticket uses the shared test cluster
#   --outlive-parent       keep the agent running when this session ends
#                          (default: it ends with this session)
#   --note <text>          one more instruction; repeatable. No note changes
#                          the review step
#   --no-review <reason>   the ticket changes only go.mod, go.sum, vendor/,
#                          or commit messages (a pin, a message-only
#                          rewrite), so its agent runs no review
#   --skill <name>         skill to start with (default: implement)
#   --dry-run              print the prompt and the command, start nothing
#
# Prints the terminal address, the agent name, the tab id, and the report
# address. Requires hc and HC_TERMINAL_ID (a terminal run by herdr-core).
set -euo pipefail

usage() { sed -n '6,32p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf '%s\n' "$*" >&2; exit 2; }

agent= notify= push=0 cluster=0 skill=implement dry=0 verify=0 rewrite=0 shared=0 outlive=0 no_review=
bases=() notes=()
while [ $# -gt 0 ]; do
  case $1 in
    --agent) [ $# -ge 2 ] || usage; agent=$2; shift 2 ;;
    --notify) [ $# -ge 2 ] || usage; notify=$2; shift 2 ;;
    --base) [ $# -ge 2 ] || usage; case $2 in *=*) ;; *) die "--base needs <repo>=<rev>: $2" ;; esac; bases+=("$2"); shift 2 ;;
    --push) push=1; shift ;;
    --verify-only) verify=1; shift ;;
    --rewrite) rewrite=1; shift ;;
    --shared-status) shared=1; shift ;;
    --cluster) cluster=1; shift ;;
    --outlive-parent) outlive=1; shift ;;
    --note) [ $# -ge 2 ] || usage; notes+=("$2"); shift 2 ;;
    --no-review) [ $# -ge 2 ] && [ -n "$2" ] || usage; no_review=$2; shift 2 ;;
    --skill) [ $# -ge 2 ] || usage; skill=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h|--help) usage ;;
    -*) die "unknown option: $1" ;;
    *) break ;;
  esac
done
[ $# -eq 1 ] || usage
ticket=$1
[ "$verify" -eq 0 ] || [ "$rewrite" -eq 0 ] || die "--verify-only and --rewrite exclude each other"
[ "$verify" -eq 0 ] || [ "$push" -eq 0 ] || die "--verify-only and --push exclude each other"
# The prompt holds one statement about the review, and it says that no note
# changes it. A note that tells the agent to skip the code review still gives
# the agent two rules, so the script refuses the plain forms of such a note:
# a negation right before "code review".
skip_review='(^|[^a-z])(skip|do not run|don.t run|not run|no|without)[^a-z]+(the |a |any |skill://)?code[ -]review'
for n in "${notes[@]}"; do
  [[ ! ${n,,} =~ $skip_review ]] ||
    die "a --note cannot switch the code review off; pass --no-review \"<reason>\": $n"
done

[ -f "$ticket" ] || die "no such ticket file: $ticket"
case $ticket in ticket/*/issues/*.md) ;; *) die "expected ticket/<folder>/issues/NN-<slug>.md: $ticket" ;; esac
folder=${ticket%/issues/*}
[ -f "$folder/STATUS.md" ] || die "no $folder/STATUS.md: write the state a fresh session needs first"
# The reply language travels in the prompt itself: a pointer to STATUS.md
# alone did not keep a new session on it.
language=$(awk '/^## Language \(first rule\)/ { f = 1; next } /^## / { f = 0 } f' "$folder/STATUS.md" |
  tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')
[ -n "$language" ] ||
  die "no '## Language (first rule)' section in $folder/STATUS.md: ask the user for the reply language and write it there first"
base=$(basename "$ticket" .md)
number=${base%%-*}
key=$(basename "$folder")
agent=${agent:-impl-$number}
case $agent in *[!a-z0-9_-]*|'') die "--agent must be 1-32 of a-z 0-9 - _: $agent" ;; esac
[ ${#agent} -le 32 ] || die "--agent must be 1-32 of a-z 0-9 - _: $agent"

if [ "$dry" -eq 0 ]; then
  command -v hc >/dev/null 2>&1 || die "hc is not on PATH"
  [ -n "${HC_TERMINAL_ID:-}" ] || die "not in a terminal run by herdr-core (HC_TERMINAL_ID is empty)"
  if hc get "$agent" >/dev/null 2>&1; then
    die "a live hc terminal named $agent exists already; pass --agent"
  fi
fi
notify=${notify:-${HC_TERMINAL_ID:-<this terminal>}}

prompt="/skill:$skill $ticket -- Handoff from the scoping session. Language (first rule, from STATUS.md): $language Read $folder/STATUS.md first, then $folder/decisions.md and $folder/spec.md if they exist, the ticket, and the Comments section of the ticket. When you finish, write the result of the ticket as one entry in STATUS.md; at the acceptance, the scoping session moves it to history.md."
if [ "$verify" -eq 1 ]; then
  if [ ${#bases[@]} -gt 0 ]; then
    prompt+=" Verify:"
    for b in "${bases[@]}"; do prompt+=" ${b%%=*} at ${b#*=};"; done
  fi
  prompt+=" this ticket changes no repository file: write to no checkout and commit nothing. Build images from these revisions with scripts/build-image-from-rev.sh, never from a checkout."
  [ "$cluster" -eq 1 ] && prompt+=" You are the only user of the shared test cluster; restore the cluster to its state before the ticket when done."
else
  if [ ${#bases[@]} -gt 0 ]; then
    prompt+=" Build on:"
    for b in "${bases[@]}"; do prompt+=" ${b%%=*} at ${b#*=};"; done
    if [ "$rewrite" -eq 1 ]; then
      prompt+=" the user approved rewriting and force-pushing (with lease) exactly the bookmarks the ticket names; for those, the rewritten commits replace the old ones. Rewrite nothing else."
    else
      prompt+=" one child commit per repository. Published commits are not rewritten."
    fi
  fi
  prompt+=" You are the only writer in those checkouts"
  [ "$cluster" -eq 1 ] && prompt+=" and the only user of the shared test cluster; restore the cluster to its state before the ticket when done"
  prompt+="."
fi
if [ "$shared" -eq 1 ]; then
  prompt+=" Another ticket runs at the same time and shares $folder/STATUS.md: edit only your own entries, with small targeted edits, and read the file again right before each edit; never rewrite it whole. The scoping session writes only to the Comments of ticket files, and to the entry of a ticket that it accepts."
else
  prompt+=" While you run, you own $folder/STATUS.md; the scoping session writes only to the Comments of ticket files."
fi
if [ "$push" -eq 1 ] || [ "$rewrite" -eq 1 ]; then
  prompt+=" The user allows pushing the ticket bookmark to origin after the ticket."
elif [ "$verify" -eq 0 ]; then
  prompt+=" Do not push: the scoping session pushes after it accepts the ticket."
else
  prompt+=" Do not push."
fi
for n in "${notes[@]}"; do prompt+=" $n"; done
[ ${#notes[@]} -eq 0 ] || prompt+=" No note above changes the review step that follows."
if [ -n "$no_review" ]; then
  prompt+=" Review: this ticket changes only go.mod, go.sum, vendor/, or commit messages ($no_review), so run no review and start no agents. Pass --no-review \"$no_review\" to scripts/pre-push-check.sh. If the ticket needs a change of another file, stop and report: that change needs a review."
else
  prompt+=" Review: for a code change, before each push and before you report, run skill://code-review as repo/AGENTS.md describes ('Review and pull request text'): on all feature commits of each bookmark that the ticket changes, not only on your own diff. Fix the findings in scope and list the others with a reason. Write one line per repository into the ticket Comments, 'Review <repository> tree <first 8 digits of git rev-parse HEAD^{tree}>: <result>', and pass --review $ticket to scripts/pre-push-check.sh. You may start the agents that the review needs and a reviewer design-document review; start no other agents."
fi
prompt+=" Every live check you could not run goes into a 'Not verified' list in the ticket Comments."
if [ "$verify" -eq 1 ]; then commits="commits none"; else commits="commits <short ids>"; fi
prompt+=" When the ticket is completely finished (committed, pushed if allowed, STATUS.md and the ticket file updated), report to the scoping session by running exactly: hc send $notify \"$agent: ticket $number is finished, $commits. Please review.\" -- If you stop early because you are blocked or need a decision, send the same kind of message with hc send $notify, saying what it is. If hc send refuses because the scoping session is blocked (it has an open dialog), wait 60 seconds and send again, up to 30 times; never use --force. Do not wait for a reply."

label="${key%%-[a-z]*} t$number"
run_args=(--bg --json --name "$agent" --cwd "$PWD" --label "where=$label")
[ "$outlive" -eq 0 ] || run_args+=(--outlive-parent)

space=
if [ "$dry" -eq 0 ]; then
  space=$(hc get --json "$HC_TERMINAL_ID" 2>/dev/null | jq -r '.labels["herdr.space"] // empty')
fi
tab=
if [ -n "$space" ] || [ "$dry" -eq 1 ]; then
  tab=tb$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  run_args+=(--label "herdr.space=${space:-<this space>}" --label "herdr.tab=$tab")
fi

if [ "$dry" -eq 1 ]; then
  printf 'tab name: %s\nagent: %s\nnotify: %s\ncommand: hc run %s -- pi <prompt>\n\n%s\n' \
    "$label" "$agent" "$notify" "${run_args[*]}" "$prompt"
  exit 0
fi

out=$(hc run "${run_args[@]}" -- pi "$prompt")
address=$(jq -r '.address // empty' <<<"$out")
[ -n "$address" ] || die "hc run returned no address: $out"

# The app creates the tab when it sees the labels; rename it once it exists.
if [ -n "$tab" ] && command -v herdr-app >/dev/null 2>&1; then
  for _ in $(seq 1 20); do
    if herdr-app do tab.rename "{\"id\":\"$tab\",\"name\":\"$label\"}" 2>/dev/null | jq -e '.ok == true' >/dev/null 2>&1; then
      break
    fi
    sleep 0.5
  done
fi
printf 'terminal=%s agent=%s tab=%s notify=%s\n' "$address" "$agent" "${tab:-none}" "$notify"
