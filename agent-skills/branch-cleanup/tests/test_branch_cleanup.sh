#!/usr/bin/env bash
# Offline tests for branch_cleanup.py. Every repository, remote, and config
# file lives under mktemp; HOME, XDG_CONFIG_HOME, and JJ_CONFIG are
# redirected, a fake gh answers from a fixture, and url.insteadOf maps
# GitHub URLs to local bare repositories.
# Run: bash agent-skills/branch-cleanup/tests/test_branch_cleanup.sh
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../branch_cleanup.py")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT
fails=0

unset GIT_CONFIG_GLOBAL GIT_DIR GIT_WORK_TREE GIT_CONFIG_PARAMETERS
export HOME="$TEMP/home" XDG_CONFIG_HOME="$TEMP/xdg" GIT_CONFIG_NOSYSTEM=1
export JJ_CONFIG="$XDG_CONFIG_HOME/jj/config.toml"
mkdir -p "$HOME" "$XDG_CONFIG_HOME/jj" "$TEMP/bin" "$TEMP/gh/longhorn" "$TEMP/gh/tester"
cat >"$HOME/.gitconfig" <<EOF
[user]
	name = Test User
	email = test@example.com
[init]
	defaultBranch = main
[url "file://$TEMP/gh/"]
	insteadOf = https://github.com/
EOF
cat >"$JJ_CONFIG" <<'EOF'
[user]
name = "Test User"
email = "test@example.com"
EOF

# Fake gh: pull requests and issue states from $FIXTURE. FAIL_PR_LIST,
# FAIL_GRAPHQL, and PR_FLOOD make the lookups fail or give a full list.
cat >"$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env python3
import json, os, re, sys
fx = json.load(open(os.environ["FIXTURE"]))
a = sys.argv[1:]
if a[:2] == ["auth", "status"]:
    sys.exit(0)
if a[:2] == ["api", "user"]:
    print("tester"); sys.exit(0)
if a[:2] == ["pr", "list"]:
    if os.environ.get("FAIL_PR_LIST"):
        sys.exit("HTTP 502")
    if os.environ.get("PR_FLOOD"):
        print(json.dumps([{"number": i, "headRefName": "x%d" % i, "state": "CLOSED"}
                          for i in range(1000)])); sys.exit(0)
    print(json.dumps(fx["prs"].get(a[a.index("--repo") + 1], []))); sys.exit(0)
if a[:2] == ["api", "graphql"]:
    if os.environ.get("FAIL_GRAPHQL"):
        print(json.dumps({"data": {"repository": {}}, "errors": [{"type": "TIMEOUT"}]}))
        sys.exit(1)
    f = dict(x.split("=", 1) for x in a[a.index("-f"):][1::2])
    q = f["query"]
    if "pullRequests(" in q:
        key = "%s/%s:%s" % (f["owner"], f["name"], f["head"])
        nodes = [{"headRepositoryOwner": {"login": o}} for o in fx["open_heads"].get(key, [])]
        print(json.dumps({"data": {"repository": {"pullRequests": {"nodes": nodes}}}}))
        sys.exit(0)
    owner, name = re.search(r'owner: "([^"]+)", name: "([^"]+)"', q).groups()
    repo = {}
    for alias, kind, n in re.findall(r"(n\d+): (issue|pullRequest)\(number: (\d+)\)", q):
        st = fx["states"].get("%s/%s#%s" % (owner, name, n))
        repo[alias] = {"state": st} if st else None
    print(json.dumps({"data": {"repository": repo}})); sys.exit(0)
sys.exit("fake gh: unexpected " + " ".join(a))
FAKE_GH
chmod +x "$TEMP/bin/gh"
export PATH="$TEMP/bin:$PATH" FIXTURE="$TEMP/fixture.json"

W=$TEMP/ws
mkdir -p "$W/repo" "$W/worktree/3000-wt"

bare() { git init -q --bare "$TEMP/gh/$1.git"; }
seed() { # <bare>: one commit on main
  local d=$TEMP/seed-$RANDOM
  git init -q "$d"; git -C "$d" commit -q --allow-empty -m init
  git -C "$d" push -q "$TEMP/gh/$1.git" main; rm -rf "$d"
}
for r in alpha beta gamma delta epsilon zeta; do
  bare "longhorn/$r"; seed "longhorn/$r"; bare "tester/$r"
done

# clone <name> <origin owner>: upstream + origin remotes, like repo-init.sh
clone() {
  git clone -q --origin upstream "https://github.com/longhorn/$1.git" "$W/repo/$1"
  git -C "$W/repo/$1" remote add origin "https://github.com/$2/$1.git"
}
branch() { # <repo> <name> [push]: a commit of its own on a new branch
  local d=$W/repo/$1
  git -C "$d" checkout -q -b "$2" upstream/main
  git -C "$d" commit -q --allow-empty -m "work on $2"
  if [ "${3:-}" = push ]; then git -C "$d" push -q origin "$2"; fi
  git -C "$d" checkout -q --detach upstream/main
}

# alpha: Git only
clone alpha tester
branch alpha 100-merged push
branch alpha 1234-closed
branch alpha 1235-open-issue
branch alpha pr-77
branch alpha pr-78-review
branch alpha 1236-open-pr push
branch alpha 1237-late-pr push
branch alpha 1238-pr-2-followup
branch alpha 1234-x-wip
branch alpha 3000-wt
merged_tip=$(git -C "$W/repo/alpha" rev-parse 100-merged)

# beta: origin is not the fork of repo-list.json
clone beta longhorn
branch beta 1234-closed
# delta: the push URL of origin is the upstream repository
clone delta tester
git -C "$W/repo/delta" config remote.origin.pushurl "https://github.com/longhorn/delta.git"
branch delta 1234-closed
# epsilon: the fork of repo-list.json belongs to the upstream owner
git clone -q --origin upstream "https://github.com/longhorn/epsilon.git" "$W/repo/epsilon"
git -C "$W/repo/epsilon" remote add origin "https://github.com/longhorn/zeta.git"
# zeta: no upstream in repo-list.json
clone zeta tester

# gamma: jj
clone gamma tester
git -C "$W/repo/gamma" remote add origin-https "https://github.com/tester/gamma.git"
branch gamma 1234-closed-jj push
branch gamma parked push
branch gamma '1240-a(b)' push
branch gamma 1241-up push
git -C "$W/repo/gamma" push -q upstream 1241-up
branch gamma 1242-untracked push
have_jj=false
if command -v jj >/dev/null 2>&1; then
  have_jj=true
  jjm() { jj --no-pager --color=never -R "$W/repo/gamma" "$@" >/dev/null 2>&1; }
  (cd "$W/repo/gamma" && jj git init --colocate >/dev/null 2>&1)
  jjm git fetch --remote origin --remote origin-https --remote upstream
  jjm bookmark track "parked@origin" '"1240-a(b)"@origin' "1241-up@origin" "1241-up@upstream"
  jjm bookmark delete exact:parked
  jjm bookmark untrack "1242-untracked@origin"
  # a fork branch that jj never fetched
  d=$TEMP/other; git clone -q "https://github.com/tester/gamma.git" "$d" 2>/dev/null
  git -C "$d" checkout -q -b 1243-unknown origin/1234-closed-jj
  git -C "$d" commit -q --allow-empty -m late; git -C "$d" push -q origin 1243-unknown
fi

git init -q "$W/repo/stray"

cat >"$W/repo/repo-list.json" <<'EOF'
{
  "alpha": {"upstream": "https://github.com/longhorn/alpha.git",
            "origin": "git@github.com:tester/alpha.git"},
  "beta": {"upstream": "https://github.com/longhorn/beta.git",
           "origin": "https://github.com/tester/beta.git"},
  "delta": {"upstream": "https://github.com/longhorn/delta.git",
            "origin": "https://github.com/tester/delta.git"},
  "epsilon": {"upstream": "https://github.com/longhorn/epsilon.git",
              "origin": "https://github.com/longhorn/zeta.git"},
  "zeta": {"origin": "https://github.com/tester/zeta.git"},
  "gamma": {"upstream": "https://github.com/longhorn/gamma.git",
            "origin": "https://github.com/tester/gamma.git"}
}
EOF
cat >"$FIXTURE" <<EOF
{"prs": {
  "longhorn/alpha": [
    {"number": 1, "headRefName": "100-merged", "headRepositoryOwner": {"login": "tester"},
     "headRefOid": "$merged_tip", "state": "MERGED", "closingIssuesReferences": []},
    {"number": 2, "headRefName": "1236-open-pr", "headRepositoryOwner": {"login": "tester"},
     "headRefOid": "x", "state": "OPEN", "closingIssuesReferences": []},
    {"number": 3, "headRefName": "1235-open-issue", "headRepositoryOwner": {"login": "other"},
     "headRefOid": "x", "state": "MERGED", "closingIssuesReferences": []}
  ]},
 "open_heads": {"longhorn/alpha:1237-late-pr": ["tester"]},
 "states": {
  "longhorn/longhorn#1234": "CLOSED", "longhorn/longhorn#1235": "OPEN",
  "longhorn/longhorn#1236": "CLOSED", "longhorn/longhorn#1237": "CLOSED",
  "longhorn/longhorn#1238": "OPEN", "longhorn/longhorn#1240": "CLOSED",
  "longhorn/longhorn#1241": "CLOSED", "longhorn/longhorn#1242": "CLOSED",
  "longhorn/longhorn#1243": "CLOSED",
  "longhorn/alpha#77": "MERGED", "longhorn/alpha#78": "CLOSED"
 }}
EOF

out=""
runit() { # <args...>; sets $out and $rc
  set +e
  out=$(cd "$W/repo/alpha" && python3 -I "$SCRIPT" "$@" 2>&1)
  rc=$?
  set -e
}
check() { # <name> <condition...>
  local name=$1; shift
  if "$@"; then printf 'ok   %s\n' "$name"
  else printf 'FAIL %s\n%s\n' "$name" "$out"; fails=$((fails + 1)); fi
}
has() { printf '%s\n' "$out" | grep -Eq -- "$1"; }
hasnt() { ! has "$1"; }
ref() { git -C "$1" rev-parse -q --verify "refs/heads/$2" >/dev/null; }
noref() { ! ref "$@"; }

runit --branch bad
check "usage: --branch without a colon exits 2" test "$rc" -eq 2
runit --category nope
check "usage: unknown category exits 2" test "$rc" -eq 2
runit --repo nope
check "usage: unknown --repo exits 2" test "$rc" -eq 2

runit
check "preview: SKIP exits 1" test "$rc" -eq 1
check "preview: merged" has '^CANDIDATE merged repo=alpha branch=100-merged where=local,origin pr=#1:MERGED .*tip=pr-head'
check "preview: ticket-closed" has '^CANDIDATE ticket-closed repo=alpha branch=1234-closed where=local .*unique=1'
check "preview: review-done" has '^CANDIDATE review-done repo=alpha branch=pr-77 '
check "preview: review-done with a word" has '^CANDIDATE review-done repo=alpha branch=pr-78-review '
check "preview: pr-<n> inside a name is not a review copy" has '^KEEP repo=alpha branch=1238-pr-2-followup .*reason=issue open'
check "preview: open issue kept" has '^KEEP repo=alpha branch=1235-open-issue .*reason=issue open'
check "preview: pull request of another owner ignored" has 'branch=1235-open-issue where=local pr=- '
check "preview: open pull request kept" has '^KEEP repo=alpha branch=1236-open-pr .*reason=open pull request'
check "preview: worktree key kept" has '^KEEP repo=alpha branch=3000-wt .*reason=worktree set'
check "preview: wip branch kept" has '^KEEP repo=alpha branch=1234-x-wip .*reason=worktree wip'
check "preview: trunk kept" has '^KEEP repo=alpha branch=main .*reason=trunk'
check "preview: origin mismatch skipped" has '^SKIP repo=beta remote origin is longhorn/beta, repo-list.json has tester/beta'
check "preview: push URL to upstream skipped" has '^SKIP repo=delta remote origin has the push URL'
check "preview: fork of the upstream owner skipped" has '^SKIP repo=epsilon remote origin longhorn/zeta is not a fork'
check "preview: entry without upstream skipped" has "^SKIP repo=zeta no GitHub 'upstream'"
check "preview: skipped repositories have no rows" hasnt 'repo=(beta|delta|epsilon|zeta) branch='
check "preview: unlisted clone" has '^UNLISTED repo=stray'
check "preview: nothing deleted" ref "$W/repo/alpha" 100-merged

FAIL_PR_LIST=1 runit --repo alpha
check "pull request lookup failure: exit 1" test "$rc" -eq 1
check "pull request lookup failure: no candidate" hasnt '^CANDIDATE'
check "pull request lookup failure: KEEP" has 'branch=1234-closed .*reason=pull request lookup failed'
PR_FLOOD=1 runit --repo alpha
check "full pull request list: no candidate" hasnt '^CANDIDATE'
check "full pull request list: ERROR" has 'ERROR repo=longhorn/alpha pull request lookup: the list has 1000'
FAIL_GRAPHQL=1 runit --repo alpha
check "GraphQL failure: exit 1" test "$rc" -eq 1
check "GraphQL failure: ticket branch kept" has 'branch=1234-closed .*reason=issue lookup failed'
check "GraphQL failure: review branch kept" has 'branch=pr-77 .*reason=pull request 77 is unknown'

runit --delete --repo alpha --branch alpha:typo
check "unmatched --branch: ERROR" has '^ERROR --branch alpha:typo matches no branch'
check "unmatched --branch: exit 1" test "$rc" -eq 1

runit --delete --category ticket-closed --repo alpha
check "category filter: deleted ticket-closed" has '^DELETED ticket-closed repo=alpha branch=1234-closed '
check "category filter: merged left" ref "$W/repo/alpha" 100-merged
check "direct check: late pull request kept" has '^KEEP repo=alpha branch=1237-late-pr .*reason=open pull request \(direct check\)'
check "direct check: late pull request stays on fork" ref "$TEMP/gh/tester/alpha.git" 1237-late-pr

runit --delete --repo alpha --branch alpha:pr-77
check "branch filter: deleted pr-77" has '^DELETED review-done repo=alpha branch=pr-77 '
check "branch filter: merged not selected" has '^CANDIDATE merged repo=alpha branch=100-merged '

runit --delete --repo alpha
check "delete: merged local gone" noref "$W/repo/alpha" 100-merged
check "delete: merged fork branch gone" noref "$TEMP/gh/tester/alpha.git" 100-merged
check "delete: open pull request branch stays on fork" ref "$TEMP/gh/tester/alpha.git" 1236-open-pr
check "delete: kept branch stays" ref "$W/repo/alpha" 1235-open-issue
check "delete: skipped repository untouched" ref "$W/repo/delta" 1234-closed

if $have_jj; then
  jjq() { jj --no-pager --color=never --ignore-working-copy -R "$W/repo/gamma" "$@" 2>/dev/null; }
  runit --repo gamma
  check "jj preview: candidate" has '^CANDIDATE ticket-closed repo=gamma branch=1234-closed-jj where=local,origin '
  check "jj preview: special name is one row" has '^CANDIDATE ticket-closed repo=gamma branch=1240-a\(b\) where=local,origin '
  check "jj preview: locally deleted bookmark kept" has '^KEEP repo=gamma branch=parked where=origin '
  check "jj preview: untracked fork branch" has '^CANDIDATE ticket-closed repo=gamma branch=1242-untracked where=local,origin '
  check "jj preview: fork branch unknown to jj" has '^CANDIDATE ticket-closed repo=gamma branch=1243-unknown where=origin '
  runit --delete --repo gamma
  check "jj delete: exit 0" test "$rc" -eq 0
  for b in 1234-closed-jj '1240-a(b)' 1241-up 1242-untracked 1243-unknown; do
    check "jj delete: $b gone from fork" noref "$TEMP/gh/tester/gamma.git" "$b"
  done
  check "jj delete: bookmark and alias refs gone" test -z "$(jjq bookmark list -a exact:1234-closed-jj)"
  check "jj delete: special name bookmark gone" test -z "$(jjq bookmark list -a 'exact:"1240-a(b)"')"
  check "jj delete: locally deleted bookmark stays on fork" ref "$TEMP/gh/tester/gamma.git" parked
  check "jj delete: upstream branch stays" ref "$TEMP/gh/longhorn/gamma.git" 1241-up
  check "jj delete: no pending deletion for upstream" bash -c \
    "! jj --no-pager --color=never -R '$W/repo/gamma' git push --remote upstream --deleted --dry-run 2>&1 | grep -q 1241-up"
else
  printf 'skip jj cases: jj is missing\n'
fi

if [ "$fails" -ne 0 ]; then printf '%d failed\n' "$fails"; exit 1; fi
printf 'all passed\n'
