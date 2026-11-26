#!/usr/bin/env bash
# Run the longhorn-engine integration tests (make integration-test) for a local
# checkout inside a VM of the Incus test cluster, which has the iscsiadm and
# iscsid that the development host lacks.

set -euo pipefail

resolve_script_dir() {
  local source_path=${BASH_SOURCE[0]} source_dir target
  while [ -h "$source_path" ]; do
    source_dir=$(CDPATH='' cd -- "$(dirname -- "$source_path")" && pwd -P)
    target=$(readlink "$source_path")
    case "$target" in
      /*) source_path=$target ;;
      *) source_path="$source_dir/$target" ;;
    esac
  done
  CDPATH='' cd -- "$(dirname -- "$source_path")" && pwd -P
}

SCRIPT_DIR=$(resolve_script_dir)
SCRIPT_NAME=engine-integration-test.sh
DRY_RUN=false
# shellcheck source-path=SCRIPTDIR source=lib/defensive_prelude.sh
source "$SCRIPT_DIR/lib/defensive_prelude.sh"

# Messages go to stderr; stdout carries only the test output.
info() { log_line INFO "$1" >&2; }
warn() { log_line WARN "$1" >&2; }
# Any failure before the tests start. Distinct from pytest and tox statuses.
EXIT_NOT_RUN=125
not_run() { error "$1"; exit "$EXIT_NOT_RUN"; }
usage_error() { error "$1"; echo "Run '$SCRIPT_NAME --help' for usage." >&2; exit "$EXIT_NOT_RUN"; }

DEFAULT_VM=lh-incus-server
IMAGE_REPO=longhorn-engine-integration-test
CONTAINER_PREFIX=engine-integration-test-
LOG_DIR=/tmp/engine-integration-test-logs
# Paths and options of the docker run in the integration-test Makefile target.
ENGINE_SRC=/go/src/github.com/longhorn/longhorn-engine
# Names the integration suite gives to what it creates on the machine.
ISCSI_TARGET_RE=':test-[0-9a-f]{8}-'
DEV_LONGHORN_GLOB='test-????????-*'
TMP_MOUNT_GLOBS='/tmp/mnt-test-????????-* /tmp/test-????????-*'
LOOP_BACKING_RE='/secure-erase-loop-'
# Directories a run creates in the VM; the cleanup removes them when empty.
CREATED_DIRS='/dev/longhorn /etc/iscsi/nodes /etc/iscsi/send_targets'

usage() {
  cat <<USAGE
Usage: $SCRIPT_NAME [--vm <name>] [--keep-image] [--dry-run] [<checkout>] [-- <tox args>]

Run 'make integration-test' of longhorn-engine for a checkout inside a VM of
the Incus test cluster (skill://incus-test-cluster), for hosts without
iscsiadm. The test image is built on the host from the checkout as it is on
disk (committed and uncommitted files, without ignored files such as bin/),
streamed into the VM with docker save | docker load, and run there with the
Makefile's docker run options.

Arguments:
  <checkout>         longhorn-engine directory: repo/longhorn-engine (default),
                     a worktree set member, or a plain export without .git
  -- <tox args>      passed to scripts/integration-test, which passes them to
                     tox; tox.ini adds --exitfirst after the pytest arguments,
                     so run every test with
                     -- -x 'testenv.commands=py.test core data instance --durations=20'

Options:
  --vm <name>        VM to run in: server, worker1..3, or lh-incus-<name>
                     (default: $DEFAULT_VM, the node without Longhorn pods, so
                     the tests' iSCSI sessions and devices meet no volume or
                     instance manager)
  --keep-image       keep the loaded test image in the VM for the next run
  -n, --dry-run      run the read-only checks and print the plan
  -h, --help         show this help

The VM gets docker.io from the Ubuntu archive when it has no docker; it stays
installed. After the run, also on failure or interrupt, the script removes
from the VM: the test container; the image (unless --keep-image); iSCSI
sessions and node records of targets named *:test-<8 hex>-* and the
container's sendtargets record; loop devices backed by */secure-erase-loop-*;
/dev/longhorn/test-<8 hex>-* nodes; empty mount points named
/tmp/mnt-test-<8 hex>-* or /tmp/test-<8 hex>-*; and the directories among
$CREATED_DIRS
that it created, when empty. On the host it leaves the image
$IMAGE_REPO:<checkout path>, its build cache, and the log under
$LOG_DIR/.

Exit status: the test command's status (0 when every test passed; tox gives
255 when one of several environments fails, pytest's status with -e py3);
$EXIT_NOT_RUN when the tests could not run (usage, cluster not up, build,
transfer); 130 when interrupted.
USAGE
}

VM=$DEFAULT_VM
KEEP_IMAGE=false
CHECKOUT=
TEST_ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --vm)
      [ "$#" -ge 2 ] || usage_error "--vm needs a value"
      VM=$2
      shift
      ;;
    --keep-image) KEEP_IMAGE=true ;;
    -n|--dry-run) DRY_RUN=true ;;
    -h|--help) usage; exit "$EXIT_OK" ;;
    --)
      shift
      TEST_ARGS=("$@")
      break
      ;;
    -*) usage_error "unknown option: $1" ;;
    *)
      [ -z "$CHECKOUT" ] || usage_error "only one checkout path is accepted"
      CHECKOUT=$1
      ;;
  esac
  shift
done

case "$VM" in
  lh-incus-*) ;;
  *) VM=lh-incus-$VM ;;
esac

find_workspace_root() {
  local dir=$SCRIPT_DIR
  while [ ! -f "$dir/AGENTS.md" ] || [ ! -d "$dir/agent-skills" ] || [ ! -d "$dir/repo" ]; do
    [ "$(dirname "$dir")" != "$dir" ] || return 1
    dir=$(dirname "$dir")
  done
  printf '%s\n' "$dir"
}
WORKSPACE_ROOT=$(find_workspace_root) || not_run "Longhorn workspace root not found above $SCRIPT_DIR"

CHECKOUT=${CHECKOUT:-$WORKSPACE_ROOT/repo/longhorn-engine}
[ -d "$CHECKOUT" ] || usage_error "checkout not found: $CHECKOUT"
CHECKOUT=$(CDPATH='' cd -- "$CHECKOUT" && pwd -P)
for f in Makefile Dockerfile scripts/integration-test integration/tox.ini; do
  [ -f "$CHECKOUT/$f" ] || usage_error "not a longhorn-engine checkout (no $f): $CHECKOUT"
done

# Image tag and log name from the checkout path, e.g. repo-longhorn-engine.
case "$CHECKOUT" in
  "$WORKSPACE_ROOT"/*) CHECKOUT_LABEL=${CHECKOUT#"$WORKSPACE_ROOT"/} ;;
  *) CHECKOUT_LABEL=${CHECKOUT#/} ;;
esac
TAG=$(printf '%s' "$CHECKOUT_LABEL" | LC_ALL=C tr '[:upper:]' '[:lower:]' |
  LC_ALL=C sed -E 's/[^a-z0-9._-]+/-/g; s/^[.-]+//' | cut -c1-120)
IMAGE=$IMAGE_REPO:$TAG
CONTAINER=$CONTAINER_PREFIX$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
RUN_ID=$(date +%Y%m%d-%H%M%S)-$TAG
LOG=$LOG_DIR/$RUN_ID.log

# Raw incus commands target the lab project also outside the workspace env.
export INCUS_PROJECT=${INCUS_PROJECT:-lh-incus}
vm_exec() { incus exec "local:$VM" -- "$@"; }
quote_cmd() { printf '%q ' "$@"; }

if git -C "$CHECKOUT" rev-parse --is-inside-work-tree >/dev/null 2>&1 &&
  [ "$(git -C "$CHECKOUT" rev-parse --show-toplevel)" = "$CHECKOUT" ]; then
  CHECKOUT_KIND=git
else
  CHECKOUT_KIND=plain
fi

# ---------------------------------------------------------------------------
# Read-only checks

for tool in docker incus git tar; do
  command -v "$tool" >/dev/null 2>&1 || not_run "$tool not found on the host"
done
docker buildx version >/dev/null 2>&1 || not_run "docker buildx is not available on the host"

cluster_down() {
  not_run "$1. Bring the Incus test cluster up first; see skill://incus-test-cluster (cd tool/incus && mise run up)."
}
vm_state=$(incus list local: --format csv --columns ns 2>/dev/null | awk -F, -v vm="$VM" '$1 == vm {print $2}') ||
  cluster_down "cannot list Incus instances in project $INCUS_PROJECT"
[ -n "$vm_state" ] || cluster_down "VM $VM does not exist in Incus project $INCUS_PROJECT"
[ "$vm_state" = RUNNING ] || cluster_down "VM $VM is $vm_state, not RUNNING"
vm_exec true </dev/null 2>/dev/null || cluster_down "the Incus guest agent of $VM does not answer"
vm_exec sh -c 'command -v iscsiadm' </dev/null >/dev/null 2>&1 ||
  cluster_down "VM $VM has no iscsiadm; it is not provisioned as a cluster node"

VM_HAS_DOCKER=false
if vm_exec sh -c 'command -v docker' </dev/null >/dev/null 2>&1; then
  VM_HAS_DOCKER=true
  active=$(vm_exec docker ps --quiet --filter "name=^$CONTAINER_PREFIX" </dev/null 2>/dev/null || true)
  [ -z "$active" ] ||
    not_run "another $SCRIPT_NAME run is active in $VM (container $active); its cleanup and this run's would collide"
fi
# shellcheck disable=SC2016
ABSENT_DIRS=$(vm_exec sh -c 'for d in "$@"; do [ -e "$d" ] || printf "%s " "$d"; done' sh $CREATED_DIRS </dev/null)

# ---------------------------------------------------------------------------
# Plan

# shellcheck disable=SC2054 # commas belong to the --mount value
DOCKER_RUN=(docker run --name "$CONTAINER" --privileged
  --tmpfs "$ENGINE_SRC/integration/.venv:exec"
  --tmpfs "$ENGINE_SRC/integration/.tox:exec"
  -v /dev:/host/dev -v /proc:/host/proc
  --mount type=bind,source=/tmp,destination=/host/tmp,bind-propagation=rslave
  "$IMAGE" ./scripts/integration-test "${TEST_ARGS[@]}")

if [ "$DRY_RUN" = true ]; then
  plan() { info "[DRY-RUN] $1"; }
  plan "checkout $CHECKOUT ($CHECKOUT_KIND), VM $VM, image $IMAGE, log $LOG"
  if [ "$CHECKOUT_KIND" = git ]; then
    plan "copy tracked and untracked, not ignored files of the checkout to a /tmp build context, with a one-commit .git at HEAD $(git -C "$CHECKOUT" rev-parse --short HEAD)"
  else
    plan "copy the directory to a /tmp build context, commit it as one snapshot in a new .git, and drop files its .gitignore ignores"
  fi
  plan "docker buildx build --target build-artifacts --output type=local,dest=<context> (bin/longhorn from the context)"
  plan "docker buildx build --load --target base -t $IMAGE <context>"
  if [ "$VM_HAS_DOCKER" = false ]; then
    plan "install docker.io in $VM: apt-get update && apt-get install --no-install-recommends docker.io"
  fi
  plan "docker save $IMAGE | incus exec local:$VM -- docker load"
  plan "incus exec local:$VM -- $(quote_cmd "${DOCKER_RUN[@]}")"
  plan "clean up $VM: container, $([ "$KEEP_IMAGE" = true ] && echo "keep image" || echo "image"), iSCSI targets matching $ISCSI_TARGET_RE and the container's discovery record, loop devices matching $LOOP_BACKING_RE, /dev/longhorn/$DEV_LONGHORN_GLOB, mount points $TMP_MOUNT_GLOBS, empty new directories: ${ABSENT_DIRS:-none}"
  plan "remove the /tmp build context; keep $IMAGE on the host and the log"
  exit "$EXIT_OK"
fi

# ---------------------------------------------------------------------------
# Cleanup, also on failure and interrupt

CONTEXT_DIR=
STARTED_VM_WORK=false

# Runs in the VM: arguments are container, image, keep-image, then the
# directories that did not exist before the run.
# shellcheck disable=SC2016
VM_CLEANUP='
container=$1 image=$2 keep_image=$3
shift 3
portal=
if command -v docker >/dev/null 2>&1; then
  portal=$(docker inspect --format "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}" "$container" 2>/dev/null || true)
  docker inspect --format "container {{.State.Status}}, exit code {{.State.ExitCode}}" "$container" 2>/dev/null || true
  docker rm --force --volumes "$container" >/dev/null 2>&1 || true
  if [ "$keep_image" != true ]; then
    docker image rm "$image" >/dev/null 2>&1 || true
  fi
fi
iscsiadm -m node 2>/dev/null | awk "{print \$2}" | grep -E -- "'"$ISCSI_TARGET_RE"'" | sort -u |
  while read -r target; do
    echo "iSCSI target left over: $target"
    iscsiadm -m node -T "$target" --logout >/dev/null 2>&1 || true
    iscsiadm -m node -T "$target" -o delete >/dev/null 2>&1 || true
  done
losetup --list --noheadings --output NAME,BACK-FILE 2>/dev/null | grep -E -- "'"$LOOP_BACKING_RE"'" |
  while read -r device backing; do
    echo "loop device left over: $device ($backing)"
    losetup --detach "$device" || true
  done
# The tests discover their targets at the container address. An exited
# container no longer reports its address, so also drop every sendtargets
# record inside the docker bridge subnet: only test containers live there.
bridge_prefix=
if command -v docker >/dev/null 2>&1; then
  bridge_subnet=$(docker network inspect bridge --format "{{range .IPAM.Config}}{{.Subnet}}{{end}}" 2>/dev/null || true)
  case "$bridge_subnet" in
    *.*.0.0/16) bridge_prefix="${bridge_subnet%.0.0/16}." ;;
  esac
fi
iscsiadm -m discoverydb 2>/dev/null | grep -F " via sendtargets" | cut -d" " -f1 | while read -r record; do
  address=${record%:*}
  if [ "$address" = "$portal" ] || { [ -n "$bridge_prefix" ] && [ "${address#"$bridge_prefix"}" != "$address" ]; }; then
    iscsiadm -m discoverydb -t sendtargets -p "$record" -o delete || true
  fi
done
# Mount points the tests create in the VM through /host/tmp and nsenter.
for dir in '"$TMP_MOUNT_GLOBS"'; do
  [ -d "$dir" ] || continue
  echo "mount point left over: $dir"
  if mountpoint -q "$dir"; then umount --lazy "$dir" || true; fi
  rmdir "$dir" 2>/dev/null || echo "$dir is not empty; left in place"
done
for node in /dev/longhorn/'"$DEV_LONGHORN_GLOB"'; do
  [ -e "$node" ] || continue
  echo "device node left over: $node"
  rm -f "$node"
done
for dir in "$@"; do
  if [ -d "$dir" ]; then
    rmdir "$dir" 2>/dev/null || echo "$dir is not empty; left in place"
  fi
done
'

# Long commands run in the background so that a signal interrupts the wait.
CHILD=
wait_for() {
  local status=0
  "$@" &
  CHILD=$!
  wait "$CHILD" || status=$?
  CHILD=
  return "$status"
}
kill_tree() {
  local child
  for child in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$child"; done
  kill "$1" 2>/dev/null || true
}

cleanup_done=false
cleanup() {
  [ "$cleanup_done" = false ] || return 0
  cleanup_done=true
  if [ -n "$CHILD" ]; then
    kill_tree "$CHILD"
  fi
  if [ "$STARTED_VM_WORK" = true ]; then
    info "Cleaning up $VM"
    # shellcheck disable=SC2086 # one argument per directory
    vm_exec bash -c "$VM_CLEANUP" vm-cleanup "$CONTAINER" "$IMAGE" "$KEEP_IMAGE" $ABSENT_DIRS \
      </dev/null 2>&1 | tee -a "$LOG" >&2 || warn "cleanup in $VM failed; see $LOG"
  fi
  if [ -n "$CONTEXT_DIR" ]; then
    rm -rf -- "$CONTEXT_DIR"
  fi
  info "Full log: $LOG"
}
on_signal() {
  trap - INT TERM
  warn "Interrupted"
  cleanup
  exit 130
}
trap cleanup EXIT
trap on_signal INT TERM

mkdir -p "$LOG_DIR"
: >"$LOG"

# step <description> <command...>: one line per step, output to the log.
step() {
  local description=$1 start status
  shift
  start=$SECONDS
  info "$description"
  printf '\n=== %s\n+ %s\n' "$description" "$(quote_cmd "$@")" >>"$LOG"
  status=0
  wait_for "$@" >>"$LOG" 2>&1 </dev/null || status=$?
  if [ "$status" -ne 0 ]; then
    tail -n 20 "$LOG" >&2
    not_run "$description failed with status $status"
  fi
  info "  done in $((SECONDS - start))s"
}

# ---------------------------------------------------------------------------
# Build on the host

CONTEXT_DIR=$(mktemp -d /tmp/engine-integration-test.XXXXXX)
SRC=$CONTEXT_DIR/src
mkdir -p "$SRC"

# The build context holds the checkout's files as they are on disk. Ignored
# files stay out: a stale bin/longhorn would otherwise replace the build in
# scripts/integration-test. The checkout is only read (no optional git locks).
# Each command checks its status: errexit does not apply under step's ||.
prepare_git_context() {
  local head branch fetched
  head=$(git -C "$CHECKOUT" rev-parse HEAD) || return
  branch=$(git -C "$CHECKOUT" rev-parse --abbrev-ref HEAD) || return
  git -C "$CHECKOUT" --no-optional-locks ls-files -z --cached --others --exclude-standard |
    (cd "$CHECKOUT" && while IFS= read -r -d '' path; do
      if [ -e "$path" ] || [ -L "$path" ]; then printf '%s\0' "$path"; fi
    done) |
    tar -C "$CHECKOUT" --null --no-recursion -T - -cf - | tar -C "$SRC" -xf - || return
  # scripts/version needs git: give it HEAD as the only commit and HEAD's
  # branch, with the index at HEAD so uncommitted changes show as dirty.
  git -C "$SRC" init -q || return
  git -C "$SRC" fetch -q --depth=1 --no-tags "file://$CHECKOUT" HEAD || return
  fetched=$(git -C "$SRC" rev-parse FETCH_HEAD) || return
  if [ "$fetched" != "$head" ]; then
    echo "fetched $fetched, but the checkout HEAD is $head"
    return 1
  fi
  if [ "$branch" = HEAD ]; then
    git -C "$SRC" update-ref --no-deref HEAD "$head" || return
  else
    git -C "$SRC" update-ref "refs/heads/$branch" "$head" &&
      git -C "$SRC" symbolic-ref HEAD "refs/heads/$branch" || return
  fi
  git -C "$SRC" reset -q
}

prepare_plain_context() {
  tar -C "$CHECKOUT" -cf - . | tar -C "$SRC" -xf - &&
    git -C "$SRC" init -q &&
    git -C "$SRC" add -A &&
    git -C "$SRC" -c user.name="$SCRIPT_NAME" -c user.email=noreply@localhost \
      commit -q -m "snapshot of $CHECKOUT" &&
    git -C "$SRC" clean -q -fdX
}

if [ "$CHECKOUT_KIND" = git ]; then
  step "Copy $CHECKOUT_LABEL as on disk to a build context" prepare_git_context
else
  step "Copy $CHECKOUT_LABEL to a build context (no .git: snapshot commit)" prepare_plain_context
fi
step "Build bin/longhorn from the checkout (docker buildx, target build-artifacts)" \
  docker buildx build --progress=plain --target build-artifacts \
  --output "type=local,dest=$SRC" -f "$SRC/Dockerfile" "$SRC"
step "Build test image $IMAGE (docker buildx, target base)" \
  docker buildx build --progress=plain --load --target base -t "$IMAGE" -f "$SRC/Dockerfile" "$SRC"
rm -rf -- "$CONTEXT_DIR"
CONTEXT_DIR=

# ---------------------------------------------------------------------------
# Run in the VM

STARTED_VM_WORK=true
if [ "$VM_HAS_DOCKER" = false ]; then
  info "Installing docker.io from the Ubuntu archive in $VM (it stays installed for later runs)"
  step "Install docker.io in $VM" vm_exec env DEBIAN_FRONTEND=noninteractive sh -c \
    'apt-get update -q && apt-get install -y -q --no-install-recommends docker.io'
fi
step "Start docker in $VM" vm_exec sh -c 'systemctl is-active --quiet docker || systemctl start docker'

transfer_image() {
  docker save "$IMAGE" | vm_exec docker load
}
step "Load $IMAGE into $VM (docker save | docker load)" transfer_image

run_tests() {
  if [ -t 1 ]; then
    vm_exec "${DOCKER_RUN[@]}" </dev/null 2>&1 | tee -a "$LOG"
    return "${PIPESTATUS[0]}"
  fi
  vm_exec "${DOCKER_RUN[@]}" </dev/null >>"$LOG" 2>&1
}

info "Running the integration tests in $VM (container $CONTAINER)"
printf '\n=== Integration tests\n+ %s\n' "$(quote_cmd "${DOCKER_RUN[@]}")" >>"$LOG"
start=$SECONDS
status=0
wait_for run_tests || status=$?
if [ ! -t 1 ]; then
  # Not a terminal: show the pytest and tox summary lines only.
  grep -E '^(FAILED|ERROR)[ :]|^=+ .* in [0-9.]+s|^ *[a-z0-9]+: (OK|FAIL)|congratulations' "$LOG" | tail -n 80 || true
fi
info "Tests finished with status $status in $((SECONDS - start))s"
exit "$status"
