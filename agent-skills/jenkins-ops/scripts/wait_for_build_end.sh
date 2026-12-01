#!/usr/bin/env bash
# Wait until one known build of an approved Jenkins job finishes.
# This entrypoint is read-only and never inherits trigger dry-run behavior.
DRY_RUN=false

# The optional completion command runs in the caller's directory, not in the
# workspace root that jenkins_common.sh changes into while sourcing.
CALLER_DIR=${PWD:-}

# Keep bootstrap shell-only so missing command tests reach require_command with
# the documented exit status rather than failing while locating this script.
case "${BASH_SOURCE[0]}" in
  */*) SCRIPT_DIR=${BASH_SOURCE[0]%/*} ;;
  *) SCRIPT_DIR=. ;;
esac
SCRIPT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR" && pwd -P)
SCRIPT_NAME=${0##*/}

# shellcheck source=/dev/null
. "$SCRIPT_DIR/jenkins_common.sh"

usage() {
  printf 'Usage: %s <job-alias> <positive-build-number> [timeout-seconds] [--poll <seconds>] [-- <command> [arg...]]\n' "$SCRIPT_NAME" >&2
}

POSITIONAL_ARGS=()
POLL_ARG=""
POLL_SET=false
COMPLETION_COMMAND=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --poll)
      if [ "$POLL_SET" = true ] || [ "$#" -lt 2 ]; then
        usage
        exit "$EXIT_ARG"
      fi
      POLL_ARG=$2
      POLL_SET=true
      shift 2
      ;;
    --)
      shift
      if [ "$#" -eq 0 ]; then
        usage
        exit "$EXIT_ARG"
      fi
      COMPLETION_COMMAND=("$@")
      break
      ;;
    -*)
      usage
      exit "$EXIT_ARG"
      ;;
    *)
      POSITIONAL_ARGS+=("$1")
      shift
      ;;
  esac
done

if [ "${#POSITIONAL_ARGS[@]}" -lt 2 ] || [ "${#POSITIONAL_ARGS[@]}" -gt 3 ]; then
  usage
  exit "$EXIT_ARG"
fi

JOB_ALIAS_ARG=${POSITIONAL_ARGS[0]}
BUILD_NUMBER_ARG=${POSITIONAL_ARGS[1]}
TIMEOUT_SECONDS=${POSITIONAL_ARGS[2]:-600}
POLL_SECONDS=${POLL_ARG:-60}
case "$JOB_ALIAS_ARG" in
  ""|-*)
    usage
    exit "$EXIT_ARG"
    ;;
esac
# The canonical form intentionally rejects zero and leading zeroes.
case "$BUILD_NUMBER_ARG" in
  ""|*[!0-9]*|0*)
    usage
    exit "$EXIT_ARG"
    ;;
esac
# Length checks precede arithmetic so oversized values never reach the shell
# integer range, and the canonical form avoids octal interpretation.
case "$TIMEOUT_SECONDS" in
  ''|*[!0-9]*|0*)
    _jenkins_error 'Invalid timeout'
    exit "$EXIT_ARG"
    ;;
esac
if [ "${#TIMEOUT_SECONDS}" -gt 5 ] || { [ "${#TIMEOUT_SECONDS}" -eq 5 ] && [ "$TIMEOUT_SECONDS" -gt 86400 ]; }; then
  _jenkins_error 'Invalid timeout'
  exit "$EXIT_ARG"
fi
case "$POLL_SECONDS" in
  ''|*[!0-9]*|0*)
    _jenkins_error 'Invalid poll interval'
    exit "$EXIT_ARG"
    ;;
esac
if [ "${#POLL_SECONDS}" -gt 4 ] || [ "$POLL_SECONDS" -lt 5 ] || [ "$POLL_SECONDS" -gt 3600 ]; then
  _jenkins_error 'Invalid poll interval'
  exit "$EXIT_ARG"
fi

# SECONDS is the clock used by jenkins_request for deadline-aware requests.
# Set it before any environment, catalog, or network work so the complete wait
# budget is measured from wrapper start.
SECONDS=0
DEADLINE=$TIMEOUT_SECONDS

# Resolve the alias before checking Jenkins variables or creating a request.
# resolve_job validates the fixed catalog and reports unknown aliases as exit 2.
require_command jq
resolve_job "$JOB_ALIAS_ARG"

require_command curl
require_command mktemp
require_command chmod
require_jenkins_env
normalize_base_url
build_job_url "$JOB_ALIAS_ARG"

new_private_dir
cleanup_private_dir() {
  if [ -n "${PRIVATE_DIR:-}" ] && [ -d "$PRIVATE_DIR" ]; then
    rm -rf -- "$PRIVATE_DIR" >/dev/null 2>&1 || true
  fi
}
trap cleanup_private_dir EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
BUILD_FILE="$PRIVATE_DIR/build.json"
BUILD_URL="${JOB_URL}${BUILD_NUMBER_ARG}/api/json?tree=number,building,result"
FAILED_POLLS_LIMIT=3

emit_wait_result() {
  jq -cn -S --arg job "$JOB_ALIAS_ARG" --argjson build "$BUILD_NUMBER_ARG" --arg result "$1" \
    '{build:$build,job:$job,result:$result}'
}

emit_timeout() {
  emit_wait_result TIMEOUT
  exit "$EXIT_TIMEOUT"
}

sleep_until_deadline() {
  local remaining sleep_for
  remaining=$((DEADLINE - SECONDS))
  if [ "$remaining" -le 0 ]; then
    return "$JENKINS_DEADLINE_SIGNAL"
  fi
  sleep_for=$POLL_SECONDS
  if [ "$sleep_for" -gt "$remaining" ]; then
    sleep_for=$remaining
  fi
  sleep "$sleep_for"
  if [ "$SECONDS" -ge "$DEADLINE" ]; then
    return "$JENKINS_DEADLINE_SIGNAL"
  fi
  return 0
}

# One poll. Returns 0 with BUILD_STATE set to the lower-case sentinel
# "building" or the final upper-case result,
# 75 when the deadline elapsed, 2/3 for local validation errors, and 4 for a
# failed poll with POLL_FAILURE set to http or malformed.
poll_build() {
  local request_rc
  BUILD_STATE=""
  POLL_FAILURE=""
  JENKINS_REQUEST_FORM=()
  JENKINS_REQUEST_HEADERS=()
  JENKINS_REQUEST_ARGS=()
  request_rc=0
  jenkins_request GET "$BUILD_URL" "$BUILD_FILE" "$DEADLINE" || request_rc=$?
  case "$request_rc" in
    0) ;;
    "$JENKINS_DEADLINE_SIGNAL"|2|3) return "$request_rc" ;;
    *)
      POLL_FAILURE=http
      return "$EXIT_JENKINS"
      ;;
  esac
  if [ "${JENKINS_HTTP_STATUS:-}" != 200 ]; then
    POLL_FAILURE=http
    return "$EXIT_JENKINS"
  fi
  # Results are substituted into the completion command, so only the
  # upper-case Jenkins result vocabulary is accepted.
  if ! BUILD_STATE=$(jq -e -r --arg build "$BUILD_NUMBER_ARG" '
    if (type != "object") or
       (has("number") | not) or
       (has("building") | not) or
       (has("result") | not) or
       (.number | type) != "number" or
       (.number != ($build | tonumber)) or
       (.building | type) != "boolean" or
       ((.result | type) != "string" and (.result | type) != "null") or
       ((.result | type) == "string" and ((.result | test("^[A-Z][A-Z_]*$")) | not)) then
      error("malformed build status")
    elif (.building == false and .result != null) then
      .result
    else
      "building"
    end
  ' "$BUILD_FILE" 2>/dev/null); then
    BUILD_STATE=""
    POLL_FAILURE=malformed
    return "$EXIT_JENKINS"
  fi
  return 0
}

# Run the caller's completion command as an argv array with {job}, {build},
# and {result} replaced literally. Jenkins configuration variables are removed
# from its environment; its status never changes the wrapper status.
run_completion_command() {
  local result=$1 arg name command_rc
  local -a argv=() jenkins_names=()
  for arg in "${COMPLETION_COMMAND[@]}"; do
    arg=${arg//"{job}"/"$JOB_ALIAS_ARG"}
    arg=${arg//"{build}"/"$BUILD_NUMBER_ARG"}
    arg=${arg//"{result}"/"$result"}
    argv+=("$arg")
  done
  for name in $(compgen -e); do
    case "$name" in JENKINS_*) jenkins_names+=("$name") ;; esac
  done
  command_rc=0
  (
    for name in ${jenkins_names[@]+"${jenkins_names[@]}"}; do
      unset "$name"
    done
    cd -- "$CALLER_DIR" 2>/dev/null || exit 127
    type -P -- "${argv[0]}" >/dev/null 2>&1 || exit 127
    exec "${argv[@]}" </dev/null >&2
  ) || command_rc=$?
  case "$command_rc" in
    0) ;;
    126|127) _jenkins_error 'Completion command could not be started' ;;
    *) _jenkins_error "Completion command exited with status ${command_rc}" ;;
  esac
  return 0
}

FAILED_POLLS=0
while :; do
  POLL_RC=0
  poll_build || POLL_RC=$?
  case "$POLL_RC" in
    0)
      FAILED_POLLS=0
      if [ "$BUILD_STATE" != building ]; then
        break
      fi
      ;;
    "$JENKINS_DEADLINE_SIGNAL") emit_timeout ;;
    2|3) exit "$POLL_RC" ;;
    *)
      FAILED_POLLS=$((FAILED_POLLS + 1))
      if [ "$FAILED_POLLS" -ge "$FAILED_POLLS_LIMIT" ]; then
        if [ "$POLL_FAILURE" = malformed ]; then
          _jenkins_error 'Jenkins build response is malformed'
        else
          map_http_error "${JENKINS_HTTP_STATUS:-}" GET || true
        fi
        exit "$EXIT_JENKINS"
      fi
      ;;
  esac
  SLEEP_RC=0
  sleep_until_deadline || SLEEP_RC=$?
  case "$SLEEP_RC" in
    0) ;;
    "$JENKINS_DEADLINE_SIGNAL") emit_timeout ;;
    *) exit "$SLEEP_RC" ;;
  esac
done

FINAL_RESULT=$BUILD_STATE
if [ "$FINAL_RESULT" = SUCCESS ]; then
  WAIT_STATUS=0
else
  WAIT_STATUS=$EXIT_BUILD_FAILURE
fi
emit_wait_result "$FINAL_RESULT"
if [ "${#COMPLETION_COMMAND[@]}" -gt 0 ]; then
  # The command never needs the private response evidence.
  cleanup_private_dir
  run_completion_command "$FINAL_RESULT"
fi
exit "$WAIT_STATUS"
