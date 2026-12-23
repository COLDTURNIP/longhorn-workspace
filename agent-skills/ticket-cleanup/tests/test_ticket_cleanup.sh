#!/usr/bin/env bash
# Offline tests: all cleanup targets and command doubles live under mktemp.
set -euo pipefail
export LC_ALL=C
SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../ticket_cleanup.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
export REAL_DATE REAL_FIND
REAL_DATE=$(command -v date)
REAL_FIND=$(command -v find)
mkdir -p "$TEMP/bin"
export PATH="$TEMP/bin:$PATH"

cat > "$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == api ]] || exit 90
shift
host='' method='' endpoint='' filter=''
while (($#)); do
    case "$1" in
        --hostname) host=$2; shift 2 ;;
        --method) method=$2; shift 2 ;;
        --jq) filter=$2; shift 2 ;;
        repos/*) endpoint=$1; shift ;;
        *) exit 91 ;;
    esac
done
[[ $host == github.com && $method == GET ]] || exit 92
[[ $endpoint =~ ^repos/longhorn/longhorn/issues/[0-9]+$ ]] || exit 93
[[ $filter == 'if .pull_request then "PULL_REQUEST" else .state end' ]] || exit 94
number=${endpoint##*/}
printf '%s\n' "$number" >> "$TEST_CONTROL/requests"
calls=0
if [[ -f $TEST_CONTROL/calls-$number ]]; then read -r calls < "$TEST_CONTROL/calls-$number"; fi
calls=$((calls + 1))
printf '%s\n' "$calls" > "$TEST_CONTROL/calls-$number"
state_file=$TEST_CONTROL/state-$number
if ((calls > 1)); then
    if [[ -f $TEST_CONTROL/next-$number ]]; then state_file=$TEST_CONTROL/next-$number; fi
    if [[ -f $TEST_CONTROL/touch-$number ]]; then
        IFS= read -r target < "$TEST_CONTROL/touch-$number"
        touch -- "$target"
    fi
fi
[[ -f $state_file ]] || exit 1
IFS= read -r state < "$state_file"
[[ $state != ERROR ]] || exit 1
printf '%s\n' "$state"
FAKE_GH

cat > "$TEMP/bin/date" <<'FAKE_DATE'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${TEST_NOW:-} && "$*" == '-u +%Y-%m-%dT%H:%M:%SZ' ]]; then
    printf '%s\n' "$TEST_NOW"
else
    exec "$REAL_DATE" "$@"
fi
FAKE_DATE

cat > "$TEMP/bin/find" <<'FAKE_FIND'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${TEST_FIND_FAIL:-} && "$*" == *"$TEST_FIND_FAIL"* ]]; then
    # Even a partial scan with an old timestamp must fail closed.
    printf '%s 946684800.0\n' "$(stat --printf='%d' -- "$TEST_FIND_FAIL")"
    exit 1
fi
if [[ -n ${TEST_OTHER_DEVICE:-} && "$*" == *"$TEST_OTHER_DEVICE"* ]]; then
    device=$(stat --printf='%d' -- "$TEST_OTHER_DEVICE")
    printf '%s 946684800.0\n%s0 946684800.0\n' "$device" "$device"
    exit 0
fi
exec "$REAL_FIND" "$@"
FAKE_FIND
chmod +x "$TEMP/bin/gh" "$TEMP/bin/date" "$TEMP/bin/find"

fail() { printf 'FAIL: %s\n%s\n' "$1" "${output:-}" >&2; exit 1; }
checks=0
pass() { checks=$((checks + 1)); printf 'ok %d - %s\n' "$checks" "$1"; }
case_number=0
new_case() {
    case_number=$((case_number + 1))
    case_root=$TEMP/case-$case_number
    root=$case_root/ticket
    export TEST_CONTROL=$case_root/control
    mkdir -p "$root" "$TEST_CONTROL"
    unset TEST_NOW TEST_FIND_FAIL TEST_OTHER_DEVICE
    output=''
}
state() { printf '%s\n' "$2" > "$TEST_CONTROL/state-$1"; }
old_tree() { "$REAL_FIND" "$1" -exec touch -h --date='2000-01-01 UTC' -- {} +; }
ticket() {
    mkdir -p "$root/$1/logs/extracted"
    printf 'diagnostics\n' > "$root/$1/logs/extracted/.hidden-log"
    old_tree "$root/$1"
    state "$2" closed
}
run_cleanup() {
    if output=$(bash "$SCRIPT" --ticket-root "$root" "$@" 2>&1); then rc=0; else rc=$?; fi
}
expect_status() { [[ $rc == "$1" ]] || fail "Expected exit $1, got $rc"; }
contains() { [[ $output == *"$1"* ]] || fail "Missing output: $1"; }
exists() { [[ -e $1 || -L $1 ]] || fail "Entry was removed: $1"; }
absent() { [[ ! -e $1 && ! -L $1 ]] || fail "Entry was not removed: $1"; }

new_case
number=0
for prefix in lh longhorn; do
    for first in - _; do
        for second in - _; do
            number=$((number + 1))
            ticket "$prefix$first$number${second}old" "$number"
        done
    done
done
# Execution-related environment variables must not enable deletion.
export DRY_RUN=false FORCE=true GH_HOST=example.invalid GH_REPO=other/repository
run_cleanup
expect_status 0
contains 'Mode=dry-run'
contains 'matched=8 eligible=8 deleted=0'
for path in "$root"/*; do exists "$path"; done
pass 'all prefix/separator combinations qualify; default is dry-run regardless of environment'

new_case
ticket lh-1-old 1
ticket lh-2-open 2; state 2 open
ticket lh-3-fresh-descendant 3; touch "$root/lh-3-fresh-descendant/logs/extracted/.hidden-log"
ticket lh_4_fresh-directory 4; touch "$root/lh_4_fresh-directory/logs"
ticket lh-5-future 5; touch --date='next year' "$root/lh-5-future/logs/extracted/.hidden-log"
ticket longhorn_6_pull-request 6; state 6 PULL_REQUEST
printf 'report\n' > "$root/longhorn_7-file.md"; old_tree "$root/longhorn_7-file.md"; state 7 closed
ticket lh-8-nested-link 8
mkdir -p "$case_root/outside"
printf 'must survive\n' > "$case_root/outside/recent-file"
ln -s "$case_root/outside" "$root/lh-8-nested-link/logs/external"
old_tree "$root/lh-8-nested-link"
ln -s "$case_root/outside" "$root/lh-9-top-link"
ticket community-10-unrelated 10
ticket lh-11-recent-root 11; touch "$root/lh-11-recent-root"
printf 'report\n' > "$root/lh_00012_file.md"; old_tree "$root/lh_00012_file.md"; state 12 closed
ln -s "$case_root/missing" "$root/lh_13_broken-link"
mkdir -p "$root/misc/lh-14-nested" "$root/lh-15"
run_cleanup --delete
expect_status 0
contains 'eligible=4 deleted=4'
for name in lh-1-old longhorn_7-file.md lh-8-nested-link lh_00012_file.md; do absent "$root/$name"; done
for name in lh-2-open lh-3-fresh-descendant lh_4_fresh-directory lh-5-future longhorn_6_pull-request lh-9-top-link community-10-unrelated lh-11-recent-root lh_13_broken-link misc/lh-14-nested lh-15; do exists "$root/$name"; done
exists "$case_root/outside/recent-file"
[[ ! -f $TEST_CONTROL/calls-9 && ! -f $TEST_CONTROL/calls-10 ]] || fail 'Looked up excluded entries'
pass 'deletion requires closed and recursively inactive; files, leading zeros, and symlinks are handled'

new_case
ticket lh-1-forty-five-days 1
"$REAL_FIND" "$root/lh-1-forty-five-days" -exec touch -h --date='45 days ago' -- {} +
run_cleanup; expect_status 0; contains 'eligible=0'
run_cleanup --older-than '30 days'; expect_status 0; contains 'eligible=1'
run_cleanup --older-than '8 weeks'; expect_status 0; contains 'eligible=0'
run_cleanup --older-than '1 year'; expect_status 0; contains 'eligible=0'
pass 'custom days/weeks/years override the 90-day default'

new_case
export TEST_NOW='2026-06-15T12:00:00Z'
cutoff=$("$REAL_DATE" -u --date="$TEST_NOW 90 days ago" +%s)
for number in 1 2 3; do ticket "lh-$number-boundary" "$number"; done
"$REAL_FIND" "$root/lh-1-boundary" -exec touch -h --date="@$((cutoff - 1))" -- {} +
"$REAL_FIND" "$root/lh-2-boundary" -exec touch -h --date="@$cutoff" -- {} +
"$REAL_FIND" "$root/lh-3-boundary" -exec touch -h --date="@$cutoff.5" -- {} +
run_cleanup --delete
expect_status 0
contains 'cutoff=2026-03-17T12:00:00Z'
contains 'eligible=1 deleted=1'
absent "$root/lh-1-boundary"; exists "$root/lh-2-boundary"; exists "$root/lh-3-boundary"
pass '90-day cutoff is strict, including fractional-second timestamps'

new_case
for number in 1 2 3; do ticket "lh-$number-lookup" "$number"; done
state 1 ERROR
state 2 unexpected
run_cleanup --delete
expect_status 1
contains 'errors=2'
exists "$root/lh-1-lookup"; exists "$root/lh-2-lookup"; absent "$root/lh-3-lookup"
pass 'failed and malformed GitHub lookups retain affected entries and return failure'

new_case
for number in 1 2 3; do ticket "lh-$number-recheck" "$number"; done
printf 'open\n' > "$TEST_CONTROL/next-1"
printf 'ERROR\n' > "$TEST_CONTROL/next-2"
printf '%s\n' "$root/lh-3-recheck/logs/extracted/.hidden-log" > "$TEST_CONTROL/touch-3"
run_cleanup --delete
expect_status 1
contains 'GitHub state changed to open'
contains 'GitHub recheck failed'
contains 'local tree became active during cleanup'
contains 'deleted=0'
for number in 1 2 3; do exists "$root/lh-$number-recheck"; done
pass 'fresh GitHub and local checks retain reopened, unavailable, and newly active tickets'

new_case
ticket lh-1-first-copy 1
ticket longhorn_1_second-copy 1
run_cleanup --delete
expect_status 0
contains 'deleted=2'
read -r calls < "$TEST_CONTROL/calls-1"
[[ $calls == 3 ]] || fail 'Expected one cached discovery lookup plus one fresh lookup per deletion'
pass 'duplicate issue numbers cache discovery but recheck every deletion'

new_case
ticket lh-1-scan-error 1
ticket lh-2-device-error 2
export TEST_FIND_FAIL=$root/lh-1-scan-error TEST_OTHER_DEVICE=$root/lh-2-device-error
run_cleanup --delete
expect_status 1
contains 'errors=2'
exists "$root/lh-1-scan-error"; exists "$root/lh-2-device-error"
pass 'partial scans and different-device subtrees fail closed'

new_case
name=$'longhorn-1-space and\nnewline;$(false)'
ticket "$name" 1
run_cleanup --delete
expect_status 0
contains 'deleted=1'
absent "$root/$name"
pass 'whitespace, newlines, and shell metacharacters remain literal path data'

new_case
ticket lh-1-retain 1
for age in '0 days' '-2 months' 'tomorrow' '2' '1 hour' '999999999999999999999 years'; do
    run_cleanup --older-than "$age" --delete; expect_status 2; exists "$root/lh-1-retain"
done
run_cleanup --dry-run --delete; expect_status 2
run_cleanup --delete --dry-run; expect_status 2
run_cleanup --older-than; expect_status 2
run_cleanup --ticket-root; expect_status 2
run_cleanup --unknown; expect_status 2
mkdir -p "$case_root/not-ticket"
run_cleanup --ticket-root "$case_root/not-ticket" --delete; expect_status 3
ln -s "$root" "$case_root/ticket-link"
run_cleanup --ticket-root "$case_root/ticket-link/" --delete; expect_status 3
exists "$root/lh-1-retain"
[[ ! -f $TEST_CONTROL/requests ]] || fail 'Invalid invocation contacted GitHub'
pass 'invalid ages, missing arguments, conflicting modes, and unsafe roots cannot delete'

new_case
mkdir -p "$case_root/agent-skills"
printf '# Fixture workspace\n' > "$case_root/AGENTS.md"
ticket lh-1-default-root 1
if output=$(cd "$root/lh-1-default-root" && bash "$SCRIPT" 2>&1); then rc=0; else rc=$?; fi
expect_status 0
contains 'eligible=1 deleted=0'
exists "$root/lh-1-default-root"
pass 'workspace discovery works from inside a ticket without using the real workspace'

# The script writes paths with printf %q.
quoted() { printf '%q' "$1"; }
new_case
decisions=$case_root/docs/decisions
mkdir -p "$decisions/.jj"
newline_name=$'lh-8-new\nline'
ticket lh-1-linked 1
ticket lh-2-unlinked 2
ticket lh-3-two-links 3
ticket lh-4-prefix 4
ticket lh-5-jj-only 5
ticket lh-6-period 6
ticket lh-7-other-path 7
ticket "$newline_name" 8
ticket lh-9-emphasis 9
ticket lh-10-main 10
ticket lh-11-plus 11
printf 'Evidence: ticket/lh-1-linked/report.md\n' > "$decisions/LH-001.md"
printf -- '- [evidence](ticket/lh-3-two-links)\n' > "$decisions/LH-002.md"
printf 'See ticket/lh-3-two-links/ and ticket/lh-4-prefix-longer/.\n' > "$decisions/INDEX.md"
printf 'ticket/lh-5-jj-only/\n' > "$decisions/.jj/store"
printf 'See ticket/lh-6-period.\nnoticket/lh-7-other-path/\nticket/%s/\n' "$newline_name" > "$decisions/LH-003.md"
printf 'See _ticket/lh-9-emphasis_ and ticket/lh-10-main+copy/ and other+ticket/lh-11-plus/\n' > "$decisions/LH-004.md"
keep_1="KEEP issue=1 path=$(quoted "$root/lh-1-linked") linked from docs/decisions (LH-001.md); delete by hand"
keep_3="KEEP issue=3 path=$(quoted "$root/lh-3-two-links") linked from docs/decisions (INDEX.md LH-002.md); delete by hand"
keep_6="KEEP issue=6 path=$(quoted "$root/lh-6-period") linked from docs/decisions (LH-003.md); delete by hand"
run_cleanup --dry-run
expect_status 0
contains "$keep_1"; contains "$keep_3"; contains "$keep_6"
contains "WOULD_DELETE issue=2 path=$(quoted "$root/lh-2-unlinked")"
contains 'eligible=6 deleted=0 retained=5'
run_cleanup --delete
expect_status 0
contains "$keep_1"; contains "$keep_3"; contains "$keep_6"
contains 'eligible=6 deleted=6 retained=5'
for name in lh-1-linked lh-3-two-links lh-6-period "$newline_name" lh-9-emphasis; do exists "$root/$name"; done
for name in lh-2-unlinked lh-4-prefix lh-5-jj-only lh-7-other-path lh-10-main lh-11-plus; do absent "$root/$name"; done
for number in 1 3 6 8 9; do
    [[ ! -f $TEST_CONTROL/calls-$number ]] || fail "Looked up linked entry $number"
done
pass 'folders that docs/decisions links to are kept in dry-run and delete; unlinked folders are deleted'

new_case
mkdir -p "$case_root/docs/decisions" "$case_root/bin"
ticket lh-1-link-during-run 1
ticket lh-2-no-link 2
# Add a link after discovery: the fresh GitHub lookup before deletion writes it.
cat > "$case_root/bin/gh" <<'FAKE_GH_LINK'
#!/usr/bin/env bash
set -euo pipefail
"$SHARED_FAKE_GH" "$@"
if [[ $(< "$TEST_CONTROL/calls-1") == 2 ]]; then
    printf 'ticket/lh-1-link-during-run/\n' > "$LINK_FILE"
fi
FAKE_GH_LINK
chmod +x "$case_root/bin/gh"
SHARED_FAKE_GH=$TEMP/bin/gh LINK_FILE=$case_root/docs/decisions/LH-009.md \
    PATH="$case_root/bin:$PATH" run_cleanup --delete
expect_status 0
contains "KEEP issue=1 path=$(quoted "$root/lh-1-link-during-run") linked from docs/decisions (LH-009.md)"
contains 'deleted=1'
exists "$root/lh-1-link-during-run"; absent "$root/lh-2-no-link"
pass 'precedent links are checked again immediately before each deletion'

failed_link_check() {
    run_cleanup --delete
    expect_status 1
    contains "$1"
    contains 'deleted=0 retained=2 errors=2'
    exists "$root/lh-1-check-failed"; exists "$root/lh-2-check-failed"
}
new_case
mkdir -p "$case_root/docs"
printf 'not a directory\n' > "$case_root/docs/decisions"
ticket lh-1-check-failed 1; ticket lh-2-check-failed 2
failed_link_check "cannot check precedent links: $(quoted "$case_root/docs/decisions") is not a readable directory; retained"
if ((EUID != 0)); then
    new_case
    mkdir -p "$case_root/docs/decisions"
    printf 'ticket/lh-1-check-failed/\n' > "$case_root/docs/decisions/LH-001.md"
    ticket lh-1-check-failed 1; ticket lh-2-check-failed 2
    chmod 000 "$case_root/docs"
    failed_link_check "cannot check precedent links: cannot search $(quoted "$case_root/docs"); retained"
    chmod 755 "$case_root/docs"
fi
new_case
mkdir -p "$case_root/docs/decisions" "$case_root/bin"
printf 'ticket/lh-1-check-failed/\n' > "$case_root/docs/decisions/LH-001.md"
ticket lh-1-check-failed 1; ticket lh-2-check-failed 2
REAL_AWK=$(command -v awk)
printf '#!/usr/bin/env bash\n[[ -z ${TARGET:-} ]] || exit 2\nexec %q "$@"\n' "$REAL_AWK" > "$case_root/bin/awk"
chmod +x "$case_root/bin/awk"
PATH="$case_root/bin:$PATH" failed_link_check "cannot check precedent links: cannot read $(quoted "$case_root/docs/decisions/LH-001.md"); retained"
rm -- "$case_root/bin/awk"
REAL_SORT=$(command -v sort)
printf '#!/usr/bin/env bash\n%q "$@"\nexit 2\n' "$REAL_SORT" > "$case_root/bin/sort"
chmod +x "$case_root/bin/sort"
PATH="$case_root/bin:$PATH" failed_link_check "cannot check precedent links: cannot list the files in $(quoted "$case_root/docs/decisions"); retained"
rm -- "$case_root/bin/sort"
new_case
mkdir -p "$case_root/bin"
ticket lh-1-check-failed 1; ticket lh-2-check-failed 2
# A lookup that fails for a reason other than "No such file or directory" (for
# example, a path that is too long) does not confirm that docs/ is absent.
REAL_STAT=$(command -v stat)
printf '#!/usr/bin/env bash\nif [[ ${!#} == */docs ]]; then\n    printf "stat: File name too long\\n" >&2\n    exit 1\nfi\nexec %q "$@"\n' "$REAL_STAT" > "$case_root/bin/stat"
chmod +x "$case_root/bin/stat"
PATH="$case_root/bin:$PATH" failed_link_check "cannot check precedent links: cannot search $(quoted "$case_root/docs"); retained"
pass 'a failed check of docs/decisions retains each entry and reports what failed'

# Decision work of the decision workflow: write a file of a ticket entry and
# make the tree old again.
ticket_file() {
    mkdir -p -- "$(dirname -- "$root/$1")"
    printf '%b' "$2" > "$root/$1"
    old_tree "$root/${1%%/*}"
}
packet_text() { printf '## Decision: Keep the demo? [packet:%s]\\n\\n- Kind: packet\\n- Packet: %s\\n%s' "$1" "$1" "${2:-}"; }
new_case
for number in $(seq 1 14); do ticket "lh-$number-packet" "$number"; done
ticket_file lh-1-packet/issues/01-demo.md '# 01: Demo\n\nStatus: needs-decision\nPacket: lh-20261223-aaaa\nPrevious status: ready-for-agent\n\n## What to build\n'
ticket_file lh-2-packet/description.md '# Demo\n\n**Status:** needs-decision\n'
ticket_file lh-3-packet/packets/lh-20261223-bbbb.md "$(packet_text lh-20261223-bbbb)"
ticket_file lh-4-packet/packets/lh-20261223-cccc.md '# Notice: demo\n\n- Kind: notice\n- Packet: lh-20261223-cccc\n- Severity: S1\n'
ticket_file lh-5-packet/issues/01-demo.md '# 01: Demo\n\nStatus: done\n'
ticket_file lh-5-packet/packets/lh-20261223-dddd.md "$(packet_text lh-20261223-dddd '\n## Decision\n\n- Choice: 0\n')"
ticket_file lh-6-packet/packets/lh-20261223-eeee.md "$(packet_text lh-20261223-eeee '\n```markdown\n## Decision\n```\n')"
ticket_file lh-7-packet/issues/01-demo.md '# 01: Demo\n\nStatus: done\n\n## Comments\n\nStatus: needs-decision\n'
ticket_file lh-8-packet/notes.md 'Status: needs-decision\n'
ticket_file lh-8-packet/packets/draft.txt 'no decision\n'
mkdir -p "$case_root/outside"
printf '%b' "$(packet_text lh-20261223-ffff)" > "$case_root/outside/lh-20261223-ffff.md"
ln -s ../../outside "$root/lh-9-packet/packets"
old_tree "$root/lh-9-packet"
ticket_file lh-10-packet/issues/01-demo.md 'Status: needs-decision\nPacket: lh-20261223-gggg\n'
ticket_file lh-10-packet/packets/lh-20261223-gggg.md "$(packet_text lh-20261223-gggg)"
ticket_file lh-11-packet/issues/02-demo.md '**Status**: `needs-decision`\n'
mkdir -p "$root/lh-12-packet/packets"
ln -s ../../../outside/lh-20261223-ffff.md "$root/lh-12-packet/packets/lh-20261223-kkkk.md"
old_tree "$root/lh-12-packet"
ticket_file lh-13-packet/packets/lh-20261223-mmmm.md "$(packet_text lh-20261223-mmmm '\n```text\n- Kind: notice\n```\n')"
ticket_file lh-14-packet/packets/lh-20261223-nnnn.md '# Notice: demo\n\n- Kind: Notice\n'
keep() { printf 'KEEP issue=%s path=%s decision work waits (%s); delete by hand' "$1" "$(quoted "$root/lh-$1-packet")" "$2"; }
check_packet_keeps() {
    contains "$(keep 1 'Status needs-decision: issues/01-demo.md')"
    contains "$(keep 2 'Status needs-decision: description.md')"
    contains "$(keep 3 'no Decision section: packets/lh-20261223-bbbb.md')"
    contains "$(keep 4 'S1 notice: packets/lh-20261223-cccc.md')"
    contains "$(keep 6 'no Decision section: packets/lh-20261223-eeee.md')"
    contains "$(keep 9 'symlink not followed: packets')"
    contains "$(keep 10 'Status needs-decision: issues/01-demo.md; no Decision section: packets/lh-20261223-gggg.md')"
    contains "$(keep 11 'Status needs-decision: issues/02-demo.md')"
    contains "$(keep 12 'symlink not followed: packets/lh-20261223-kkkk.md')"
    contains "$(keep 13 'no Decision section: packets/lh-20261223-mmmm.md')"
    contains "$(keep 14 'S1 notice: packets/lh-20261223-nnnn.md')"
}
run_cleanup --dry-run
expect_status 0
check_packet_keeps
contains "WOULD_DELETE issue=5 path=$(quoted "$root/lh-5-packet")"
contains 'eligible=3 deleted=0 retained=11'
run_cleanup --delete
expect_status 0
check_packet_keeps
contains 'eligible=3 deleted=3 retained=11'
for number in 1 2 3 4 6 9 10 11 12 13 14; do
    exists "$root/lh-$number-packet"
    [[ ! -f $TEST_CONTROL/calls-$number ]] || fail "Looked up waiting entry $number"
done
for number in 5 7 8; do absent "$root/lh-$number-packet"; done
exists "$case_root/outside/lh-20261223-ffff.md"
pass 'entries with decision work that waits are kept in dry-run and delete; answered entries are deleted'

new_case
mkdir -p "$case_root/bin"
ticket lh-1-packet-during-run 1
ticket lh-2-no-packet 2
# Write a packet after discovery: the fresh GitHub lookup before deletion writes
# it and makes the tree old again, so that only the packet check can keep it.
cat > "$case_root/bin/gh" <<'FAKE_GH_PACKET'
#!/usr/bin/env bash
set -euo pipefail
"$SHARED_FAKE_GH" "$@"
if [[ $(< "$TEST_CONTROL/calls-1") == 2 ]]; then
    mkdir -p "$PACKET_DIR"
    printf '## Decision: Demo [packet:lh-20261223-hhhh]\n' > "$PACKET_DIR/lh-20261223-hhhh.md"
    find "${PACKET_DIR%/*}" -exec touch -h --date='2000-01-01 UTC' -- {} +
fi
FAKE_GH_PACKET
chmod +x "$case_root/bin/gh"
SHARED_FAKE_GH=$TEMP/bin/gh PACKET_DIR=$root/lh-1-packet-during-run/packets \
    PATH="$case_root/bin:$PATH" run_cleanup --delete
expect_status 0
contains "KEEP issue=1 path=$(quoted "$root/lh-1-packet-during-run") decision work waits (no Decision section: packets/lh-20261223-hhhh.md)"
contains 'deleted=1'
exists "$root/lh-1-packet-during-run"; absent "$root/lh-2-no-packet"
pass 'decision work is checked again immediately before each deletion'

failed_packet_check() {
    run_cleanup --delete
    expect_status 1
    contains "ERROR issue=1 path=$(quoted "$root/lh-1-packet-check") cannot check the decision state: $1; retained"
    contains 'deleted=1 retained=1 errors=1'
    exists "$root/lh-1-packet-check"; absent "$root/lh-2-no-packet"
}
new_case
mkdir -p "$case_root/bin"
ticket lh-1-packet-check 1; ticket lh-2-no-packet 2
ticket_file lh-1-packet-check/packets/lh-20261223-iiii.md "$(packet_text lh-20261223-iiii '\n## Decision\n')"
REAL_AWK=$(command -v awk)
printf '#!/usr/bin/env bash\n[[ $1 != *Decision* ]] || exit 2\nexec %q "$@"\n' "$REAL_AWK" > "$case_root/bin/awk"
chmod +x "$case_root/bin/awk"
PATH="$case_root/bin:$PATH" failed_packet_check "cannot read $(quoted "$root/lh-1-packet-check/packets/lh-20261223-iiii.md")"
if ((EUID != 0)); then
    new_case
    ticket lh-1-packet-check 1; ticket lh-2-no-packet 2
    ticket_file lh-1-packet-check/packets/lh-20261223-jjjj.md "$(packet_text lh-20261223-jjjj)"
    locked=$root/lh-1-packet-check/packets
    # Restore the mode also when a check fails, so that the EXIT trap can remove it.
    trap 'chmod 755 -- "$locked"; rm -rf -- "$TEMP"' EXIT
    chmod 000 "$locked"
    failed_packet_check "cannot read $(quoted "$locked")"
    chmod 755 "$locked"
    trap 'rm -rf -- "$TEMP"' EXIT
fi
new_case
ticket lh-1-packet-check 1; ticket lh-2-no-packet 2
mkdir -p "$root/lh-1-packet-check/packets"
mkfifo "$root/lh-1-packet-check/packets/lh-20261223-pppp.md"
old_tree "$root/lh-1-packet-check"
failed_packet_check "not a regular file: $(quoted "$root/lh-1-packet-check/packets/lh-20261223-pppp.md")"
pass 'a failed check of the decision state retains the entry and reports what failed'
printf 'All %d test groups passed (offline; temporary fixtures only).\n' "$checks"
