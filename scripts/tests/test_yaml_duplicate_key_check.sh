#!/usr/bin/env bash
# Tests for scripts/yaml-duplicate-key-check.sh.
# Run: bash scripts/tests/test_yaml_duplicate_key_check.sh

set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CHECK="$SCRIPT_DIR/../yaml-duplicate-key-check.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fails=0

expect() { # <name> <expected status> <expected text or ""> <args...>
  local name=$1 want=$2 text=$3 got out
  shift 3
  set +e
  out=$(bash "$CHECK" "$@" 2>&1)
  got=$?
  set -e
  if [ "$got" -ne "$want" ] || { [ -n "$text" ] && ! printf '%s' "$out" | grep -q -- "$text"; }; then
    printf 'FAIL %s: status %s (want %s)\n%s\n' "$name" "$got" "$want" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

refuse() { # <name> <text that must not appear> <args...>
  local name=$1 text=$2 out
  shift 2
  out=$(bash "$CHECK" "$@" 2>&1 || true)
  if printf '%s' "$out" | grep -q -- "$text"; then
    printf 'FAIL %s: unexpected %s\n%s\n' "$name" "$text" "$out"
    fails=$((fails + 1))
  else
    printf 'ok   %s\n' "$name"
  fi
}

repo=$TMP/repo
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test

# The base already has one duplicate, as a template with if/else branches does.
cat > "$repo/deploy.yaml" <<'YAML'
spec:
  template:
    spec:
      containers:
      - name: ui
        image: a
        image: b
      ports:
      - port: 80
YAML
git -C "$repo" add -A
git -C "$repo" commit -q -m base
base=$(git -C "$repo" rev-parse HEAD)

expect "without --base every duplicate is reported" 1 \
  "deploy.yaml:7: spec.template.spec.containers\[\].image" "$repo/deploy.yaml"
expect "a duplicate already at the base is not reported" 0 \
  "1 duplicate key(s) already at" --base "$base" "$repo/deploy.yaml"

# A new duplicate on another path, and a second one on the known path.
cat > "$repo/deploy.yaml" <<'YAML'
spec:
  template:
    spec:
      containers:
      - name: ui
        image: a
        image: b
        image: c
      ports:
      - port: 80
        port: 81
YAML
expect "a new duplicate path is reported" 1 \
  "deploy.yaml:11: spec.template.spec.ports\[\].port" --base "$base" "$repo/deploy.yaml"
expect "a further duplicate on a known path is reported" 1 \
  "deploy.yaml:8: spec.template.spec.containers\[\].image" --base "$base" "$repo/deploy.yaml"
refuse "the duplicate the base has stays quiet" "deploy.yaml:7:" --base "$base" "$repo/deploy.yaml"
expect "--base=<rev> works as well" 1 "deploy.yaml:11:" "--base=$base" "$repo/deploy.yaml"

# A file that is new since the base reports everything.
printf 'a: 1\na: 2\n' > "$repo/new.yaml"
expect "a file missing at the base reports its duplicates" 1 "new.yaml:2: a" --base "$base" "$repo/new.yaml"

# A file without duplicates needs no Git lookup at all.
printf 'a: 1\nb: 2\n' > "$TMP/plain.yaml"
expect "no duplicate, no repository needed" 0 "ok: $TMP/plain.yaml" --base "$base" "$TMP/plain.yaml"

expect "unknown revision is a usage error" 2 "unknown revision" --base deadbeef "$repo/deploy.yaml"
printf 'a: 1\na: 2\n' > "$TMP/outside.yaml"
expect "a file outside Git cannot use --base" 2 "not in a Git repository" --base "$base" "$TMP/outside.yaml"
expect "--base needs a value" 2 "--base needs a Git revision" --base
expect "missing file is reported" 2 "missing file" "$TMP/nowhere.yaml"

# The lines of a block scalar are text, not keys (ticket lh-13326 20: two
# "curl" lines in a GitHub workflow "run: |" block).
cat > "$TMP/workflow.yaml" <<'YAML'
jobs:
  sync:
    steps:
      - name: update
        run: |
          curl -fL "https://a" -o a
          curl -fL "https://b" -o b
      - name: folded
        with:
          body: >-
            key: one
            key: two
        run: echo done
      - |
        x: 1
        x: 2
YAML
expect "block scalar lines are not keys" 0 "ok: $TMP/workflow.yaml" "$TMP/workflow.yaml"
cat > "$TMP/after-block.yaml" <<'YAML'
a:
  script: |
    b: 1
  b: 2
  b: 3
YAML
expect "keys after a block scalar are still checked" 1 "after-block.yaml:5: a.b" "$TMP/after-block.yaml"

if [ "$fails" -ne 0 ]; then
  printf '%d test(s) failed\n' "$fails"
  exit 1
fi
printf 'all tests passed\n'
