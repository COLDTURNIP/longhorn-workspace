#!/usr/bin/env bash
# Remove inactive local tickets only when GitHub confirms the issue is closed.
set -euo pipefail
export LC_ALL=C

usage() {
    cat <<'USAGE'
Usage: ticket_cleanup.sh [options]

Scan immediate entries of the workspace's ticket/ directory. Match the prefix
^(longhorn|lh)[-_]([0-9]+)[-_] and check issues in github.com/longhorn/longhorn.
Files and directories qualify only if the issue is closed and every local
entry in the tree has an mtime strictly older than the cutoff.

Options:
  --older-than AGE    Positive integer plus days, weeks, months, or years.
                     Default: '90 days' (GNU date UTC calendar arithmetic).
  --ticket-root DIR   Explicit ticket directory, whose basename must be ticket.
                     Default: discover the workspace from the current directory.
  --delete            Permanently delete qualifying entries (no prompt).
  -n, --dry-run       Preview only (default); conflicts with --delete.
  -h, --help          Show help.

Examples (from the workspace root):
  bash agent-skills/ticket-cleanup/ticket_cleanup.sh
  bash agent-skills/ticket-cleanup/ticket_cleanup.sh --older-than '90 days'
  bash agent-skills/ticket-cleanup/ticket_cleanup.sh --older-than '90 days' --delete

Requires Bash 4+, gh with GitHub access, and GNU coreutils/findutils plus awk.
Open issues, pull requests, failed lookups, symlink entries, and entries with
unreadable or different-device subtrees are retained. No symlinks in ticket
trees are followed. Entries that a file in the workspace's docs/decisions/
names as ticket/<entry> are retained, and the output names the linking files.
Symlinks on the path to docs/decisions/ are followed, not inside it. A failed
check of docs/decisions/ retains the entry.
Directory entries with decision work that waits are retained: description.md
or issues/*.md has Status: needs-decision above its first "## " heading, or
packets/*.md has no "## Decision" heading outside a fenced code block (an S1
notice included). A symlink at these paths is not followed and retains the
entry. The output names those files.
Run while ticket writers, precedent writers, and mounts are inactive; checks
are not atomic with rm.
Exit: 0 completed; 1 lookup/scan/deletion errors (possibly partial cleanup);
      2 invalid arguments; 3 missing prerequisites or unsafe ticket root.
USAGE
}

fail() {
    printf 'ERROR: %s\n' "$2" >&2
    exit "$1"
}

report() {
    printf '%s issue=%s path=%q %s\n' "$1" "$issue" "$entry" "$2"
}

older_than='90 days'
ticket_root=''
delete=false
explicit_dry_run=false
while (($#)); do
    case "$1" in
        --older-than|--ticket-root)
            (($# >= 2)) && [[ -n $2 ]] || fail 2 "Missing value for $1"
            case "$1" in
                --older-than) older_than=$2 ;;
                --ticket-root) ticket_root=$2 ;;
            esac
            shift 2
            ;;
        --delete) delete=true; shift ;;
        -n|--dry-run) explicit_dry_run=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) fail 2 'Unknown argument; use --help' ;;
    esac
done
[[ $delete != true || $explicit_dry_run != true ]] || fail 2 '--delete conflicts with --dry-run'
[[ $older_than =~ ^([1-9][0-9]*)[[:space:]]+(days?|weeks?|months?|years?)$ ]] ||
    fail 2 "Invalid age; use a positive integer and days, weeks, months, or years"
older_than="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
((BASH_VERSINFO[0] >= 4)) || fail 3 'Bash 4 or newer is required'
for command in gh date find awk realpath stat rm; do
    command -v "$command" >/dev/null 2>&1 || fail 3 "Missing command: $command"
done
date --version >/dev/null 2>&1 && find --version >/dev/null 2>&1 &&
    stat --version >/dev/null 2>&1 && rm --version >/dev/null 2>&1 ||
    fail 3 'GNU coreutils and findutils are required'

if [[ -z $ticket_root ]]; then
    workspace=$PWD
    while [[ ! -f $workspace/AGENTS.md || ! -d $workspace/agent-skills || ! -d $workspace/ticket ]]; do
        [[ $workspace != / ]] || fail 3 'Workspace not found; specify --ticket-root'
        workspace=$(dirname -- "$workspace")
    done
    ticket_root=$workspace/ticket
fi
while [[ $ticket_root != / && $ticket_root == */ ]]; do ticket_root=${ticket_root%/}; done
[[ -d $ticket_root && ! -L $ticket_root ]] || fail 3 'Ticket root must be a directory, not a symlink'
ticket_root=$(realpath -e -- "$ticket_root") || fail 3 'Cannot resolve ticket root'
[[ ${ticket_root##*/} == ticket && $ticket_root != /ticket ]] ||
    fail 3 'Refusing a root-level directory or a directory not named ticket'
root_identity=$(stat --printf='%d:%i' -- "$ticket_root") || fail 3 'Cannot stat ticket root'
# Precedents of the workspace link to ticket folders as evidence. The ticket
# root's parent is the workspace, also with an explicit --ticket-root.
decisions_dir=${ticket_root%/*}/docs/decisions

# Freeze one cutoff for the run, including rechecks. Absolute UTC input avoids
# daylight-saving transitions; relative months/years follow GNU date semantics.
now=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
cutoff=$(date -u --date="$now $older_than ago" +%s 2>/dev/null) || fail 2 'Age is outside the supported date range'
now_epoch=$(date -u --date="$now" +%s)
[[ $cutoff =~ ^[0-9]+$ ]] && ((cutoff < now_epoch)) || fail 2 'Age must produce a past cutoff after the Unix epoch'
cutoff_label=$(date -u --date="@$cutoff" '+%Y-%m-%dT%H:%M:%SZ')
printf 'Mode=%s repository=longhorn/longhorn older-than=%q cutoff=%s root=%q\n' \
    "$([[ $delete == true ]] && printf delete || printf dry-run)" "$older_than" "$cutoff_label" "$ticket_root"

query_issue() {
    # Pin the host and repository, independent of GH_HOST, GH_REPO, or git remotes.
    # The issues REST endpoint also returns PRs, so explicitly distinguish them.
    GH_PROMPT_DISABLED=1 gh api --hostname github.com --method GET \
        "repos/longhorn/longhorn/issues/$1" \
        --jq 'if .pull_request then "PULL_REQUEST" else .state end' 2>/dev/null
}

latest_mtime() {
    local path=$1 device
    device=$(stat --printf='%d' -- "$path") || return 1
    # NUL-delimited names are unnecessary here: find emits only device/time
    # numbers. Include directories (additions/removals) and symlinks themselves.
    # -xdev still visits the mountpoint, whose device mismatch rejects the tree.
    find -P "$path" -xdev -printf '%D %T@\n' 2>/dev/null |
        awk -v device="$device" '
            $1 != device { bad = 1 }
            !seen || $2 > latest { latest = $2; seen = 1 }
            END {
                if (bad || !seen) exit 1
                printf "%.9f\n", latest
            }'
}

# Print "found" when the input names ticket/<entry> as a whole path component,
# else "none". The input is joined into one string, so that an entry name with a
# newline also matches. A name character must not come before "ticket/". After
# the name, a run of ".", "_", "*", or "~" (sentence punctuation or Markdown
# emphasis) can follow, and then no name character. A name such as <entry>.md
# or <entry>+copy is a different name.
link_program='
{ text = text $0 "\n" }
END {
    target = ENVIRON["TARGET"]; size = length(target); offset = 0; found = 0
    while (!found && (at = index(substr(text, offset + 1), target)) > 0) {
        start = offset + at
        before = start > 1 ? substr(text, start - 1, 1) : ""
        rest = substr(text, start + size)
        match(rest, /^[._*~]*/)
        after = substr(rest, RLENGTH + 1, 1)
        if (before !~ /[A-Za-z0-9.+-]/ && after !~ /[A-Za-z0-9+-]/)
            found = 1
        offset = start
    }
    print found ? "found" : "none"
}'

# Return 0 only when stat confirms that the path does not exist. Other lookup
# failures (for example, a path that is too long) do not confirm absence.
confirmed_absent() {
    local error
    [[ ! -e $1 && ! -L $1 ]] || return 1
    error=$(stat -- "$1" 2>&1 >/dev/null) && return 1
    # Match the end of the message: the path itself can contain these words.
    [[ $error == *': No such file or directory' ]]
}

# Set link_files to the quoted paths, relative to docs/decisions/, of the files
# that name ticket/<entry>. When the check is incomplete, set link_error and
# return 1, so that the caller retains the entry.
find_precedent_links() {
    local target="ticket/$1" docs_dir=${decisions_dir%/*} file result
    local scan_status=''
    link_files='' link_error=''
    confirmed_absent "$docs_dir" && return 0
    if [[ ! -d $docs_dir || ! -x $docs_dir ]]; then
        link_error="cannot search $(printf '%q' "$docs_dir")"
        return 1
    fi
    confirmed_absent "$decisions_dir" && return 0
    if [[ ! -d $decisions_dir || ! -r $decisions_dir || ! -x $decisions_dir ]]; then
        link_error="$(printf '%q' "$decisions_dir") is not a readable directory"
        return 1
    fi
    if ! command -v sort >/dev/null 2>&1; then
        link_error='missing command: sort'
        return 1
    fi
    while IFS= read -r -d '' file; do
        # find prints paths that start with decisions_dir, never "status:".
        if [[ $file == status:* ]]; then
            scan_status=${file#status:}
            continue
        fi
        if ! result=$(TARGET=$target awk "$link_program" < "$file" 2>/dev/null) ||
            [[ $result != found && $result != none ]]; then
            link_error="cannot read $(printf '%q' "$file")"
            return 1
        fi
        [[ $result == found ]] || continue
        link_files+="${link_files:+ }$(printf '%q' "${file#"$decisions_dir"/}")"
    done < <(find -H "$decisions_dir" -mindepth 1 \( -name .jj -o -name .git \) -prune \
                 -o -type f -print0 2>/dev/null | sort -z
             printf 'status:%s:%s\0' "${PIPESTATUS[0]}" "${PIPESTATUS[1]}")
    if [[ $scan_status != 0:0 ]]; then
        link_error="cannot list the files in $(printf '%q' "$decisions_dir")"
        return 1
    fi
}

# Report and return 0 when docs/decisions/ links to the entry or the check fails.
retained_by_link() {
    if ! find_precedent_links "$name"; then
        report ERROR "cannot check precedent links: $link_error; retained"
        errors=$((errors + 1))
        return 0
    fi
    [[ -n $link_files ]] || return 1
    report KEEP "linked from docs/decisions ($link_files); delete by hand if needed"
    # Keep the entry also when the report cannot be written.
    return 0
}

# The decision workflow of the workspace stops work on a ticket until the user
# answers a background packet. The ticket file then has "Status: needs-decision"
# above its first "## " heading, and the packet file in packets/ has no
# "## Decision" heading yet. The writer of an S1 notice in packets/ removes it
# when the evidence work ends, so a notice file that is still there also waits.
# Print "status" when the header of a ticket file has Status: needs-decision,
# else "none". "**Status:**" and "**Status**:" are permitted, as in the inbox
# scan of the decision-packet skill.
status_program='
/^## / { exit }
match($0, /^[*]*Status[*]*:[*]*[ \t]*`?/) {
    value = substr($0, RLENGTH + 1)
    sub(/[ \t\r`*].*$/, "", value)
    if (value == "needs-decision") found = 1
}
END { print found ? "status" : "none" }'

# Print "none" when a packet file has a "## Decision" heading outside a fenced
# code block, else "notice" for an S1 notice ("- Kind: notice"), else "packet".
packet_program='
/^[ \t]*(```|~~~)/ { fenced = !fenced; next }
fenced { next }
/^##[ \t]+Decision[ \t\r]*$/ { answered = 1 }
tolower($0) ~ /^[ \t]*-[ \t]*kind[ \t]*:[ \t]*`?notice`?[ \t\r]*$/ { notice = 1 }
END { print answered ? "none" : notice ? "notice" : "packet" }'

# Set waiting_reasons to the files of a directory entry that wait for the
# decision workflow, relative to the entry and quoted. The files are
# description.md, issues/*.md, and packets/*.md. A symlink at one of these paths
# is not followed and keeps the entry, because the inbox scan follows it. When
# the check is incomplete, set waiting_error and return 1, so that the caller
# retains the entry.
find_waiting_decisions() {
    local dir=$1 sub file kind program
    local -a files=()
    local -A found=()
    waiting_reasons='' waiting_error=''
    [[ -d $dir && ! -L $dir ]] || return 0
    if [[ ! -r $dir || ! -x $dir ]]; then
        waiting_error="cannot read $(printf '%q' "$dir")"
        return 1
    fi
    files=("$dir/description.md")
    for sub in issues packets; do
        if [[ -L $dir/$sub ]]; then
            found[link]+="${found[link]:+ }$sub"
            continue
        fi
        [[ -d $dir/$sub ]] || continue
        if [[ ! -r $dir/$sub || ! -x $dir/$sub ]]; then
            waiting_error="cannot read $(printf '%q' "$dir/$sub")"
            return 1
        fi
        files+=("$dir/$sub"/*.md)
    done
    for file in "${files[@]}"; do
        if [[ -L $file ]]; then
            found[link]+="${found[link]:+ }$(printf '%q' "${file#"$dir"/}")"
            continue
        fi
        if [[ ! -f $file ]]; then
            confirmed_absent "$file" && continue
            waiting_error="not a regular file: $(printf '%q' "$file")"
            return 1
        fi
        program=$status_program
        [[ $file != "$dir"/packets/* ]] || program=$packet_program
        if ! kind=$(awk "$program" 2>/dev/null < "$file") ||
            [[ ! $kind =~ ^(none|status|packet|notice)$ ]]; then
            waiting_error="cannot read $(printf '%q' "$file")"
            return 1
        fi
        [[ $kind != none ]] || continue
        found[$kind]+="${found[$kind]:+ }$(printf '%q' "${file#"$dir"/}")"
    done
    for kind in status packet notice link; do
        [[ -n ${found[$kind]:-} ]] || continue
        case $kind in
            status) waiting_reasons+="${waiting_reasons:+; }Status needs-decision" ;;
            packet) waiting_reasons+="${waiting_reasons:+; }no Decision section" ;;
            notice) waiting_reasons+="${waiting_reasons:+; }S1 notice" ;;
            link) waiting_reasons+="${waiting_reasons:+; }symlink not followed" ;;
        esac
        waiting_reasons+=": ${found[$kind]}"
    done
}

# Report and return 0 when the entry waits for the decision workflow or the
# check fails.
retained_by_decision() {
    if ! find_waiting_decisions "$entry"; then
        report ERROR "cannot check the decision state: $waiting_error; retained"
        errors=$((errors + 1))
        return 0
    fi
    [[ -n $waiting_reasons ]] || return 1
    report KEEP "decision work waits ($waiting_reasons); delete by hand if needed"
    # Keep the entry also when the report cannot be written.
    return 0
}
is_old() {
    awk -v latest="$1" -v cutoff="$cutoff" 'BEGIN { exit !(latest < cutoff) }'
}

declare -A states=()
matched=0
eligible=0
deleted=0
retained=0
errors=0
shopt -s nullglob
for entry in "$ticket_root"/*; do
    name=${entry##*/}
    [[ $name =~ ^(longhorn|lh)[-_]([0-9]+)[-_] ]] || continue
    issue=${BASH_REMATCH[2]}
    # Strip leading zeros without arithmetic overflow for unusual names.
    issue=${issue#"${issue%%[!0]*}"}
    issue=${issue:-0}
    matched=$((matched + 1))
    retained=$((retained + 1))
    if [[ -L $entry || ( ! -d $entry && ! -f $entry ) ]]; then
        report KEEP 'symlink or unsupported entry type'
        continue
    fi
    if ! identity=$(stat --printf='%d:%i' -- "$entry"); then
        report ERROR 'cannot stat entry; retained'
        errors=$((errors + 1))
        continue
    fi
    retained_by_link && continue
    retained_by_decision && continue
    if [[ -z ${states[$issue]+present} ]]; then
        if ! state=$(query_issue "$issue"); then state=ERROR; fi
        states[$issue]=$state
    fi
    state=${states[$issue]}
    case "$state" in
        closed) ;;
        open|PULL_REQUEST) report KEEP "GitHub state=$state"; continue ;;
        *)
            report ERROR 'GitHub lookup failed or returned an unknown state; retained (check gh auth status --hostname github.com)'
            errors=$((errors + 1))
            continue
            ;;
    esac
    if ! latest=$(latest_mtime "$entry"); then
        report ERROR 'cannot scan tree or found a different-device subtree; retained'
        errors=$((errors + 1))
        continue
    fi
    if ! is_old "$latest"; then
        report KEEP 'local modification at or after cutoff'
        continue
    fi
    if [[ $delete != true ]]; then
        report WOULD_DELETE "closed and inactive; latest-mtime=$latest"
        eligible=$((eligible + 1))
        retained=$((retained - 1))
        continue
    fi

    # Never use cached status to authorize removal. A changed/reopened ticket
    # between discovery and deletion must be retained.
    if ! state=$(query_issue "$issue"); then state=ERROR; fi
    case "$state" in
        closed) ;;
        open|PULL_REQUEST) report KEEP "GitHub state changed to $state"; continue ;;
        *) report ERROR 'GitHub recheck failed; retained'; errors=$((errors + 1)); continue ;;
    esac
    if [[ -L $ticket_root || ! -d $ticket_root ]] ||
        [[ $(stat --printf='%d:%i' -- "$ticket_root") != "$root_identity" ]]; then
        fail 3 'Ticket root changed during cleanup; stopping'
    fi
    if [[ -L $entry || ! -e $entry ]] ||
        [[ $(stat --printf='%d:%i' -- "$entry") != "$identity" ]]; then
        report ERROR 'entry changed during cleanup; retained'
        errors=$((errors + 1))
        continue
    fi
    if ! latest=$(latest_mtime "$entry"); then
        report ERROR 'local tree recheck failed; retained'
        errors=$((errors + 1))
        continue
    fi
    if ! is_old "$latest"; then
        report KEEP 'local tree became active during cleanup'
        continue
    fi
    retained_by_link && continue
    retained_by_decision && continue
    eligible=$((eligible + 1))
    if rm -rf --one-file-system --preserve-root=all -- "$entry"; then
        report DELETED 'closed and inactive'
        deleted=$((deleted + 1))
        retained=$((retained - 1))
    else
        report ERROR 'deletion failed; inspect for partial removal'
        errors=$((errors + 1))
    fi
done
printf 'Summary: matched=%d eligible=%d deleted=%d retained=%d errors=%d\n' \
    "$matched" "$eligible" "$deleted" "$retained" "$errors"
((errors == 0))
