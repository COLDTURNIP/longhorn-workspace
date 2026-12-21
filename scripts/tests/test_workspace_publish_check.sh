#!/usr/bin/env bash
# Tests for scripts/workspace-publish-check.sh. Run: bash scripts/tests/test_workspace_publish_check.sh
set -uo pipefail

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
pass=0; failed=0
check() { # check <name> <expected-rc> <command...>
  local name=$1 want=$2; shift 2
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass + 1)); else failed=$((failed + 1)); printf 'FAIL %s: rc=%s want %s\n%s\n' "$name" "$rc" "$want" "$out"; fi
}

new_ws() {
  W=$(mktemp -d)
  mkdir -p "$W/scripts" "$W/agent-skills"
  cp "$src/scripts/workspace-publish-check.sh" "$W/scripts/"
  cp -r "$src/agent-skills/ascii-scanner" "$W/agent-skills/"
  cp -r "$src/agent-skills/commit-message" "$W/agent-skills/"
  git -C "$W" init -q -b main
  git -C "$W" -c user.email=t@example.com -c user.name=t add -A
  git -C "$W" -c user.email=t@example.com -c user.name=t commit -q -m base
  git -C "$W" branch base
}
commit_file() { # commit_file <path> <content> [<message>]
  mkdir -p "$(dirname "$W/$1")"
  printf '%s\n' "$2" > "$W/$1"
  git -C "$W" -c user.email=t@example.com -c user.name=t add -f "$1"
  git -C "$W" -c user.email=t@example.com -c user.name=t commit -q -m "${3:-add $1}"
}
run() { bash "$W/scripts/workspace-publish-check.sh" --base base HEAD; }

# Fixtures are joined at run time, so this file does not trip the check.
home_path="/ho""me/someone/work"
private_ip="192.168"".1.20"
cgnat_ip="100.100"".5.6"
credential="token"": abcdef123456"

new_ws; commit_file agent-skills/x/SKILL.md "plain text"; check "clean change" 0 run; rm -rf "$W"
new_ws; commit_file docs/agents/a.md "workflow"; check "docs/agents allowed" 0 run; rm -rf "$W"
new_ws; commit_file docs/adr/0001.md "decision"; check "docs/adr blocked" 1 run; rm -rf "$W"
new_ws; commit_file ticket/lh-1-x/STATUS.md "state"; check "ticket folder blocked" 1 run; rm -rf "$W"
new_ws; commit_file ticket/AGENTS.md "rules"; check "ticket/AGENTS.md allowed" 0 run; rm -rf "$W"
new_ws; commit_file GLOSSARY.md "terms"; check "GLOSSARY.md blocked" 1 run; rm -rf "$W"
new_ws; commit_file tool/playground/a.yaml "x: 1"; check "tool playground blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "cd $home_path"; check "home path blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "ip $private_ip"; check "private IPv4 blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "ip $cgnat_ip"; check "CGNAT IPv4 blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "ip 192.0.2.10 and 2001:db8::1"; check "documentation addresses allowed" 0 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "$credential"; check "credential blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "token: <your-token>"; check "credential placeholder allowed" 0 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "ok" "fix: path $home_path"; check "home path in message blocked" 1 run; rm -rf "$W"
new_ws; commit_file scripts/a.sh "ok" "fix: x

longhorn/longhorn-13050"; check "issue key without # allowed" 0 run; rm -rf "$W"
for ref in "longhorn/longhorn#13050" "see #12" "GH-12" "https://github.com/longhorn/go-common-libs/pull/237"; do
  new_ws; commit_file scripts/a.sh "ok" "fix: x

$ref"; check "cross-reference in message blocked: $ref" 1 run; rm -rf "$W"
done

new_ws; mkdir -p "$W/agent-skills/new"; echo x > "$W/agent-skills/new/SKILL.md"; check "untracked skill file blocked" 1 run; rm -rf "$W"

new_ws; commit_file scripts/old-tool.sh "echo"; git -C "$W" rm -q scripts/old-tool.sh; git -C "$W" -c user.email=t@example.com -c user.name=t commit -q -m rm; commit_file docs/agents/a.md "run bash scripts/old-tool.sh"; check "reference to a removed script blocked" 1 run; rm -rf "$W"
new_ws; commit_file agent-skills/s/scripts/tool.sh "echo"; commit_file scripts/tool.sh "echo"; git -C "$W" rm -q scripts/tool.sh; git -C "$W" -c user.email=t@example.com -c user.name=t commit -q -m rm; commit_file agent-skills/s/SKILL.md "run bash scripts/tool.sh"; check "a skill file names its own script" 0 run; rm -rf "$W"
new_ws; commit_file docs/agents/a.md "run bash scripts/test in the repository"; check "reference to a repository script allowed" 0 run; rm -rf "$W"
new_ws; commit_file docs/agents/a.md "run bash scripts/workspace-publish-check.sh"; check "reference to an existing script allowed" 0 run; rm -rf "$W"

printf '%d passed, %d failed\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
