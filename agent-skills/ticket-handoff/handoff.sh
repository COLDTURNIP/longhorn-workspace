#!/usr/bin/env bash
# Hand one ticket file to a fresh Pi session in a new Herdr tab, with a
# handoff prompt that tells it where to start, what it owns, and how to
# notify this session when it is done.
#
# Usage: agent-skills/ticket-handoff/handoff.sh [options] <ticket-file>
#
#   <ticket-file>          ticket/<folder>/issues/NN-<slug>.md
#   --agent <name>         Herdr name of the new agent (default: impl-NN)
#   --notify <name>        Herdr name of this session (default: the current
#                          name of this pane, or scope-<ticket number> after
#                          renaming the pane to it)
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
#   --note <text>          one more instruction; repeatable
#   --skill <name>         skill to start with (default: implement)
#   --dry-run              print the prompt and the commands, start nothing
#
# Prints the tab id, the pane id, and the agent name. Requires HERDR_ENV=1.
set -euo pipefail

usage() { sed -n '6,28p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { printf '%s\n' "$*" >&2; exit 2; }

agent= notify= push=0 cluster=0 skill=implement dry=0 verify=0 rewrite=0 shared=0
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
    --note) [ $# -ge 2 ] || usage; notes+=("$2"); shift 2 ;;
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

[ -f "$ticket" ] || die "no such ticket file: $ticket"
case $ticket in ticket/*/issues/*.md) ;; *) die "expected ticket/<folder>/issues/NN-<slug>.md: $ticket" ;; esac
folder=${ticket%/issues/*}
[ -f "$folder/STATUS.md" ] || die "no $folder/STATUS.md: write the state a fresh session needs first"
base=$(basename "$ticket" .md)
number=${base%%-*}
key=$(basename "$folder")
agent=${agent:-impl-$number}
[ "$dry" -eq 1 ] || [ "${HERDR_ENV:-}" = 1 ] || die "not inside Herdr (HERDR_ENV is not 1)"

if [ -z "$notify" ] && [ "$dry" -eq 0 ]; then
  notify=$(herdr agent get "$HERDR_PANE_ID" 2>/dev/null | jq -r '.result.agent.name // empty')
fi
notify=${notify:-scope-${key%%-[a-z]*}}
if [ "$dry" -eq 0 ] && herdr agent get "$agent" >/dev/null 2>&1; then
  die "a Herdr agent named $agent exists already; pass --agent"
fi

prompt="/skill:$skill $ticket -- Handoff from the scoping session. Read $folder/STATUS.md first, then $folder/spec.md if it exists, the ticket, and the Comments section of the ticket."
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
  prompt+=" Another ticket runs at the same time and shares $folder/STATUS.md: edit only your own entries, with small targeted edits, and read the file again right before each edit; never rewrite it whole. The scoping session writes only to the Comments of ticket files."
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
prompt+=" Every live check you could not run goes into a 'Not verified' list in the ticket Comments."
if [ "$verify" -eq 1 ]; then commits="commits none"; else commits="commits <short ids>"; fi
prompt+=" When the ticket is completely finished (committed, pushed if allowed, STATUS.md and the ticket file updated), notify the scoping session by running exactly: herdr agent prompt $notify \"$agent: ticket $number is finished, $commits. Please review.\" -- If you stop early because you are blocked or need a decision, send the same kind of message saying what it is. Do not wait for a reply."

label="${key%%-[a-z]*} ticket $number"
if [ "$dry" -eq 1 ]; then
  printf 'tab label: %s\nagent: %s\nnotify: %s\n\n%s\n' "$label" "$agent" "$notify" "$prompt"
  exit 0
fi

current=$(herdr agent get "$HERDR_PANE_ID" 2>/dev/null | jq -r '.result.agent.name // empty')
if [ "$current" != "$notify" ]; then
  herdr agent rename "$HERDR_PANE_ID" "$notify" >/dev/null
fi
tab=$(herdr tab create --workspace "$HERDR_WORKSPACE_ID" --cwd "$PWD" --label "$label" --no-focus)
tab_id=$(jq -r .result.tab.tab_id <<<"$tab")
pane=$(jq -r .result.root_pane.pane_id <<<"$tab")
herdr agent start "$agent" --kind pi --pane "$pane" --timeout 60000 >/dev/null
herdr agent prompt "$agent" "$prompt" >/dev/null
printf 'tab=%s pane=%s agent=%s notify=%s\n' "$tab_id" "$pane" "$agent" "$notify"
