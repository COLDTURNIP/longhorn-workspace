#!/usr/bin/env bash
# Offline tests for scripts/engine-integration-test.sh. Fake incus and docker
# on PATH answer the read-only checks and record every call, so no VM, image,
# or build is touched. Covers the refusals and the dry-run plan.
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../engine-integration-test.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
mkdir -p "$TEMP/bin"
export FAKE_LOG="$TEMP/calls.log"

cat >"$TEMP/bin/incus" <<'FAKE_INCUS'
#!/usr/bin/env bash
set -euo pipefail
printf 'incus %s\n' "$*" >>"$FAKE_LOG"
case "$1" in
  list)
    [ -z "${FAKE_VM_STATE:-}" ] || printf 'lh-incus-server,%s\nlh-incus-worker2,RUNNING\n' "$FAKE_VM_STATE"
    exit 0 ;;
  exec)
    shift 3
    case "$*" in
      true) exit 0 ;;
      "sh -c command -v iscsiadm") exit 0 ;;
      "sh -c command -v docker") [ "${FAKE_VM_DOCKER:-no}" = yes ] ;;
      "docker ps --quiet --filter name=^engine-integration-test-") exit 0 ;;
      "sh -c for d in"*) echo "/dev/longhorn /etc/iscsi/nodes " ;;
      *) echo "fake incus: unexpected exec: $*" >&2; exit 99 ;;
    esac ;;
  *) echo "fake incus: unexpected command: $*" >&2; exit 99 ;;
esac
FAKE_INCUS

cat >"$TEMP/bin/docker" <<'FAKE_DOCKER'
#!/usr/bin/env bash
set -euo pipefail
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
[ "$*" = "buildx version" ] || { echo "fake docker: unexpected: $*" >&2; exit 99; }
FAKE_DOCKER
chmod +x "$TEMP/bin/incus" "$TEMP/bin/docker"
export PATH="$TEMP/bin:$PATH"

# A plain longhorn-engine export: just the files the script requires.
CHECKOUT="$TEMP/engine export"
mkdir -p "$CHECKOUT/scripts" "$CHECKOUT/integration"
touch "$CHECKOUT/Makefile" "$CHECKOUT/Dockerfile" "$CHECKOUT/scripts/integration-test" \
  "$CHECKOUT/integration/tox.ini"

FAILURES=0
check() {
  local name=$1; shift
  if "$@"; then printf 'ok   %s\n' "$name"; else printf 'FAIL %s\n' "$name"; FAILURES=$((FAILURES + 1)); fi
}
has() { grep -q -F -- "$2" "$1"; }
lacks() { ! grep -q -F -- "$2" "$1"; }
rc_is() { [ "$(cat "$TEMP/rc")" = "$1" ]; }

run() {
  local rc=0
  : >"$FAKE_LOG"
  "$SCRIPT" "$@" >"$TEMP/out" 2>"$TEMP/err" || rc=$?
  printf '%s' "$rc" >"$TEMP/rc"
}

run --bogus
check "unknown option exits 125" rc_is 125

run "$TEMP/missing"
check "missing checkout exits 125" rc_is 125

FAKE_VM_STATE='' run -n "$CHECKOUT"
check "cluster down exits 125" rc_is 125
check "cluster down names the skill" has "$TEMP/err" "skill://incus-test-cluster"
check "cluster down runs nothing in a VM" lacks "$FAKE_LOG" "incus exec"

FAKE_VM_STATE=STOPPED run -n "$CHECKOUT"
check "stopped VM exits 125" rc_is 125
check "stopped VM is reported" has "$TEMP/err" "lh-incus-server is STOPPED, not RUNNING"

FAKE_VM_STATE=RUNNING run -n "$CHECKOUT" -- -e py3 -- -k "test a"
check "dry-run exits 0" rc_is 0
check "dry-run sees a plain export" has "$TEMP/err" "(plain), VM lh-incus-server"
check "dry-run plans the docker.io install" has "$TEMP/err" "install docker.io in lh-incus-server"
check "dry-run keeps the test arguments quoted" has "$TEMP/err" "./scripts/integration-test -e py3 -- -k test\\ a"
check "dry-run plans the image removal" has "$TEMP/err" "clean up lh-incus-server: container, image,"
check "dry-run lists the directories it may remove" has "$TEMP/err" "empty new directories: /dev/longhorn /etc/iscsi/nodes"
check "dry-run runs no build" lacks "$FAKE_LOG" "docker buildx build"
check "dry-run writes nothing to stdout" test ! -s "$TEMP/out"

FAKE_VM_STATE=RUNNING FAKE_VM_DOCKER=yes run --dry-run --vm worker2 --keep-image "$CHECKOUT"
check "short VM name is expanded" has "$TEMP/err" "VM lh-incus-worker2"
check "docker present: no install planned" lacks "$TEMP/err" "install docker.io"
check "docker present: active runs are checked" has "$FAKE_LOG" "docker ps --quiet"
check "--keep-image keeps the image" has "$TEMP/err" "container, keep image,"

if [ "$FAILURES" -ne 0 ]; then
  printf '%s test(s) failed\n' "$FAILURES"
  exit 1
fi
printf 'all tests passed\n'
