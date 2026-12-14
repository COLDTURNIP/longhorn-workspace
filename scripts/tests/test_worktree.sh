#!/usr/bin/env bash
# Offline tests for scripts/worktree.sh. Every repository, remote, and config
# file lives under mktemp; HOME and XDG_CONFIG_HOME are redirected so that jj
# and git never touch the real user configuration.
set -euo pipefail
export LC_ALL=C

SCRIPT=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/../worktree.sh")
TEMP=$(mktemp -d)
trap 'rm -rf -- "$TEMP"' EXIT

export HOME="$TEMP/home" XDG_CONFIG_HOME="$TEMP/xdg" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$XDG_CONFIG_HOME/jj" "$TEMP/bin"
cat >"$HOME/.gitconfig" <<'EOF'
[user]
	name = Test User
	email = test@example.com
[init]
	defaultBranch = master
[advice]
	detachedHead = false
EOF
cat >"$XDG_CONFIG_HOME/jj/config.toml" <<'EOF'
[user]
name = "Test User"
email = "test@example.com"
EOF

# Fake gh: issue titles and one merged PR.
cat >"$TEMP/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "issue view")
    case "$3" in
      14427) echo "[IMPROVEMENT] Make repository build/validate scripts work in Git worktrees and jj workspaces" ;;
      200) echo "[BACKPORT][v1.10.x] [BUG] Engine stuck during node restart" ;;
      *) exit 1 ;;
    esac ;;
  "pr list")
    head=''
    while [ "$#" -gt 0 ]; do [ "$1" = --head ] && head=$2; shift; done
    [ "$head" = poc-beta ] && echo "https://github.com/longhorn/foo/pull/1"
    exit 0 ;;
  *) exit 90 ;;
esac
FAKE_GH
chmod +x "$TEMP/bin/gh"
export PATH="$TEMP/bin:$PATH"

W="$TEMP/ws"
export LONGHORN_WORKSPACE_ROOT="$W"
FAILS=0
PASSES=0
pass() { PASSES=$((PASSES + 1)); echo "PASS $1"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL $1"; }
check() { local name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
wt() { bash "$SCRIPT" "$@"; }
rc_of() { local rc=0; "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
jjq() { local r=$1; shift; jj --no-pager --color=never -R "$W/repo/$r" --ignore-working-copy "$@" 2>/dev/null; }
manifest() { jq -r "$2" "$W/worktree/$1/worktree.json"; }

# --- fixture ---------------------------------------------------------------
commit_file() { # dir file content message
  echo "$3" >"$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit -qm "$4"
}

make_upstream() { # name trunk
  local name=$1 trunk=$2 seed="$TEMP/seed-$1"
  git init -q --bare "$TEMP/up-$name.git"
  git init -q --bare "$TEMP/fork-$name.git"
  git init -q -b "$trunk" "$seed"
  commit_file "$seed" README "base" "init"
  git -C "$seed" push -q "$TEMP/up-$name.git" "$trunk"
  git -C "$seed" branch -q v1.13.x
  commit_file "$seed" README "trunk2" "feat: trunk moves on"
  git -C "$seed" push -q "$TEMP/up-$name.git" "$trunk" v1.13.x
  git -C "$TEMP/up-$name.git" symbolic-ref HEAD "refs/heads/$trunk"
}

make_jj_repo() { # name trunk
  local name=$1 trunk=$2 dir="$W/repo/$1"
  make_upstream "$name" "$trunk"
  git clone -q --origin upstream "$TEMP/up-$name.git" "$dir"
  git -C "$dir" remote add origin "$TEMP/fork-$name.git"
  (
    cd "$dir"
    jj git init --colocate . >/dev/null 2>&1
    jj config set --repo 'revset-aliases."trunk()"' "$trunk@upstream"
    jj config set --repo git.fetch '["upstream","origin"]'
    jj config set --repo remotes.origin.auto-track-bookmarks '"*"'
    jj bookmark track "$trunk" --remote=upstream >/dev/null 2>&1
  )
}

mkdir -p "$W/repo" "$W/agent-skills" "$W/ticket/lh-110-archive_me"
echo "# test" >"$W/AGENTS.md"
make_jj_repo foo master
make_jj_repo bar main
make_jj_repo longhorn-manager master
make_upstream plain master
git clone -q --origin upstream "$TEMP/up-plain.git" "$W/repo/plain"
git -C "$W/repo/plain" remote add origin "$TEMP/fork-plain.git"
# A trunk commit that references the upstream fix, for the 'repos' hint.
seed="$TEMP/seed-longhorn-manager"
commit_file "$seed" fix.txt fix "fix(build): pass version via build args

longhorn/longhorn#14427"
git -C "$seed" push -q "$TEMP/up-longhorn-manager.git" master
jj -R "$W/repo/longhorn-manager" git fetch --remote upstream >/dev/null 2>&1

# --- keys ------------------------------------------------------------------
for k in 12345-key-title poc-nvme-tcp-frontend 14111-disk-bim-restart-v1.13.x spike-go127-upgrade; do
  check "key accepts $k" test "$(wt key "$k" 2>/dev/null)" = "$k"
done
long=poc-$(printf 'a%.0s' {1..61})
for k in LH-1-x 1-Bad 0001-x 1-a--b 12345 -x 1-x-v1.13.y default "$long"; do
  check "key rejects $k" test "$(rc_of wt key "$k")" = 2
done
check "slug from issue title" test "$(wt key --issue 14427 2>/dev/null)" = 14427-make-repository-build-validate-scripts
check "slug strips stacked tags" test "$(wt key --issue 200 2>/dev/null)" = 200-engine-stuck-during-node-restart
check "explicit slug" test "$(wt key --issue 1 --slug abc 2>/dev/null)" = 1-abc
check "--slug needs --issue" test "$(rc_of wt key poc-a --slug b)" = 2

# --- create ----------------------------------------------------------------
check "create 100-alpha" test "$(rc_of wt create 100-alpha foo bar plain)" = 0
check "manifest members" test "$(manifest 100-alpha '.repos | keys | join(",")')" = bar,foo,plain
check "manifest vcs" test "$(manifest 100-alpha '[.repos.foo.vcs, .repos.plain.vcs] | join(",")')" = jj,git
check "manifest issue" test "$(manifest 100-alpha .issue)" = 100
check "relative gitdir" grep -q '^gitdir: \.\./' "$W/worktree/100-alpha/foo/.git"
check "jj workspace exists" test "$(rc_of jjq foo workspace root --name 100-alpha)" = 0
check "branch created in jj repo" test -n "$(git -C "$W/repo/foo" branch --list 100-alpha)"
check "branch created in git repo" test -n "$(git -C "$W/repo/plain" branch --list 100-alpha)"
check "base commit recorded" test "$(manifest 100-alpha .repos.foo.base_commit)" = "$(git -C "$W/repo/foo" rev-parse upstream/master)"
check "manifest version 2 with kind per member" test "$(manifest 100-alpha '[.version, (.repos[].kind)] | map(tostring) | join(",")')" = "2,linked,linked,linked"
check "create refuses existing set" test "$(rc_of wt create 100-alpha foo)" = 1
check "add refuses existing member" test "$(rc_of wt add 100-alpha foo)" = 1

check "set with an unknown repo refused" test "$(rc_of wt create 101-x foo nope)" = 1
check "refusal creates nothing" test ! -e "$W/worktree/101-x"
check "refusal leaves no workspace" test "$(rc_of jjq foo workspace root --name 101-x)" = 1
check "unknown repo refused" test "$(rc_of wt create 101-y nope)" = 1
check "dot segment refused" test "$(rc_of wt create 101-z foo/.)" = 1
check "leading dot refused" test "$(rc_of wt create 101-z ./foo)" = 1
check "dot-wrapped unsupported refused" test "$(rc_of wt create 101-z longhorn-manager/.)" = 1
check "two global bases refused" test "$(rc_of wt create 101-z foo --base 'trunk()' --base 'trunk()')" = 2
check "multi-commit base refused" test "$(rc_of wt create 101-z foo --base 'all()')" = 1
check "missing base refused" test "$(rc_of wt create 101-z foo --base nope@upstream)" = 1
check "refused bases create nothing" test ! -e "$W/worktree/101-z"

check "dry-run create" test "$(rc_of wt create 108-dry foo -n)" = 0
check "dry-run creates nothing" test ! -e "$W/worktree/108-dry"

check "second set shares foo" test "$(rc_of wt create poc-beta foo)" = 0
check "two Git worktrees of foo" test "$(git -C "$W/repo/foo" worktree list | grep -c worktree/)" = 2
check "path of member" test "$(wt path poc-beta foo)" = "$W/worktree/poc-beta/foo"
check "path of non-member" test "$(rc_of wt path poc-beta bar)" = 1

# --- status ----------------------------------------------------------------
st() { wt status "$1" --json | jq -r --arg r "$2" ".[] | select(.repo == \$r) | $3"; }
check "fresh status" test "$(st 100-alpha foo '[.commits, .lag, .uncommitted, .unpublished, .merged, .bookmark] | map(tostring) | join(",")')" = "0,0,false,0,no,ok"
M="$W/worktree/100-alpha/foo"
echo work >"$M/work.txt"
check "uncommitted detected" test "$(st 100-alpha foo .uncommitted)" = true
jj --no-pager -R "$M" commit -m "feat: work" >/dev/null 2>&1
check "commit: lag and unpublished" test "$(st 100-alpha foo '[.uncommitted, .commits, .lag, .unpublished] | map(tostring) | join(",")')" = "false,0,1,1"
wt bookmark 100-alpha >/dev/null 2>&1
check "bookmark advances" test "$(st 100-alpha foo '[.commits, .lag] | map(tostring) | join(",")')" = "1,0"
check "list --json" test "$(wt list --json | jq length)" = 2
check "plain status" test "$(st 100-alpha plain '[.commits, .uncommitted, .unpublished] | map(tostring) | join(",")')" = "0,false,0"
check "status json kind" test "$(st 100-alpha plain .kind)" = linked
check "status text kind" grep -q '^100-alpha/foo: kind=linked commits=' <<<"$(wt status 100-alpha 2>/dev/null)"
check "list text kind" grep -q '[[:space:]]foo\[linked\](trunk())' <<<"$(wt list 2>/dev/null)"
check "list --json kind" test "$(wt list --json | jq -r '.[] | select(.key == "100-alpha") | .repos.foo.kind')" = linked

# --- remove guards -----------------------------------------------------------
check "remove refuses unpublished" test "$(rc_of wt remove 100-alpha)" = 1
check "refused remove keeps set" test -d "$M"
jj --no-pager -R "$M" git push --remote origin --bookmark 100-alpha >/dev/null 2>&1
check "pushed: nothing unpublished" test "$(st 100-alpha foo .unpublished)" = 0
echo scratch >"$W/worktree/100-alpha/plain/scratch.txt"
check "remove refuses dirty git member" test "$(rc_of wt remove 100-alpha)" = 1
rm "$W/worktree/100-alpha/plain/scratch.txt"
check "remove 100-alpha" test "$(rc_of wt remove 100-alpha --delete-bookmarks)" = 0
check "set directory gone" test ! -e "$W/worktree/100-alpha"
check "foo workspace gone" test "$(rc_of jjq foo workspace root --name 100-alpha)" = 1
check "unmerged bookmark kept" test -n "$(jjq foo bookmark list 100-alpha)"
check "empty bookmark forgotten" test -z "$(jjq bar bookmark list 100-alpha)"
check "empty git branch deleted" test -z "$(git -C "$W/repo/plain" branch --list 100-alpha)"
check "no stray Git worktrees" test "$(git -C "$W/repo/plain" worktree list | wc -l)" = 1

# --- adopt -----------------------------------------------------------------
check "existing branch needs --adopt" test "$(rc_of wt create 100-alpha foo)" = 1
check "adopt local branch" test "$(rc_of wt create 100-alpha foo --adopt)" = 0
check "adopted member on branch" test "$(jjq foo log --no-graph -r '"100-alpha"@-' -T 'description.first_line()')" = "feat: work"
check "adopted status" test "$(st 100-alpha foo '[.commits, .unpublished] | map(tostring) | join(",")')" = "1,0"
check "remove adopted set" test "$(rc_of wt remove 100-alpha)" = 0
jjq foo bookmark forget 100-alpha >/dev/null 2>&1
check "adopt from origin" test "$(rc_of wt create 100-alpha foo --adopt)" = 0
check "local branch tracked again" test -n "$(jjq foo bookmark list 100-alpha)"
check "remove origin-adopted set" test "$(rc_of wt remove 100-alpha)" = 0
check "adopt without branch refused" test "$(rc_of wt create 111-none foo --adopt)" = 1

# --- bases -----------------------------------------------------------------
check "release suffix set" test "$(rc_of wt create 103-fix-v1.13.x foo)" = 0
check "release base" test "$(manifest 103-fix-v1.13.x .repos.foo.base)" = "v1.13.x@upstream"
check "release base commit" test "$(manifest 103-fix-v1.13.x .repos.foo.base_commit)" = "$(git -C "$W/repo/foo" rev-parse upstream/v1.13.x)"
check "per-repo base" test "$(rc_of wt create 104-o foo bar --base bar=v1.13.x@upstream)" = 0
check "per-repo base recorded" test "$(manifest 104-o '[.repos.foo.base, .repos.bar.base] | join(",")')" = "trunk(),v1.13.x@upstream"

# --- drop / add ------------------------------------------------------------
check "drop bar" test "$(rc_of wt drop 104-o bar)" = 0
check "drop updates manifest" test "$(manifest 104-o '.repos | keys | join(",")')" = foo
check "dropped workspace gone" test "$(rc_of jjq bar workspace root --name 104-o)" = 1
check "re-add needs --adopt (branch kept)" test "$(rc_of wt add 104-o bar)" = 1
check "add bar back with --adopt" test "$(rc_of wt add 104-o bar --adopt)" = 0
check "add updates manifest" test "$(manifest 104-o '.repos | keys | join(",")')" = bar,foo

# --- merged detection --------------------------------------------------------
B="$W/worktree/103-fix-v1.13.x/foo"
echo fix >"$B/fix.txt"
jj --no-pager -R "$B" commit -m "fix: backport" >/dev/null 2>&1
wt bookmark 103-fix-v1.13.x >/dev/null 2>&1
git -C "$W/repo/foo" push -q upstream 103-fix-v1.13.x:v1.13.x
jjq foo git fetch --remote upstream >/dev/null 2>&1
check "merge into upstream detected" test "$(st 103-fix-v1.13.x foo '[.merged, .unpublished] | map(tostring) | join(",")')" = "upstream,0"
check "remove merged set" test "$(rc_of wt remove 103-fix-v1.13.x --delete-bookmarks)" = 0
check "merged bookmark forgotten" test -z "$(jjq foo bookmark list 103-fix-v1.13.x)"

PB="$W/worktree/poc-beta/foo"
echo beta >"$PB/beta.txt"
jj --no-pager -R "$PB" commit -m "feat: beta" >/dev/null 2>&1
wt bookmark poc-beta >/dev/null 2>&1
jj --no-pager -R "$PB" git push --remote origin --bookmark poc-beta >/dev/null 2>&1
url=$(git -C "$W/repo/foo" remote get-url upstream)
git -C "$W/repo/foo" remote set-url upstream https://github.com/longhorn/foo.git
check "merged PR via --remote" test "$(wt status poc-beta --remote --json | jq -r '.[0].merged')" = pr
git -C "$W/repo/foo" remote set-url upstream "$url"

# --- prune -----------------------------------------------------------------
check "create 106-p" test "$(rc_of wt create 106-p foo)" = 0
rm -rf "$W/worktree/106-p/foo"
mkdir -p "$W/worktree/junk"
git -C "$W/repo/foo" worktree add -q --detach "$TEMP/outside"
rm -rf "$TEMP/outside"
jj --no-pager -R "$W/repo/foo" workspace add --name stray "$W/worktree/junk/foo" >/dev/null 2>&1
prune_out=$(wt prune 2>&1)
check "prune reports stray workspace" grep -q "workspace 'stray' at worktree/junk/foo is not listed" <<<"$prune_out"
check "prune reports dir without manifest" grep -q "worktree/junk: directory without worktree.json" <<<"$prune_out"
check "prune reports gone member" grep -q "106-p/foo: directory is gone" <<<"$prune_out"
check "prune report keeps manifest" test "$(rc_of wt prune)" = 0
check "prune report changes nothing" test "$(manifest 106-p '.repos | keys | join(",")')" = foo
check "prune --apply" test "$(rc_of wt prune --apply)" = 0
check "prune dropped member" test "$(manifest 106-p '.repos | length')" = 0
check "prune forgot workspace" test "$(rc_of jjq foo workspace root --name 106-p)" = 1
check "prune cleared set entries" test -z "$(git -C "$W/repo/foo" worktree list | grep "$W/worktree" | grep prunable || true)"
check "prune left outside entry alone" test -n "$(git -C "$W/repo/foo" worktree list | grep "$TEMP/outside" | grep prunable || true)"
check "prune kept junk dir" test -d "$W/worktree/junk"
check "prune kept stray workspace" test "$(rc_of jjq foo workspace root --name stray)" = 0
check "linked-only prune reports no unlisted directory" test -z "$(grep 'the manifest does not list' <<<"$prune_out" || true)"
check "linked-only prune reports no jj repo config directory" test -z "$(grep 'jj repo config directory' <<<"$prune_out" || true)"
jj --no-pager -R "$W/repo/foo" workspace remove stray >/dev/null 2>&1
rmdir "$W/worktree/junk"
check "remove empty set" test "$(rc_of wt remove 106-p)" = 0

# --- leftovers and archive ----------------------------------------------------
check "create 109-l" test "$(rc_of wt create 109-l foo)" = 0
echo note >"$W/worktree/109-l/notes.txt"
check "remove with leftovers" test "$(rc_of wt remove 109-l)" = 0
check "leftover kept" test -f "$W/worktree/109-l/notes.txt"
check "leftover set has no manifest" test ! -e "$W/worktree/109-l/worktree.json"
rm -r "$W/worktree/109-l"
check "create 110-arch" test "$(rc_of wt create 110-arch foo)" = 0
check "remove --archive" test "$(rc_of wt remove 110-arch --archive)" = 0
check "manifest archived" test -f "$W/ticket/lh-110-archive_me/worktree-110-arch.json"
check "archive keeps members" test "$(jq -r '.repos | keys | join(",")' "$W/ticket/lh-110-archive_me/worktree-110-arch.json")" = foo

# --- dry-run removal -----------------------------------------------------------
check "create 112-dry" test "$(rc_of wt create 112-dry foo bar)" = 0
check "drop -n" test "$(rc_of wt drop 112-dry bar -n)" = 0
check "remove -n" test "$(rc_of wt remove 112-dry -n --delete-bookmarks)" = 0
check "dry-run kept members" test "$(manifest 112-dry '.repos | keys | join(",")')" = bar,foo
check "dry-run kept workspace" test "$(rc_of jjq bar workspace root --name 112-dry)" = 0
check "dry-run kept bookmark" test -n "$(jjq bar bookmark list 112-dry)"
check "drop duplicate refused" test "$(rc_of wt drop 112-dry bar bar)" = 1
check "remove 112-dry" test "$(rc_of wt remove 112-dry --delete-bookmarks)" = 0

# --- forced removal keeps work -------------------------------------------------
check "create 120-force" test "$(rc_of wt create 120-force foo plain)" = 0
echo forced >"$W/worktree/120-force/foo/forced.txt"
echo forced >"$W/worktree/120-force/plain/forced.txt"
check "dirty set refused" test "$(rc_of wt remove 120-force)" = 1
check "forced remove" test "$(rc_of wt remove 120-force --force)" = 0
check "jj kept forced work as a commit" test -n "$(jjq foo log --no-graph -r 'all() & files(root:"forced.txt")' -T 'commit_id')"
check "git stashed forced work" test -n "$(git -C "$W/repo/plain" stash list | grep 'worktree.sh remove 120-force')"

# --- Git-only member: commits, bookmark, drop -----------------------------------
check "create 122-g" test "$(rc_of wt create 122-g plain foo)" = 0
G="$W/worktree/122-g/plain"
commit_file "$G" g.txt g "feat: git work"
check "git member commits" test "$(st 122-g plain '[.commits, .unpublished] | map(tostring) | join(",")')" = "1,1"
check "bookmark skips git member" test "$(rc_of wt bookmark 122-g)" = 0
check "drop unpublished git member refused" test "$(rc_of wt drop 122-g plain --delete-bookmarks)" = 1
check "forced drop of git member" test "$(rc_of wt drop 122-g plain --force --delete-bookmarks)" = 0
check "unmerged git branch kept" test -n "$(git -C "$W/repo/plain" branch --list 122-g)"
git -C "$W/repo/plain" branch -q -D 122-g

# --- lock contention -------------------------------------------------------------
( flock -n 9 && sleep 3 ) 9>"$W/worktree/122-g/.lock" &
locker=$!
sleep 0.5
check "busy set refused" test "$(rc_of wt bookmark 122-g)" = 1
check "busy set refused for remove" test "$(rc_of wt remove 122-g)" = 1
wait "$locker"
check "remove 122-g" test "$(rc_of wt remove 122-g --delete-bookmarks)" = 0

# --- a base that moves onto the work does not count as merged --------------------
jjq foo bookmark create movable -r 'master@upstream' >/dev/null
check "create 124-mv on a local base" test "$(rc_of wt create 124-mv foo --base movable)" = 0
MV="$W/worktree/124-mv/foo"
echo mv >"$MV/mv.txt"
jj --no-pager -R "$MV" commit -m "feat: mv" >/dev/null 2>&1
wt bookmark 124-mv >/dev/null 2>&1
jjq foo bookmark set movable -r 'bookmarks(exact:"124-mv")' >/dev/null
check "moved base: not merged, not at base" test "$(st 124-mv foo '[.merged, .at_base, .commits] | map(tostring) | join(",")')" = "no,false,0"
check "forced remove 124-mv" test "$(rc_of wt remove 124-mv --force --delete-bookmarks)" = 0
check "branch with work kept despite moved base" test -n "$(jjq foo bookmark list 124-mv)"
jjq foo bookmark forget 124-mv movable >/dev/null

# --- version 1 manifest ------------------------------------------------------
to_v1() { # key: rewrite the manifest as version 1, without kind
  local m="$W/worktree/$1/worktree.json"
  jq '.version = 1 | .repos |= map_values(del(.kind))' "$m" >"$m.tmp" && mv "$m.tmp" "$m"
}
check "create 130-v1" test "$(rc_of wt create 130-v1 foo bar)" = 0
to_v1 130-v1
check "v1 status reads linked" test "$(st 130-v1 foo '[.kind, .commits, .uncommitted, .bookmark, .error] | map(tostring) | join(",")')" = "linked,0,false,ok,null"
check "v1 status text reads linked" grep -q '^130-v1/bar: kind=linked ' <<<"$(wt status 130-v1 2>/dev/null)"
check "v1 list --json reads linked" test "$(wt list --json | jq -r '.[] | select(.key == "130-v1") | [.repos[].kind] | join(",")')" = linked,linked
check "v1 manifest not rewritten by reads" test "$(manifest 130-v1 '[.version, (.repos.foo | has("kind"))] | map(tostring) | join(",")')" = "1,false"
check "v1 add plain" test "$(rc_of wt add 130-v1 plain)" = 0
check "add to v1 writes version 2, members linked" test "$(manifest 130-v1 '[.version, (.repos[].kind)] | map(tostring) | join(",")')" = "2,linked,linked,linked"
to_v1 130-v1
check "v1 drop bar" test "$(rc_of wt drop 130-v1 bar --delete-bookmarks)" = 0
check "v1 drop updates manifest" test "$(manifest 130-v1 '.repos | keys | join(",")')" = foo,plain
check "drop from v1 writes version 2" test "$(manifest 130-v1 '[.version, .repos.foo.kind] | map(tostring) | join(",")')" = "2,linked"
check "v1 dropped workspace gone" test "$(rc_of jjq bar workspace root --name 130-v1)" = 1
to_v1 130-v1
rm -rf "$W/worktree/130-v1/plain"
check "v1 prune --apply" test "$(rc_of wt prune --apply)" = 0
check "v1 prune dropped member" test "$(manifest 130-v1 '.repos | keys | join(",")')" = foo
git -C "$W/repo/plain" branch -q -D 130-v1
to_v1 130-v1
m130="$W/worktree/130-v1/worktree.json"
jq '.repos.foo.kind = "bogus"' "$m130" >"$m130.tmp" && mv "$m130.tmp" "$m130"
check "unknown kind is a status error" test "$(st 130-v1 foo '.error != null')" = true
check "unknown kind refuses forced remove" test "$(rc_of wt remove 130-v1 --force)" = 1
check "refused unknown kind keeps member" test -d "$W/worktree/130-v1/foo"
jq '.repos.foo.kind = ""' "$m130" >"$m130.tmp" && mv "$m130.tmp" "$m130"
check "empty kind is a status error" test "$(st 130-v1 foo '.error != null')" = true
to_v1 130-v1
check "v1 remove" test "$(rc_of wt remove 130-v1 --delete-bookmarks)" = 0
check "v1 set gone" test ! -e "$W/worktree/130-v1"
check "v1 workspace gone" test "$(rc_of jjq foo workspace root --name 130-v1)" = 1

# --- repos -----------------------------------------------------------------
check "repos marks unsupported" test "$(wt repos --json | jq -r '.[] | select(.repo == "longhorn-manager") | .supported')" = false
check "repos fix hint" test -n "$(wt repos --json | jq -r '.[] | select(.repo == "longhorn-manager") | .fix_commit_on_trunk // empty')"
make_jj_repo longhorn-engine master
seed="$TEMP/seed-longhorn-engine"
commit_file "$seed" fix.txt fix "fix(build): pass version via build args

longhorn/longhorn-14427"
git -C "$seed" push -q "$TEMP/up-longhorn-engine.git" master
jj -R "$W/repo/longhorn-engine" git fetch --remote upstream >/dev/null 2>&1
check "repos fix hint, commit form" test -n "$(wt repos --json | jq -r '.[] | select(.repo == "longhorn-engine") | .fix_commit_on_trunk // empty')"
check "repos marks supported" test "$(wt repos --json | jq -r '.[] | select(.repo == "foo") | .supported')" = true
check "repos kind of supported repo" test "$(wt repos --json | jq -r '.[] | select(.repo == "foo") | .kind')" = linked

# --- final state -------------------------------------------------------------
check "remaining sets" test "$(wt list --json | jq -r 'map(.key) | sort | join(",")')" = "104-o,poc-beta"
check "remove 104-o" test "$(rc_of wt remove 104-o)" = 0
check "remove poc-beta" test "$(rc_of wt remove poc-beta --delete-bookmarks)" = 0
check "only default workspaces left" test "$(jjq foo workspace list -T 'name ++ "\n"')" = default

# --- clone members -------------------------------------------------------------
# After the final state; the section "clone member removal" removes these
# sets.
cjq() { local d=$1; shift; jj --no-pager --color=never -R "$d" --ignore-working-copy "$@" 2>/dev/null; }
LM="$W/repo/longhorn-manager"
cfg_dirs() { find "$XDG_CONFIG_HOME/jj/repos" -mindepth 1 -maxdepth 1 -type d | wc -l; }
git -C "$LM" config remote.upstream.gh-resolved base
jjq longhorn-manager bookmark create lmlocal -r 'master@upstream' >/dev/null
check "repos kind of unsupported repo" test "$(wt repos --json | jq -r '.[] | select(.repo == "longhorn-manager") | .kind')" = clone

dirs_before=$(cfg_dirs)
dry_out=$(wt create 140-cl foo longhorn-manager -n 2>&1) && dry_rc=0 || dry_rc=$?
check "dry-run clone create" test "$dry_rc" = 0
check "dry-run shows the clone steps" grep -q 'DRY-RUN.*git clone --quiet --local --no-checkout' <<<"$dry_out"
check "dry-run shows the jj init" grep -q 'DRY-RUN.*jj .*git init --colocate' <<<"$dry_out"
check "dry-run clone creates nothing" test ! -e "$W/worktree/140-cl"
check "dry-run clone leaves no jj config" test "$(cfg_dirs)" = "$dirs_before"

create_out=$(wt create 140-cl foo longhorn-manager 2>&1) && create_rc=0 || create_rc=$?
check "create with a clone member" test "$create_rc" = 0
check "warning names the clone member" grep -q 'WARN.*longhorn-manager: joins .140-cl. as a clone member' <<<"$create_out"
check "manifest kind per member" test "$(manifest 140-cl '[.version, .repos.foo.kind, .repos["longhorn-manager"].kind, .repos["longhorn-manager"].vcs] | map(tostring) | join(",")')" = "2,linked,clone,jj"
C="$W/worktree/140-cl/longhorn-manager"
check "clone .git is a directory" test -d "$C/.git"
check "clone has no alternates" test ! -e "$C/.git/objects/info/alternates"
check "clone upstream URL" test "$(git -C "$C" remote get-url upstream)" = "$(git -C "$LM" remote get-url upstream)"
check "clone origin URL" test "$(git -C "$C" remote get-url origin)" = "$(git -C "$LM" remote get-url origin)"
check "clone has no copied refs" test -z "$(git -C "$C" for-each-ref --format='%(refname)' refs/remotes/origin/ refs/heads/lmlocal refs/heads/master)"
check "clone gh-resolved copied" test "$(git -C "$C" config --get remote.upstream.gh-resolved)" = base
check "clone jj config copied" test "$(cjq "$C" config list --repo git.fetch)" = "$(jjq longhorn-manager config list --repo git.fetch)"
check "clone trunk() is the upstream trunk" test "$(cjq "$C" log --no-graph -r 'trunk()' -T commit_id)" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
check "clone bookmark at base commit" test "$(cjq "$C" log --no-graph -r 'bookmarks(exact:"140-cl")' -T commit_id)" = "$(manifest 140-cl '.repos["longhorn-manager"].base_commit')"
check "clone base commit is upstream trunk" test "$(manifest 140-cl '.repos["longhorn-manager"].base_commit')" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
check "canonical has no clone bookmark" test -z "$(jjq longhorn-manager bookmark list 140-cl)"
check "clone files checked out" test -f "$C/fix.txt"

check "fresh clone status" test "$(st 140-cl longhorn-manager '[.kind, .commits, .lag, .uncommitted, .unpublished, .at_base, .merged, .bookmark, .error] | map(tostring) | join(",")')" = "clone,0,0,false,0,true,no,ok,null"
check "clone status text kind" grep -q '^140-cl/longhorn-manager: kind=clone commits=0 ' <<<"$(wt status 140-cl 2>/dev/null)"
check "list text clone kind" grep -q '[[:space:]]longhorn-manager\[clone\](trunk())' <<<"$(wt list 2>/dev/null)"
echo clone >"$C/clone.txt"
check "clone uncommitted detected" test "$(st 140-cl longhorn-manager .uncommitted)" = true
jj --no-pager -R "$C" commit -m "feat: clone work" >/dev/null 2>&1
check "clone commit: lag and unpublished" test "$(st 140-cl longhorn-manager '[.uncommitted, .commits, .lag, .unpublished] | map(tostring) | join(",")')" = "false,0,1,1"
check "bookmark in clone member" test "$(rc_of wt bookmark 140-cl longhorn-manager)" = 0
check "clone bookmark advances" test "$(st 140-cl longhorn-manager '[.commits, .lag, .at_base] | map(tostring) | join(",")')" = "1,0,false"
check "clone branch on the work" test "$(cjq "$C" log --no-graph -r 'bookmarks(exact:"140-cl")' -T 'description.first_line()')" = "feat: clone work"
jj --no-pager -R "$C" git push --remote origin --bookmark 140-cl >/dev/null 2>&1
check "clone pushed: nothing unpublished" test "$(st 140-cl longhorn-manager .unpublished)" = 0
git -C "$C" push -q upstream 140-cl:refs/heads/clone-merged
jj --no-pager -R "$C" git fetch --remote upstream >/dev/null 2>&1
check "clone merge into upstream detected" test "$(st 140-cl longhorn-manager .merged)" = upstream

check "prune --apply with a clone member" test "$(rc_of wt prune --apply)" = 0
check "prune keeps the clone member" test "$(manifest 140-cl '.repos | keys | join(",")')" = foo,longhorn-manager

# Branch checks and --adopt.
jjq longhorn-manager bookmark create 141-cx -r 'master@upstream' >/dev/null
check "clone refuses an existing local branch" test "$(rc_of wt create 141-cx longhorn-manager)" = 1
check "adopt local branch into a clone" test "$(rc_of wt create 141-cx longhorn-manager --adopt)" = 0
check "adopted clone on the branch" test "$(cjq "$W/worktree/141-cx/longhorn-manager" log --no-graph -r 'bookmarks(exact:"141-cx")' -T commit_id)" = "$(git -C "$LM" rev-parse refs/heads/141-cx)"
seed="$TEMP/seed-longhorn-manager"
git -C "$seed" checkout -q -b 142-co
commit_file "$seed" co.txt co "feat: pushed earlier"
git -C "$seed" push -q "$TEMP/fork-longhorn-manager.git" 142-co
git -C "$seed" checkout -q master
jjq longhorn-manager git fetch --remote origin >/dev/null
check "clone refuses a branch on origin" test "$(rc_of wt create 142-co longhorn-manager)" = 1
check "adopt origin branch into a clone" test "$(rc_of wt create 142-co longhorn-manager --adopt)" = 0
CO="$W/worktree/142-co/longhorn-manager"
check "clone tracks origin branch" grep -q '@origin' <<<"$(cjq "$CO" bookmark list --tracked 142-co)"
check "adopted clone status" test "$(st 142-co longhorn-manager '[.commits, .unpublished, .uncommitted] | map(tostring) | join(",")')" = "1,0,false"
git -C "$seed" checkout -q -b 152-bh
commit_file "$seed" bh.txt bh "feat: bh on origin"
git -C "$seed" push -q "$TEMP/fork-longhorn-manager.git" 152-bh
git -C "$seed" checkout -q master
jjq longhorn-manager git fetch --remote origin >/dev/null
jjq longhorn-manager bookmark set 152-bh -r 'master@upstream' --allow-backwards >/dev/null 2>&1
check "adopt a local branch behind origin" test "$(rc_of wt create 152-bh longhorn-manager --adopt)" = 0
check "adopted clone keeps the local position" test "$(cjq "$W/worktree/152-bh/longhorn-manager" log --no-graph -r 'bookmarks(exact:"152-bh")' -T commit_id)" = "$(git -C "$LM" rev-parse refs/heads/152-bh)"
git -C "$seed" checkout -q -b 155-nt
commit_file "$seed" nt.txt nt "feat: nt on origin"
git -C "$seed" push -q "$TEMP/fork-longhorn-manager.git" 155-nt
git -C "$seed" checkout -q master
jjq longhorn-manager git fetch --remote origin >/dev/null
jjq longhorn-manager bookmark set 155-nt -r 'master@upstream' --allow-backwards >/dev/null 2>&1
jjq longhorn-manager config unset --repo remotes.origin.auto-track-bookmarks
check "adopt behind origin without auto-track" test "$(rc_of wt create 155-nt longhorn-manager --adopt)" = 0
jjq longhorn-manager config set --repo remotes.origin.auto-track-bookmarks '"*"'
check "adopted clone keeps the local position without auto-track" test "$(cjq "$W/worktree/155-nt/longhorn-manager" log --no-graph -r 'bookmarks(exact:"155-nt")' -T commit_id)" = "$(git -C "$LM" rev-parse refs/heads/155-nt)"
check "adopted clone tracks origin without auto-track" grep -q '@origin' <<<"$(cjq "$W/worktree/155-nt/longhorn-manager" bookmark list --tracked 155-nt)"
git -C "$LM" branch -q 153-gb master
check "clone refuses a Git branch that jj has not imported" test "$(rc_of wt create 153-gb longhorn-manager)" = 1

# add, and a failure in the middle of the clone.
check "create 143-add" test "$(rc_of wt create 143-add foo)" = 0
check "add a clone member" test "$(rc_of wt add 143-add longhorn-manager)" = 0
check "added member is a clone" test "$(manifest 143-add '[.repos.foo.kind, .repos["longhorn-manager"].kind] | join(",")')" = linked,clone
check "added clone .git is a directory" test -d "$W/worktree/143-add/longhorn-manager/.git"
dirs_before=$(cfg_dirs)
check "clone base missing in the clone fails" test "$(rc_of wt create 144-fail foo longhorn-manager --base longhorn-manager=lmlocal)" != 0
check "failed clone leaves no directory" test ! -e "$W/worktree/144-fail/longhorn-manager"
check "failed clone leaves no jj config" test "$(cfg_dirs)" = "$dirs_before"
check "failed clone: manifest lists existing members" test "$(manifest 144-fail '.repos | keys | join(",")')" = foo
rm -rf "$W/worktree/143-add/foo"
wt prune --apply >/dev/null 2>&1
check "prune drops the gone linked member of a set with a clone" test "$(manifest 143-add '.repos | keys | join(",")')" = longhorn-manager
check "prune clears the Git worktree entry of that set" test "$(git -C "$W/repo/foo" worktree list --porcelain | grep -c "worktree/143-add/foo" || true)" = 0

# Remotes: push URLs, and a canonical trunk() alias on another remote.
git -C "$LM" config remote.origin.pushurl "$TEMP/push-longhorn-manager.git"
check "create 149-pu" test "$(rc_of wt create 149-pu longhorn-manager)" = 0
git -C "$LM" config --unset remote.origin.pushurl
check "clone push URL copied" test "$(git -C "$W/worktree/149-pu/longhorn-manager" remote get-url --push origin)" = "$TEMP/push-longhorn-manager.git"
check "create logs no remote URL" test -z "$(wt create 149-pv longhorn-manager -n 2>&1 | grep "$TEMP/fork-longhorn-manager.git" || true)"
jjq longhorn-manager config set --repo 'revset-aliases."trunk()"' 'master@origin'
check "create 148-al" test "$(rc_of wt create 148-al longhorn-manager)" = 0
jjq longhorn-manager config set --repo 'revset-aliases."trunk()"' 'master@upstream'
check "clone trunk() on upstream" test "$(cjq "$W/worktree/148-al/longhorn-manager" config list --repo 'revset-aliases."trunk()"')" = 'revset-aliases."trunk()" = "master@upstream"'
check "clone base on upstream trunk" test "$(manifest 148-al '.repos["longhorn-manager"].base_commit')" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
lm_cfg=$(jj --no-pager -R "$LM" --ignore-working-copy config path --repo)
cp "$lm_cfg" "$TEMP/lm-config.bak"
printf '[revset-aliases]\n"trunk()" = '"'"'master@origin'"'"'\n' >"$lm_cfg"
check "create with a single-quoted alias" test "$(rc_of wt create 148-sq longhorn-manager)" = 0
check "single-quoted alias moved to upstream" test "$(cjq "$W/worktree/148-sq/longhorn-manager" config list --repo 'revset-aliases."trunk()"' -T 'value.as_string()')" = master@upstream
printf '[revset-aliases]\n"trunk()" = "latest(master@origin)"\n' >"$lm_cfg"
check "create with an unresolved complex alias" test "$(rc_of wt create 148-cx longhorn-manager --base master@upstream)" = 0
check "unresolved complex alias replaced" test "$(cjq "$W/worktree/148-cx/longhorn-manager" log --no-graph -r 'trunk()' -T commit_id)" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
cp "$TEMP/lm-config.bak" "$lm_cfg"
git -C "$LM" config --add remote.origin.url "$TEMP/backup-longhorn-manager.git"
check "create 148-mu" test "$(rc_of wt create 148-mu longhorn-manager)" = 0
git -C "$LM" config --unset remote.origin.url "$TEMP/backup-longhorn-manager.git"
check "clone keeps every origin URL in order" test "$(git -C "$W/worktree/148-mu/longhorn-manager" config --get-all remote.origin.url | paste -sd ' ' -)" = "$TEMP/fork-longhorn-manager.git $TEMP/backup-longhorn-manager.git"

# status: --remote reads the clone's upstream; a missing clone is an error.
check "create poc-beta with a clone" test "$(rc_of wt create poc-beta longhorn-manager)" = 0
PC="$W/worktree/poc-beta/longhorn-manager"
echo pb >"$PC/pb.txt"
jj --no-pager -R "$PC" commit -m "feat: pb" >/dev/null 2>&1
wt bookmark poc-beta >/dev/null 2>&1
git -C "$PC" remote set-url upstream https://github.com/longhorn/longhorn-manager.git
check "clone merged PR via --remote" test "$(wt status poc-beta --remote --json | jq -r '.[0].merged')" = pr
mv "$W/worktree/poc-beta/longhorn-manager" "$TEMP/pc-aside"
check "missing clone is a status error" test "$(st poc-beta longhorn-manager '[.present, .bookmark, (.error != null)] | map(tostring) | join(",")')" = "false,unknown,true"
mv "$TEMP/pc-aside" "$W/worktree/poc-beta/longhorn-manager"
mv "$PC/.git" "$TEMP/pc-git-aside"
check "clone without .git is a status error" test "$(st poc-beta longhorn-manager '[.bookmark, (.error != null)] | map(tostring) | join(",")')" = "unknown,true"
mv "$TEMP/pc-git-aside" "$PC/.git"

# A canonical checkout without a jj repo config file.
lm_cfg=$(jj --no-pager -R "$LM" --ignore-working-copy config path --repo)
mv "$lm_cfg" "$TEMP/lm-config.toml"
check "clone without canonical jj config" test "$(rc_of wt create 145-nc longhorn-manager)" = 0
mv "$TEMP/lm-config.toml" "$lm_cfg"
NC="$W/worktree/145-nc/longhorn-manager"
check "clone trunk() alias replaced" test "$(cjq "$NC" config list --repo 'revset-aliases."trunk()"')" = 'revset-aliases."trunk()" = "master@upstream"'
check "clone without config: no git.fetch" test -z "$(cjq "$NC" config list --repo git.fetch)"

# A Git-only clone member.
make_upstream cli master
git clone -q --origin upstream "$TEMP/up-cli.git" "$W/repo/cli"
git -C "$W/repo/cli" remote add origin "$TEMP/fork-cli.git"
check "create Git-only clone" test "$(rc_of wt create 146-gc cli)" = 0
GC="$W/worktree/146-gc/cli"
check "Git-only clone kind and vcs" test "$(manifest 146-gc '[.repos.cli.kind, .repos.cli.vcs] | join(",")')" = clone,git
check "Git-only clone has no jj" test ! -e "$GC/.jj"
check "Git-only clone on branch" test "$(git -C "$GC" symbolic-ref --short HEAD)" = 146-gc
check "Git-only clone has no copied refs" test -z "$(git -C "$GC" for-each-ref --format='%(refname)' refs/remotes/origin/ refs/heads/master)"
check "Git-only clone status" test "$(st 146-gc cli '[.kind, .commits, .uncommitted, .unpublished, .at_base] | map(tostring) | join(",")')" = "clone,0,false,0,true"
commit_file "$GC" g.txt g "feat: git clone work"
check "Git-only clone commits" test "$(st 146-gc cli '[.commits, .unpublished] | map(tostring) | join(",")')" = "1,1"
CLI="$W/repo/cli"
git -C "$CLI" branch -q 147-ga upstream/master
git -C "$CLI" push -q origin 147-ga
git -C "$CLI" push -q origin upstream/master:refs/heads/147-gb
git -C "$CLI" fetch -q origin
check "adopt Git-only local branch" test "$(rc_of wt create 147-ga cli --adopt)" = 0
check "Git-only adopted branch tracks origin" test "$(git -C "$W/worktree/147-ga/cli" rev-parse --abbrev-ref '147-ga@{upstream}')" = origin/147-ga
dry_gb=$(wt create 147-gb cli --adopt -n 2>&1)
check "dry-run plans the origin checkout" grep -q "DRY-RUN.*checkout --quiet --track -b 147-gb origin/147-gb" <<<"$dry_gb"
check "adopt Git-only origin branch" test "$(rc_of wt create 147-gb cli --adopt)" = 0
check "Git-only origin branch tracked" test "$(git -C "$W/worktree/147-gb/cli" rev-parse --abbrev-ref '147-gb@{upstream}')" = origin/147-gb

# A repository with Git alternates cannot be a clone member.
make_upstream types master
git clone -q --origin upstream "$TEMP/up-types.git" "$W/repo/types"
echo "$TEMP/up-types.git/objects" >"$W/repo/types/.git/objects/info/alternates"
check "alternates refused" test "$(rc_of wt create 150-alt types)" = 1
check "alternates refusal creates nothing" test ! -e "$W/worktree/150-alt"

# Nested member paths with a clone member; a relative remote URL.
git init -q "$W/repo/cli/sub"
commit_file "$W/repo/cli/sub" s.txt s "init"
nested_out=$(wt create 151-n cli cli/sub 2>&1) && nested_rc=0 || nested_rc=$?
check "nested clone member refused" test "$nested_rc" = 1
check "nested refusal names the clone" grep -q 'a clone member cannot hold or sit inside another member' <<<"$nested_out"
check "nested refusal creates nothing" test ! -e "$W/worktree/151-n"
rm -rf "$W/repo/cli/sub"
git -C "$W/repo/cli" remote set-url upstream ../../../up-cli.git
check "create with a relative upstream URL" test "$(rc_of wt create 154-rel cli)" = 0
check "relative URL made absolute" test "$(git -C "$W/worktree/154-rel/cli" remote get-url upstream)" = "$TEMP/up-cli.git"
git -C "$W/repo/cli" remote set-url upstream "$TEMP/up-cli.git"
git config --global url."$TEMP/".insteadOf gh/
git -C "$W/repo/cli" remote set-url upstream gh/up-cli.git
check "create with an insteadOf upstream URL" test "$(rc_of wt create 156-io cli)" = 0
check "clone has the URL that Git uses" test "$(git -C "$W/worktree/156-io/cli" remote get-url upstream)" = "$TEMP/up-cli.git"
git -C "$W/repo/cli" remote set-url upstream "$TEMP/up-cli.git"
git config --global --unset url."$TEMP/".insteadOf

# --- clone member removal -------------------------------------------------------
lm_bm() { jjq longhorn-manager log --no-graph -r "bookmarks(exact:\"$1\")" -T 'commit_id ++ "\n"'; }
cfg_of() { dirname "$(jj --no-pager -R "$1" --ignore-working-copy config path --repo 2>/dev/null)"; }
clone_commit() { # dir file message: commit a file in a jj clone member
  echo "$2" >"$1/$2"
  jj --no-pager -R "$1" commit -m "$3" >/dev/null 2>&1
}

# Guards, then a removal after a push.
check "create 160-rm" test "$(rc_of wt create 160-rm foo longhorn-manager)" = 0
RM="$W/worktree/160-rm/longhorn-manager"
clone_commit "$RM" rm.txt "feat: rm work"
wt bookmark 160-rm >/dev/null 2>&1
rm_out=$(wt remove 160-rm 2>&1) && rm_rc=0 || rm_rc=$?
check "remove refuses unpublished clone work" test "$rm_rc" = 1
check "refusal names the clone member" grep -q 'longhorn-manager: uncommitted=no unpublished=1' <<<"$rm_out"
check "refused clone removal keeps the clone" test -d "$RM/.git"
check "refused clone removal keeps the linked member" test "$(rc_of jjq foo workspace root --name 160-rm)" = 0
echo dirty >"$RM/dirty.txt"
check "remove refuses uncommitted clone work" grep -q 'longhorn-manager: uncommitted=yes' <<<"$(wt remove 160-rm 2>&1)"
rm "$RM/dirty.txt"
jj --no-pager -R "$RM" git push --remote origin --bookmark 160-rm >/dev/null 2>&1
rm_commit=$(cjq "$RM" log --no-graph -r 'bookmarks(exact:"160-rm")' -T commit_id)
rm_cfg=$(cfg_of "$RM")
check "clone has a jj config directory" test -d "$rm_cfg"
dry_rm=$(wt remove 160-rm -n 2>&1) && dry_rc=0 || dry_rc=$?
check "dry-run clone remove" test "$dry_rc" = 0
check "dry-run shows the fetch-back" grep -q "DRY-RUN.*fetch --quiet --no-tags $RM refs/worktree-sh/key:refs/heads/160-rm" <<<"$dry_rm"
check "dry-run keeps the clone" test -d "$RM/.git"
check "dry-run fetches nothing back" test -z "$(lm_bm 160-rm)"
check "dry-run makes no Git branch" test "$(rc_of git -C "$LM" show-ref --exists refs/heads/160-rm)" = 2
check "dry-run writes no fetch-back ref" test -z "$(git -C "$RM" for-each-ref refs/worktree-sh/)"
check "remove after push" test "$(rc_of wt remove 160-rm --delete-bookmarks)" = 0
check "removed clone directory gone" test ! -e "$RM"
check "removed set gone" test ! -e "$W/worktree/160-rm"
check "branch fetched back into canonical" test "$(lm_bm 160-rm)" = "$rm_commit"
check "clone jj config directory deleted" test ! -e "$rm_cfg"
check "canonical jj config directory kept" test -f "$(jj --no-pager -R "$LM" --ignore-working-copy config path --repo)"
jjq longhorn-manager bookmark forget 160-rm >/dev/null

# --delete-bookmarks forgets a fetched-back branch at its base.
check "create 161-db" test "$(rc_of wt create 161-db longhorn-manager)" = 0
check "remove at base with --delete-bookmarks" test "$(rc_of wt remove 161-db --delete-bookmarks)" = 0
check "fetched-back branch at base forgotten" test -z "$(jjq longhorn-manager bookmark list 161-db)"
check "create 161-kb" test "$(rc_of wt create 161-kb longhorn-manager)" = 0
check "remove at base without --delete-bookmarks" test "$(rc_of wt remove 161-kb)" = 0
check "fetched-back branch at base kept" test "$(lm_bm 161-kb)" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
jjq longhorn-manager bookmark forget 161-kb >/dev/null

# --force keeps uncommitted work as <key>-wip.
check "create 162-fw" test "$(rc_of wt create 162-fw longhorn-manager)" = 0
FW="$W/worktree/162-fw/longhorn-manager"
clone_commit "$FW" fw.txt "feat: fw work"
wt bookmark 162-fw >/dev/null 2>&1
echo wip >"$FW/wip.txt"
check "dirty clone refused" test "$(rc_of wt remove 162-fw)" = 1
jjq longhorn-manager bookmark create 162-fw-wip -r 'master@upstream' >/dev/null
check "existing other wip branch refused" test "$(rc_of wt remove 162-fw --force)" = 1
check "refused wip keeps the clone" test -d "$FW/.git"
check "refused wip keeps the other branch" test "$(lm_bm 162-fw-wip)" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
jjq longhorn-manager bookmark forget 162-fw-wip >/dev/null
fw_out=$(wt remove 162-fw --force 2>&1) && fw_rc=0 || fw_rc=$?
check "forced clone remove" test "$fw_rc" = 0
check "forced remove prints the wip branch" grep -q 'saved as branch 162-fw-wip in repo/longhorn-manager' <<<"$fw_out"
check "wip branch holds the uncommitted work" test "$(git -C "$LM" show 162-fw-wip:wip.txt)" = wip
check "wip branch is a jj bookmark" test -n "$(jjq longhorn-manager bookmark list 162-fw-wip)"
lacks() { ! grep -qF -- "$1" <<<"$2"; }
check "wip branch names its origin" test "$(git -C "$LM" log -1 --format=%s 162-fw-wip)" = "worktree.sh remove 162-fw: uncommitted work"
check "forced remove prints no bookmark warning" lacks 'No matching bookmarks' "$fw_out"
check "forced remove fetched the branch back" test "$(git -C "$LM" show 162-fw:fw.txt)" = fw.txt
check "forced clone directory gone" test ! -e "$FW"
jjq longhorn-manager bookmark forget 162-fw 162-fw-wip >/dev/null
check "create 162-lg" test "$(rc_of wt create 162-lg longhorn-manager)" = 0
clone_commit "$W/worktree/162-lg/longhorn-manager" lg.txt "feat: lag work"
check "forced remove with lag" test "$(rc_of wt remove 162-lg --force)" = 0
check "lag commit kept as wip branch" test "$(git -C "$LM" show 162-lg-wip:lg.txt)" = lg.txt
check "branch at base fetched back with lag" test "$(lm_bm 162-lg)" = "$(git -C "$TEMP/up-longhorn-manager.git" rev-parse master)"
jjq longhorn-manager bookmark forget 162-lg 162-lg-wip >/dev/null

# A divergent <key> in the canonical checkout keeps the clone, also with
# --force; drop and remove stop for that member only.
check "create 163-dv" test "$(rc_of wt create 163-dv foo bar longhorn-manager)" = 0
DV="$W/worktree/163-dv/longhorn-manager"
clone_commit "$DV" dv.txt "feat: dv work"
wt bookmark 163-dv >/dev/null 2>&1
dv_clone=$(cjq "$DV" log --no-graph -r 'bookmarks(exact:"163-dv")' -T commit_id)
dv_canon=$(git -C "$LM" commit-tree -p upstream/master -m "feat: other dv" 'upstream/master^{tree}')
git -C "$LM" branch -q 163-dv "$dv_canon"
jjq longhorn-manager git import >/dev/null
echo dvwip >"$DV/dvwip.txt"
dv_out=$(wt drop 163-dv foo longhorn-manager --force 2>&1) && dv_rc=0 || dv_rc=$?
check "divergent drop refused" test "$dv_rc" = 1
check "divergent drop drops the other member" test "$(manifest 163-dv '.repos | keys | join(",")')" = bar,longhorn-manager
check "divergent drop keeps the clone" test -d "$DV/.git"
check "divergence prints the canonical commit" grep -q "repo/longhorn-manager 163-dv: $dv_canon" <<<"$dv_out"
check "divergence prints the clone commit" grep -q "worktree/163-dv/longhorn-manager 163-dv: $dv_clone" <<<"$dv_out"
check "divergence prints how to resolve" grep -q "bookmark rename 163-dv 163-dv-old" <<<"$dv_out"
check "divergence leaves the canonical branch" test "$(lm_bm 163-dv)" = "$dv_canon"
check "divergence still saves the work" test "$(git -C "$LM" show 163-dv-wip:dvwip.txt)" = dvwip
check "divergence saves the work as a jj bookmark" test -n "$(lm_bm 163-dv-wip)"
check "divergent remove --force refused" test "$(rc_of wt remove 163-dv --force)" = 1
check "divergent remove keeps the clone member" test "$(manifest 163-dv '.repos | keys | join(",")')" = longhorn-manager
check "divergent remove keeps the clone" test -d "$DV/.git"
jjq longhorn-manager bookmark rename 163-dv 163-dv-old >/dev/null
check "remove after the rename" test "$(rc_of wt remove 163-dv --force)" = 0
check "clone branch fetched back after the rename" test "$(lm_bm 163-dv)" = "$dv_clone"
check "renamed branch kept" test "$(lm_bm 163-dv-old)" = "$dv_canon"
jjq longhorn-manager bookmark forget 163-dv 163-dv-old 163-dv-wip >/dev/null

# A canonical <key> ahead of the clone's branch is not an ancestor of it.
check "create 163-ah" test "$(rc_of wt create 163-ah longhorn-manager)" = 0
ah_canon=$(git -C "$LM" commit-tree -p upstream/master -m "feat: ahead" 'upstream/master^{tree}')
git -C "$LM" branch -q 163-ah "$ah_canon"
jjq longhorn-manager git import >/dev/null
check "canonical branch ahead refused" test "$(rc_of wt remove 163-ah --force --delete-bookmarks)" = 1
check "canonical branch ahead kept" test "$(lm_bm 163-ah)" = "$ah_canon"
check "canonical branch ahead keeps the clone" test -d "$W/worktree/163-ah/longhorn-manager/.git"
jjq longhorn-manager bookmark forget 163-ah >/dev/null
check "remove 163-ah" test "$(rc_of wt remove 163-ah --delete-bookmarks)" = 0

# A canonical Git branch that jj has not imported yet still counts.
check "create 167-gi" test "$(rc_of wt create 167-gi longhorn-manager)" = 0
gi_canon=$(git -C "$LM" commit-tree -p upstream/master -m "feat: git only" 'upstream/master^{tree}')
git -C "$LM" branch -q 167-gi "$gi_canon"
check "dry-run sees an unimported canonical branch" test "$(rc_of wt remove 167-gi -n --force)" = 1
check "unimported canonical branch refused" test "$(rc_of wt remove 167-gi --force --delete-bookmarks)" = 1
check "unimported canonical branch kept" test "$(git -C "$LM" rev-parse refs/heads/167-gi)" = "$gi_canon"
jjq longhorn-manager bookmark forget 167-gi >/dev/null
git -C "$LM" branch -q -D 167-gi 2>/dev/null || true
check "remove 167-gi" test "$(rc_of wt remove 167-gi)" = 0

# A clone without its branch, or with files that jj did not snapshot, stays.
check "create 166-nb" test "$(rc_of wt create 166-nb longhorn-manager)" = 0
NB="$W/worktree/166-nb/longhorn-manager"
jj --no-pager -R "$NB" bookmark delete 166-nb >/dev/null 2>&1
check "clone without its branch refused" test "$(rc_of wt remove 166-nb --force)" = 1
check "clone without its branch kept" test -d "$NB/.git"
jj --no-pager -R "$NB" bookmark create 166-nb -r @- >/dev/null 2>&1
head -c 1100000 /dev/zero >"$NB/big.bin"
nb_out=$(wt remove 166-nb --force 2>&1) && nb_rc=0 || nb_rc=$?
check "clone with an untracked large file refused" test "$nb_rc" = 1
check "refusal names the untracked file" grep -q 'big.bin' <<<"$nb_out"
check "clone with an untracked file kept" test -f "$NB/big.bin"
rm "$NB/big.bin"
check "remove 166-nb" test "$(rc_of wt remove 166-nb --force)" = 0

# A repository name from the manifest is checked before removal.
check "create 168-bad" test "$(rc_of wt create 168-bad foo)" = 0
m168="$W/worktree/168-bad/worktree.json"
jq '.repos["../168-x"] = .repos.foo' "$m168" >"$m168.tmp" && mv "$m168.tmp" "$m168"
check "invalid name in the manifest refused" test "$(rc_of wt remove 168-bad --force)" = 1
jq 'del(.repos["../168-x"])' "$m168" >"$m168.tmp" && mv "$m168.tmp" "$m168"
check "remove 168-bad" test "$(rc_of wt remove 168-bad)" = 0

# drop of a clone member.
check "create 164-dr" test "$(rc_of wt create 164-dr foo longhorn-manager)" = 0
DR="$W/worktree/164-dr/longhorn-manager"
clone_commit "$DR" dr.txt "feat: dr work"
wt bookmark 164-dr >/dev/null 2>&1
check "drop refuses unpublished clone work" test "$(rc_of wt drop 164-dr longhorn-manager)" = 1
jj --no-pager -R "$DR" git push --remote origin --bookmark 164-dr >/dev/null 2>&1
dr_commit=$(cjq "$DR" log --no-graph -r 'bookmarks(exact:"164-dr")' -T commit_id)
check "drop a clone member" test "$(rc_of wt drop 164-dr longhorn-manager)" = 0
check "drop keeps the linked member" test "$(manifest 164-dr '.repos | keys | join(",")')" = foo
check "dropped clone gone" test ! -e "$DR"
check "dropped clone branch fetched back" test "$(lm_bm 164-dr)" = "$dr_commit"
check "remove 164-dr" test "$(rc_of wt remove 164-dr)" = 0
jjq longhorn-manager bookmark forget 164-dr >/dev/null

# The jj config directory goes only when its name is the clone's config ID.
check "create 165-id" test "$(rc_of wt create 165-id longhorn-manager)" = 0
ID="$W/worktree/165-id/longhorn-manager"
id_cfg=$(cfg_of "$ID")
printf 'aaaaaaaaaaaaaaaaaaaa' >"$ID/.jj/repo/config-id"
check "remove a clone with another config ID" test "$(rc_of wt remove 165-id --delete-bookmarks)" = 0
check "config directory of another ID kept" test -d "$id_cfg"
check "config directory of the config ID deleted" test ! -e "$XDG_CONFIG_HOME/jj/repos/aaaaaaaaaaaaaaaaaaaa"
rm -rf "$id_cfg"

# --archive keeps the member kinds, also after a removal that kept a clone.
check "create 110-cla" test "$(rc_of wt create 110-cla foo longhorn-manager)" = 0
cla_canon=$(git -C "$LM" commit-tree -p upstream/master -m "feat: other cla" 'upstream/master^{tree}')
git -C "$LM" branch -q 110-cla "$cla_canon"
jjq longhorn-manager git import >/dev/null
check "partial remove --archive" test "$(rc_of wt remove 110-cla --archive --delete-bookmarks)" = 1
check "partial remove archives nothing yet" test ! -e "$W/ticket/lh-110-archive_me/worktree-110-cla.json"
jjq longhorn-manager bookmark forget 110-cla >/dev/null
check "add bar after a partial remove" test "$(rc_of wt add 110-cla bar)" = 0
check "remove --archive with a clone" test "$(rc_of wt remove 110-cla --archive --delete-bookmarks)" = 0
check "set with an archive copy gone" test ! -e "$W/worktree/110-cla"
check "archive has the members before and after" test "$(jq -r '.repos | keys | join(",")' "$W/ticket/lh-110-archive_me/worktree-110-cla.json")" = bar,foo,longhorn-manager
check "archived manifest has the kinds" test "$(jq -r '[.repos.foo.kind, .repos["longhorn-manager"].kind] | join(",")' "$W/ticket/lh-110-archive_me/worktree-110-cla.json")" = linked,clone

# A Git-only clone member: its commits and its uncommitted work come back.
git -C "$GC" config status.showUntrackedFiles no
echo gwip >"$GC/gwip.txt"
echo staged >"$GC/st.txt"
git -C "$GC" add st.txt
rm "$GC/st.txt"
check "Git-only clone remove refused" test "$(rc_of wt remove 146-gc)" = 1
gc_commit=$(git -C "$GC" rev-parse HEAD)
check "Git-only clone forced remove" test "$(rc_of wt remove 146-gc --force)" = 0
check "Git-only branch fetched back" test "$(git -C "$CLI" rev-parse refs/heads/146-gc)" = "$gc_commit"
check "Git-only wip branch holds the work" test "$(git -C "$CLI" show 146-gc-wip:gwip.txt)" = gwip
check "Git-only wip branch on the branch" test "$(git -C "$CLI" rev-parse 146-gc-wip^)" = "$gc_commit"
check "Git-only wip branch keeps the index" test "$(git -C "$CLI" show 146-gc-wip^2:st.txt)" = staged
check "Git-only clone gone" test ! -e "$GC"

# Git-only clones: only an untracked file with status.showUntrackedFiles=no;
# work that a commit cannot hold; the same work on a retry.
check "create 169-un" test "$(rc_of wt create 169-un cli)" = 0
UN="$W/worktree/169-un/cli"
git -C "$UN" config status.showUntrackedFiles no
echo un >"$UN/un.txt"
check "untracked file in a clone refused" test "$(rc_of wt remove 169-un)" = 1
git init -q "$UN/emb"
commit_file "$UN/emb" e.txt e "init"
emb_out=$(wt remove 169-un --force 2>&1) && emb_rc=0 || emb_rc=$?
check "embedded repository refused with --force" test "$emb_rc" = 1
check "refusal names the embedded repository" grep -q 'emb/' <<<"$emb_out"
check "embedded repository kept" test -f "$UN/emb/e.txt"
rm -rf "$UN/emb"
git init -q "$UN/emb space"
commit_file "$UN/emb space" e.txt e "init"
check "embedded repository with a space refused" test "$(rc_of wt remove 169-un --force)" = 1
check "embedded repository with a space kept" test -f "$UN/emb space/e.txt"
rm -rf "$UN/emb space"
git -C "$UN" update-index --assume-unchanged README
check "assume-unchanged file refused with --force" test "$(rc_of wt remove 169-un --force)" = 1
git -C "$UN" update-index --no-assume-unchanged README
un_canon=$(git -C "$CLI" commit-tree -p upstream/master -m "feat: other un" 'upstream/master^{tree}')
git -C "$CLI" branch -q 169-un "$un_canon"
check "divergent Git-only clone refused" test "$(rc_of wt remove 169-un --force)" = 1
un_wip=$(git -C "$CLI" rev-parse 169-un-wip)
retry_out=$(wt remove 169-un --force 2>&1) || true
check "retry keeps the same wip branch" test "$(git -C "$CLI" rev-parse 169-un-wip)" = "$un_wip"
check "retry does not refuse the wip branch" test -z "$(grep 'exists in repo/cli already' <<<"$retry_out" || true)"
git -C "$CLI" branch -q -D 169-un
check "remove 169-un" test "$(rc_of wt remove 169-un --force)" = 0
check "untracked file kept as wip" test "$(git -C "$CLI" show 169-un-wip:un.txt)" = un

# A clone path that is a symbolic link is never deleted.
check "create 171-sl" test "$(rc_of wt create 171-sl foo longhorn-manager)" = 0
SL="$W/worktree/171-sl/longhorn-manager"
mv "$SL" "$TEMP/sl-aside"
ln -s "$TEMP/sl-aside" "$SL"
check "symlinked clone refused with --force" test "$(rc_of wt remove 171-sl --force)" = 1
check "symlink target kept" test -d "$TEMP/sl-aside/.git"
check "symlinked clone keeps the linked member" test "$(rc_of jjq foo workspace root --name 171-sl)" = 0
rm "$SL"
ln -s "$TEMP/sl-missing" "$SL"
check "dangling clone symlink refused with --force" test "$(rc_of wt remove 171-sl --force)" = 1
check "dangling clone symlink keeps the manifest entry" test "$(manifest 171-sl '.repos | keys | join(",")')" = foo,longhorn-manager
rm "$SL"
mv "$TEMP/sl-aside" "$SL"
check "remove 171-sl" test "$(rc_of wt remove 171-sl --force)" = 0

# --- sync and behind -------------------------------------------------------------
sy_out=$(wt create 180-sy foo plain longhorn-manager cli 2>&1) && sy_rc=0 || sy_rc=$?
check "create 180-sy" test "$sy_rc" = 0
check "clone create prints no fetch lines" lacks '[new]' "$sy_out"
check "clone create prints no trunk() warning" lacks 'Failed to resolve' "$sy_out"
check "create 181-sy" test "$(rc_of wt create 181-sy foo bar)" = 0
behind_counts() { wt status "$1" --json | jq -r 'map("\(.repo)=\(.behind)") | join(",")'; }
check "fresh behind" test "$(behind_counts 180-sy)" = "cli=0,foo=0,longhorn-manager=0,plain=0"
check "status json has behind for every member" test "$(wt status --json | jq 'all(.[]; has("behind"))')" = true
sy_line=$(wt status 180-sy 2>/dev/null | grep '^180-sy/longhorn-manager: ')
check "clone status text has behind" grep -q 'kind=clone commits=0 lag=0 behind=0 ' <<<"$sy_line"
check "clone status text has no UNSUPPORTED suffix" lacks 'UNSUPPORTED' "$sy_line"
for n in foo plain longhorn-manager cli; do
  commit_file "$TEMP/seed-$n" README "sync-$n" "feat: trunk moves for sync"
  git -C "$TEMP/seed-$n" push -q "$TEMP/up-$n.git" master
done
commit_file "$TEMP/seed-bar" README sync-bar "feat: trunk moves for sync"
git -C "$TEMP/seed-bar" push -q "$TEMP/up-bar.git" main
check "status alone does not fetch" test "$(behind_counts 180-sy)" = "cli=0,foo=0,longhorn-manager=0,plain=0"

# The lock of one set refuses the whole sync before the first fetch.
exec 8>"$W/worktree/180-sy/.lock"
flock -n 8
busy_out=$(wt sync 181-sy 180-sy 2>&1) && busy_rc=0 || busy_rc=$?
exec 8>&-
check "sync refuses a busy set" test "$busy_rc" = 1
check "busy sync fetches nothing" lacks 'git fetch' "$busy_out"
check "busy sync leaves behind unchanged" test "$(behind_counts 181-sy)" = "bar=0,foo=0"
check "sync of an unknown set refused" test "$(rc_of wt sync 199-nope)" = 1
check "sync of an invalid key is a usage error" test "$(rc_of wt sync Bad-Key)" = 2
check "sync with an unknown option is a usage error" test "$(rc_of wt sync 180-sy --bogus)" = 2
dry_sy=$(wt sync 180-sy -n 2>&1) && dry_sy_rc=0 || dry_sy_rc=$?
check "dry-run sync" test "$dry_sy_rc" = 0
check "dry-run sync plans the clone fetch" grep -q 'DRY-RUN.* -R worktree/180-sy/longhorn-manager .*git fetch --remote upstream --branch \*$' <<<"$dry_sy"
check "dry-run sync reports no fetch as done" lacks ': fetched' "$dry_sy"
check "dry-run sync fetches nothing" test "$(behind_counts 180-sy)" = "cli=0,foo=0,longhorn-manager=0,plain=0"

sync_out=$(wt sync 180-sy 181-sy 2>&1) && sync_rc=0 || sync_rc=$?
check "sync 180-sy 181-sy" test "$sync_rc" = 0
check "sync fetches a shared canonical checkout once" test "$(grep -c 'EXEC.* -R repo/foo .*git fetch --remote upstream' <<<"$sync_out")" = 1
check "shared canonical fetch takes only the base branch" grep -q 'EXEC.* -R repo/foo .*git fetch --remote upstream --branch exact:master$' <<<"$sync_out"
check "shared canonical fetch takes the key of each set" grep -q 'EXEC.* -R repo/foo .*git fetch --remote origin --branch exact:180-sy --branch exact:181-sy$' <<<"$sync_out"
check "sync names both sets of a shared checkout" grep -q '180-sy/foo, 181-sy/foo: fetched upstream origin in repo/foo' <<<"$sync_out"
check "sync keeps unreachable commits" grep -q 'EXEC.* -R repo/foo .*git.abandon-unreachable-commits=false git fetch' <<<"$sync_out"
check "sync fetches all of upstream in a clone" grep -q 'EXEC.* -R worktree/180-sy/longhorn-manager .*git fetch --remote upstream --branch \*$' <<<"$sync_out"
check "sync fetches the key from origin in a clone" grep -q 'EXEC.* -R worktree/180-sy/longhorn-manager .*git fetch --remote origin --branch exact:180-sy$' <<<"$sync_out"
check "sync leaves the canonical checkout of a clone member" lacks '-R repo/longhorn-manager' "$sync_out"
check "sync fetches a Git-only clone in the clone" grep -q 'EXEC. git -C worktree/180-sy/cli fetch --quiet upstream' <<<"$sync_out"
check "sync fetches a Git-only canonical checkout" grep -q 'EXEC. git -C repo/plain fetch --quiet origin' <<<"$sync_out"
check "sync fetches the trunk branch of a canonical checkout" grep -q 'EXEC.* -R repo/bar .*git fetch --remote upstream --branch exact:main$' <<<"$sync_out"
check "sync prints no fetch lines" lacks '[new]' "$sync_out"
check "behind after sync" test "$(behind_counts 180-sy)" = "cli=1,foo=1,longhorn-manager=1,plain=1"
check "behind after sync in the second set" test "$(behind_counts 181-sy)" = "bar=1,foo=1"
check "sync moves no member branch" test "$(wt status 180-sy --json | jq 'all(.[]; .at_base and .commits == 0)')" = true
check "clone bookmark stays at its base commit" test "$(cjq "$W/worktree/180-sy/longhorn-manager" log --no-graph -r 'bookmarks(exact:"180-sy")' -T commit_id)" = "$(manifest 180-sy '.repos["longhorn-manager"].base_commit')"
check "status text shows behind" grep -q '^180-sy/longhorn-manager: kind=clone commits=0 lag=0 behind=1 ' <<<"$(wt status 180-sy 2>/dev/null)"
git -C "$W/worktree/180-sy/plain" merge -q --ff-only upstream/master
check "a branch that holds the new base is not behind" test "$(st 180-sy plain '[.behind, .at_base] | map(tostring) | join(",")')" = "0,false"
clone_commit "$W/worktree/181-sy/bar" sy.txt "feat: sy work"
wt bookmark 181-sy bar >/dev/null 2>&1
check "behind counts base commits beside the work" test "$(st 181-sy bar '[.commits, .behind] | map(tostring) | join(",")')" = "1,1"

# A base on origin (a stacked parent) is fetched from origin.
seed="$TEMP/seed-foo"
git -C "$seed" push -q "$TEMP/fork-foo.git" master:refs/heads/184-par
jjq foo git fetch --remote origin --branch exact:184-par >/dev/null
check "create 184-st on an origin base" test "$(rc_of wt create 184-st foo --base 184-par@origin)" = 0
git -C "$seed" checkout -q -b 184-par
commit_file "$seed" par.txt par "feat: the parent moves on"
git -C "$seed" push -q "$TEMP/fork-foo.git" 184-par
git -C "$seed" checkout -q master
check "origin base: status alone does not fetch" test "$(st 184-st foo .behind)" = 0
st_out=$(wt sync 184-st 2>&1) && st_rc=0 || st_rc=$?
check "sync 184-st" test "$st_rc" = 0
check "sync fetches the origin base branch" grep -q 'EXEC.* -R repo/foo .*git fetch --remote origin --branch exact:184-st --branch exact:184-par$' <<<"$st_out"
check "origin base: behind after sync" test "$(st 184-st foo .behind)" = 1
check "remove 184-st" test "$(rc_of wt remove 184-st --delete-bookmarks)" = 0

# A manifest without a repos object is a failure, also an empty file.
mkdir -p "$W/worktree/185-em"
: >"$W/worktree/185-em/worktree.json"
check "sync of an empty manifest fails" test "$(rc_of wt sync 185-em)" = 1
echo '{"key": "185-em"}' >"$W/worktree/185-em/worktree.json"
check "sync of a manifest without repos fails" test "$(rc_of wt sync 185-em)" = 1
rm -r "$W/worktree/185-em"

# A jj clone fetches the remotes of its git.fetch setting; upstream is
# required.
cjq "$W/worktree/180-sy/longhorn-manager" config set --repo git.fetch "['upstream']"
gf_out=$(wt sync 180-sy 2>&1) && gf_rc=0 || gf_rc=$?
cjq "$W/worktree/180-sy/longhorn-manager" config set --repo git.fetch '["upstream","origin"]'
check "sync with a clone git.fetch setting" test "$gf_rc" = 0
check "clone git.fetch setting drops origin" lacks '-R worktree/180-sy/longhorn-manager --ignore-working-copy --config git.abandon-unreachable-commits=false git fetch --remote origin' "$gf_out"
check "clone git.fetch setting keeps upstream" grep -q 'EXEC.* -R worktree/180-sy/longhorn-manager .*git fetch --remote upstream --branch \*$' <<<"$gf_out"
git -C "$W/worktree/180-sy/cli" remote rename upstream up2
nu_out=$(wt sync 180-sy 2>&1) && nu_rc=0 || nu_rc=$?
git -C "$W/worktree/180-sy/cli" remote rename up2 upstream
check "sync without an upstream remote fails" test "$nu_rc" = 1
check "sync names the missing upstream remote" grep -q '180-sy/cli: worktree/180-sy/cli has no remote upstream' <<<"$nu_out"
SYC="$W/worktree/180-sy/longhorn-manager"
cjq "$SYC" config set --repo git.fetch '["origin"]'
# A base on origin, so that neither git.fetch nor the base names upstream.
m180="$W/worktree/180-sy/worktree.json"
cp "$m180" "$TEMP/m180"
jq '.repos["longhorn-manager"].base = "180-sy@origin"' "$TEMP/m180" >"$m180"
git -C "$SYC" remote rename upstream up2
nj_out=$(wt sync 180-sy 2>&1) && nj_rc=0 || nj_rc=$?
git -C "$SYC" remote rename up2 upstream
cp "$TEMP/m180" "$m180"
cjq "$SYC" config set --repo git.fetch '["upstream","origin"]'
check "upstream is required also when git.fetch omits it" test "$nj_rc" = 1
check "sync names the missing upstream remote of a jj clone" grep -q '180-sy/longhorn-manager: worktree/180-sy/longhorn-manager has no remote upstream' <<<"$nj_out"

# A base that sync cannot map to a remote branch is reported.
check "create 186-cb" test "$(rc_of wt create 186-cb foo --base '"master"@upstream')" = 0
cb_out=$(wt sync 186-cb 2>&1) && cb_rc=0 || cb_rc=$?
check "sync with an unmapped base exits 1" test "$cb_rc" = 1
check "sync names the unmapped base" grep -q "186-cb/foo: sync cannot fetch base" <<<"$cb_out"
check "remove 186-cb" test "$(rc_of wt remove 186-cb --delete-bookmarks)" = 0

# A failed fetch is shown, and the other fetches still run.
bar_up=$(git -C "$W/repo/bar" remote get-url upstream)
git -C "$W/repo/bar" remote set-url upstream "$TEMP/missing-bar.git"
fail_out=$(wt sync 181-sy 2>&1) && fail_rc=0 || fail_rc=$?
git -C "$W/repo/bar" remote set-url upstream "$bar_up"
check "sync with a failed fetch exits 1" test "$fail_rc" = 1
check "sync names the failed fetch" grep -q '181-sy/bar: the fetch of upstream failed in repo/bar' <<<"$fail_out"
check "sync shows the output of a failed fetch" grep -q 'missing-bar' <<<"$fail_out"
check "sync runs the other fetches after a failure" grep -q '181-sy/foo: fetched upstream origin in repo/foo' <<<"$fail_out"

# A rewritten branch on origin does not rebase the work on its old commit.
check "create 182-rw" test "$(rc_of wt create 182-rw foo)" = 0
RW="$W/worktree/182-rw/foo"
clone_commit "$RW" rw.txt "feat: rw work"
wt bookmark 182-rw >/dev/null 2>&1
jj --no-pager -R "$RW" git push --remote origin --bookmark 182-rw >/dev/null 2>&1
rw_old=$(jjq foo log --no-graph -r 'bookmarks(exact:"182-rw")' -T commit_id)
echo rwwip >"$RW/rwwip.txt"
jj --no-pager -R "$RW" status >/dev/null 2>&1
git clone -q -b 182-rw "$TEMP/fork-foo.git" "$TEMP/rw-fork"
git -C "$TEMP/rw-fork" commit -q --amend -m "feat: rw work, rewritten"
git -C "$TEMP/rw-fork" push -q -f origin 182-rw
check "sync 182-rw" test "$(rc_of wt sync 182-rw)" = 0
check "rewritten origin branch fetched" test "$(jjq foo log --no-graph -r '182-rw@origin' -T 'description.first_line()')" = "feat: rw work, rewritten"
check "work on the old commit is not rebased" test "$(jjq foo log --no-graph -r '"182-rw"@-' -T commit_id)" = "$rw_old"
check "remove 182-rw" test "$(rc_of wt remove 182-rw --force)" = 0
jjq foo bookmark forget 182-rw >/dev/null

all_out=$(wt sync 2>&1) && all_rc=0 || all_rc=$?
check "sync without a key" test "$all_rc" = 0
check "sync without a key fetches other sets too" grep -q 'EXEC.* -R worktree/140-cl/longhorn-manager .*git fetch --remote upstream --branch \*$' <<<"$all_out"

# A forced removal keeps the description of a working-copy commit.
SY="$W/worktree/180-sy/longhorn-manager"
echo described >"$SY/described.txt"
jj --no-pager -R "$SY" describe -m "feat: described wip" >/dev/null 2>&1
check "remove 180-sy" test "$(rc_of wt remove 180-sy --force)" = 0
check "wip branch keeps a description" test "$(git -C "$LM" log -1 --format=%s 180-sy-wip)" = "feat: described wip"
jjq longhorn-manager bookmark forget 180-sy 180-sy-wip >/dev/null

# A conflicted working-copy commit goes to <key>-wip as it is.
check "create 183-cf" test "$(rc_of wt create 183-cf longhorn-manager)" = 0
CF="$W/worktree/183-cf/longhorn-manager"
jj --no-pager -R "$CF" new @- -m "feat: cf side" >/dev/null 2>&1
echo side >"$CF/cf.txt"
cf_side=$(jj --no-pager -R "$CF" log --no-graph -r @ -T commit_id 2>/dev/null)
jj --no-pager -R "$CF" new @- >/dev/null 2>&1
echo mine >"$CF/cf.txt"
jj --no-pager -R "$CF" rebase -r @ -o "$cf_side" >/dev/null 2>&1
check "clone working copy is conflicted" test "$(cjq "$CF" log --no-graph -r @ -T conflict)" = true
check "remove 183-cf" test "$(rc_of wt remove 183-cf --force)" = 0
check "conflicted wip keeps the jj conflict" test "$(jjq longhorn-manager log --no-graph -r 'bookmarks(exact:"183-cf-wip")' -T conflict)" = true
jjq longhorn-manager bookmark forget 183-cf 183-cf-wip >/dev/null

# Cleanup: remove the sets that are left, then check that no jj repo config
# directory of their clone members is left.
left_cfgs=()
for d in "$W"/worktree/*/*/.jj; do
  if [ -d "${d%/.jj}/.git" ]; then left_cfgs+=("$(cfg_of "${d%/.jj}")"); fi
done
check "clones with a jj config are left" test "${#left_cfgs[@]}" -gt 0
for k in $(wt list --json | jq -r '.[].key'); do
  check "remove remaining set $k" test "$(rc_of wt remove "$k" --force)" = 0
done
check "no set left" test "$(wt list --json | jq length)" = 0
cfg_left=0
for d in "${left_cfgs[@]}"; do [ ! -e "$d" ] || cfg_left=$((cfg_left + 1)); done
check "no jj config directory of a removed clone left" test "$cfg_left" = 0
check "only default workspaces left after clones" test "$(jjq foo workspace list -T 'name ++ "\n"')" = default

# --- prune clone members ---------------------------------------------------------
# XDG_CONFIG_HOME is under $TEMP, so prune reads no real jj config directory.
prune_run() { # args...: run prune; its output goes to PRUNE_OUT, its exit code to PRUNE_RC
  PRUNE_RC=0
  PRUNE_OUT=$(wt prune "$@" 2>&1) || PRUNE_RC=$?
}
check "create 190-pr" test "$(rc_of wt create 190-pr foo longhorn-manager)" = 0
PR="$W/worktree/190-pr/longhorn-manager"
pr_cfg=$(cfg_of "$PR")
check "clone has a jj config directory" test -d "$pr_cfg"
prune_run
check "prune with healthy clones" test "$PRUNE_RC" = 0
check "prune finds no clone drift" lacks 'jj repo config directory' "$PRUNE_OUT"
check "prune reports no healthy clone" lacks '190-pr' "$PRUNE_OUT"
mkdir -p "$W/worktree/190-pr/stray/.git" "$W/worktree/190-pr/.hidden/.git" "$W/worktree/190-pr/notes/deep"
rm -rf "$PR"
prune_run
check "prune report with a gone clone" test "$PRUNE_RC" = 0
check "prune reports the gone clone" grep -q '190-pr/longhorn-manager: clone member directory is gone' <<<"$PRUNE_OUT"
check "prune report keeps the gone clone" test "$(manifest 190-pr '.repos | keys | join(",")')" = foo,longhorn-manager
check "prune reports the unlisted repository" grep -q 'worktree/190-pr/stray: repository directory that the manifest does not list' <<<"$PRUNE_OUT"
check "prune reports a hidden unlisted repository" grep -q 'worktree/190-pr/.hidden: repository directory' <<<"$PRUNE_OUT"
check "prune does not report a plain directory" lacks 'worktree/190-pr/notes' "$PRUNE_OUT"
check "prune reports the orphan jj config" grep -qF "$pr_cfg: jj repo config directory of $PR," <<<"$PRUNE_OUT"
check "prune reports one jj config directory" test "$(grep -c 'jj repo config directory of' <<<"$PRUNE_OUT")" = 1
prune_run --apply
check "prune --apply with a gone clone" test "$PRUNE_RC" = 0
check "prune --apply drops the gone clone" test "$(manifest 190-pr '.repos | keys | join(",")')" = foo
check "prune --apply keeps the linked member" test "$(rc_of jjq foo workspace root --name 190-pr)" = 0
check "prune --apply keeps the unlisted repository" test -d "$W/worktree/190-pr/stray/.git"
check "prune --apply keeps the orphan jj config" test -d "$pr_cfg"
check "prune --apply reports the orphan jj config again" grep -qF "$pr_cfg: jj repo config directory" <<<"$PRUNE_OUT"
check "prune --apply reports the unlisted repository again" grep -q 'worktree/190-pr/stray: repository directory' <<<"$PRUNE_OUT"

# A config directory whose repository has another config ID now, and a
# clone that was moved by hand.
check "create 191-id" test "$(rc_of wt create 191-id longhorn-manager)" = 0
ID="$W/worktree/191-id/longhorn-manager"
id_cfg=$(cfg_of "$ID")
cp "$ID/.jj/repo/config-id" "$TEMP/id-config-id"
echo 0000000000000000dead >"$ID/.jj/repo/config-id"
prune_run
check "prune with another config ID" test "$PRUNE_RC" = 0
mv "$TEMP/id-config-id" "$ID/.jj/repo/config-id"
check "prune reports a config directory with another ID" grep -qF "$id_cfg: jj repo config directory of $ID," <<<"$PRUNE_OUT"
check "prune keeps that config directory" test -d "$id_cfg"
check "prune keeps the clone with another ID" test "$(manifest 191-id '.repos | keys | join(",")')" = longhorn-manager
mv "$ID" "$W/worktree/191-id/moved"
prune_run
check "prune with a moved clone" test "$PRUNE_RC" = 0
mv "$W/worktree/191-id/moved" "$ID"
check "prune reports the moved clone as unlisted" grep -q 'worktree/191-id/moved: repository directory' <<<"$PRUNE_OUT"
check "prune does not report the config of a moved clone" lacks "$id_cfg" "$PRUNE_OUT"
mv "$ID" "$W/worktree/191-id/.moved"
prune_run
check "prune with a clone moved to a hidden name" test "$PRUNE_RC" = 0
mv "$W/worktree/191-id/.moved" "$ID"
check "prune reports the hidden moved clone as unlisted" grep -q 'worktree/191-id/.moved: repository directory' <<<"$PRUNE_OUT"
check "prune does not report the config of a hidden moved clone" lacks "$id_cfg" "$PRUNE_OUT"
for moved in "$W/worktree/.set-backup/moved" "$W/repo/team/sub/moved"; do
  mkdir -p "$(dirname "$moved")"
  mv "$ID" "$moved"
  prune_run
  mv "$moved" "$ID"
  check "prune does not report the config of a clone moved to ${moved#"$W/"}" lacks "$id_cfg" "$PRUNE_OUT"
done
rm -rf "$W/worktree/.set-backup" "$W/repo/team"
mv "$ID" "$W/worktree/191-id/.moved"
chmod 000 "$W/worktree/191-id/.moved/.jj/repo"
prune_run
chmod 755 "$W/worktree/191-id/.moved/.jj/repo"
mv "$W/worktree/191-id/.moved" "$ID"
check "prune with a moved clone and an unreadable config ID" test "$PRUNE_RC" = 0
check "prune names the unreadable config ID for a possible orphan" grep -qF "$id_cfg: jj repo config directory of $ID, which is gone or has another config ID, unless the directory belongs to a repository whose config ID prune cannot read (worktree/191-id/.moved/.jj/repo/config-id)" <<<"$PRUNE_OUT"
chmod 000 "$ID/.jj/repo"
prune_run
check "prune with an unreadable .jj/repo" test "$PRUNE_RC" = 0
chmod 755 "$ID/.jj/repo"
check "prune reports an unreadable config ID as unknown" grep -qF "$id_cfg: unable to read $ID/.jj/repo/config-id" <<<"$PRUNE_OUT"
check "prune does not call an unreadable config ID an orphan" lacks "$id_cfg: jj repo config directory of" "$PRUNE_OUT"

# A clone path that is not a clone directory is reported and kept.
mv "$ID/.git" "$TEMP/id-git"
prune_run --apply
check "prune --apply with a clone without .git" test "$PRUNE_RC" = 0
mv "$TEMP/id-git" "$ID/.git"
check "prune reports a clone without .git" grep -qF "191-id/longhorn-manager: $(realpath --relative-to="$W" "$ID")/.git is not a directory" <<<"$PRUNE_OUT"
check "prune --apply keeps a clone without .git" test "$(manifest 191-id '.repos | keys | join(",")')" = longhorn-manager
mv "$ID/.jj" "$TEMP/id-jj"
prune_run --apply
check "prune --apply with a clone without .jj" test "$PRUNE_RC" = 0
mv "$TEMP/id-jj" "$ID/.jj"
check "prune reports a jj clone without .jj" grep -q '191-id/longhorn-manager: .* has no .jj directory' <<<"$PRUNE_OUT"
check "prune --apply keeps a clone without .jj" test "$(manifest 191-id '.repos | keys | join(",")')" = longhorn-manager
mv "$ID" "$TEMP/id-aside"
ln -s "$TEMP/id-aside" "$ID"
prune_run --apply
check "prune --apply with a symlinked clone" test "$PRUNE_RC" = 0
check "prune reports a symlinked clone" grep -q '191-id/longhorn-manager: .* is a symbolic link' <<<"$PRUNE_OUT"
rm "$ID"
ln -s "$TEMP/id-missing" "$ID"
prune_run --apply
check "prune --apply with a dangling clone symlink" test "$PRUNE_RC" = 0
check "prune reports a dangling clone symlink" grep -q '191-id/longhorn-manager: .* is a symbolic link' <<<"$PRUNE_OUT"
check "prune --apply keeps a symlinked clone" test "$(manifest 191-id '.repos | keys | join(",")')" = longhorn-manager
rm "$ID"
mv "$TEMP/id-aside" "$ID"

# Members with two levels: only the other repository directories count.
make_upstream nest master
git clone -q --origin upstream "$TEMP/up-nest.git" "$W/repo/grp/nest"
check "create 192-ns" test "$(rc_of wt create 192-ns grp/nest)" = 0
mkdir -p "$W/worktree/192-ns/grp/other/.git" "$W/worktree/192-ns/lone/.jj" "$W/worktree/192-ns/a/b/c/.git"
prune_run
check "prune with a two-level member" test "$PRUNE_RC" = 0
check "prune reports an unlisted repository next to a member" grep -q 'worktree/192-ns/grp/other: repository directory that the manifest does not list' <<<"$PRUNE_OUT"
check "prune reports an unlisted jj repository" grep -q 'worktree/192-ns/lone: repository directory' <<<"$PRUNE_OUT"
check "prune reports an unlisted repository three levels deep" grep -q 'worktree/192-ns/a/b/c: repository directory' <<<"$PRUNE_OUT"
check "prune does not report a two-level member" lacks 'worktree/192-ns/grp/nest:' "$PRUNE_OUT"
check "prune does not report the parent of a member" lacks 'worktree/192-ns/grp:' "$PRUNE_OUT"
mkdir -p "$W/worktree/192-ns/x/y/z/w/v/.git"
ln -s "$W/worktree/192-ns/grp/nest" "$W/worktree/192-ns/link"
prune_run
check "prune with a deep repository and a link" test "$PRUNE_RC" = 0
check "prune reports an unlisted repository five levels deep" grep -q 'worktree/192-ns/x/y/z/w/v: repository directory' <<<"$PRUNE_OUT"
check "prune does not report a symbolic link to a member" lacks 'worktree/192-ns/link' "$PRUNE_OUT"
rm "$W/worktree/192-ns/link"
chmod 000 "$W/worktree/192-ns/grp"
prune_run --apply
check "prune --apply with an inaccessible member parent" test "$PRUNE_RC" = 0
chmod 755 "$W/worktree/192-ns/grp"
check "prune keeps a member below an inaccessible directory" test "$(manifest 192-ns '.repos | keys | join(",")')" = grp/nest
check "prune keeps the Git worktree entry below an inaccessible directory" test "$(git -C "$W/repo/grp/nest" worktree list --porcelain | grep -c "worktree/192-ns/grp/nest")" = 1

# An invalid manifest keeps its set as it is, also its Git worktree entries.
check "create 193-bad" test "$(rc_of wt create 193-bad plain longhorn-manager)" = 0
bad_cfg=$(cfg_of "$W/worktree/193-bad/longhorn-manager")
rm -rf "$W/worktree/193-bad/plain" "$W/worktree/193-bad/longhorn-manager"
jq '.repos.z = "invalid"' "$W/worktree/193-bad/worktree.json" >"$TEMP/bad.json"
cp "$TEMP/bad.json" "$W/worktree/193-bad/worktree.json"
prune_run --apply
check "prune --apply with an invalid manifest" test "$PRUNE_RC" = 0
check "prune reports the invalid manifest" grep -q '193-bad: worktree/193-bad/worktree.json is not a JSON object' <<<"$PRUNE_OUT"
check "prune keeps an invalid manifest as it is" cmp -s "$TEMP/bad.json" "$W/worktree/193-bad/worktree.json"
check "prune keeps the Git worktree entry of a set with an invalid manifest" test "$(git -C "$W/repo/plain" worktree list --porcelain | grep -c "worktree/193-bad/plain")" = 1
: >"$W/worktree/193-bad/worktree.json"
mkdir -p "$W/worktree/193-bad/stray/.git"
prune_run --apply
check "prune --apply with an empty manifest" test "$PRUNE_RC" = 0
check "prune reports the empty manifest" grep -q '193-bad: worktree/193-bad/worktree.json is not a JSON object' <<<"$PRUNE_OUT"
check "prune reports no unlisted repository of an empty manifest" lacks 'worktree/193-bad/stray' "$PRUNE_OUT"
check "prune keeps an empty manifest" test ! -s "$W/worktree/193-bad/worktree.json"
jq 'del(.repos.z)' "$TEMP/bad.json" >"$TEMP/good.json"
{ cat "$TEMP/good.json"; echo '{"repos": {}}'; } >"$W/worktree/193-bad/worktree.json"
cp "$W/worktree/193-bad/worktree.json" "$TEMP/two.json"
prune_run --apply
check "prune --apply with two JSON values in a manifest" test "$PRUNE_RC" = 0
check "prune reports a manifest with two JSON values" grep -q '193-bad: worktree/193-bad/worktree.json is not a JSON object' <<<"$PRUNE_OUT"
check "prune keeps a manifest with two JSON values" cmp -s "$TEMP/two.json" "$W/worktree/193-bad/worktree.json"
check "prune keeps the Git worktree entry of a set with two JSON values" test "$(git -C "$W/repo/plain" worktree list --porcelain | grep -c "worktree/193-bad/plain")" = 1
cp "$TEMP/good.json" "$W/worktree/193-bad/worktree.json"
rm -rf "$W/worktree/193-bad/stray"

# A busy set keeps its Git worktree entries.
( flock -n 9 && sleep 3 ) 9>"$W/worktree/193-bad/.lock" &
locker=$!
sleep 0.5
prune_run --apply
check "prune --apply with a busy set" test "$PRUNE_RC" = 0
wait "$locker"
check "prune reports the busy set" grep -q '193-bad: busy' <<<"$PRUNE_OUT"
check "prune keeps the Git worktree entry of a busy set" test "$(git -C "$W/repo/plain" worktree list --porcelain | grep -c "worktree/193-bad/plain")" = 1
check "prune keeps the members of a busy set" test "$(manifest 193-bad '.repos | keys | join(",")')" = longhorn-manager,plain

# A linked member directory without its .git file keeps its Git worktree
# entry.
check "create 194-gf" test "$(rc_of wt create 194-gf plain)" = 0
mv "$W/worktree/194-gf/plain/.git" "$TEMP/gf-git"
prune_run --apply
check "prune --apply with a member without .git" test "$PRUNE_RC" = 0
check "prune keeps the Git worktree entry of a member without .git" test "$(git -C "$W/repo/plain" worktree list --porcelain | grep -c "worktree/194-gf/plain")" = 1
mv "$TEMP/gf-git" "$W/worktree/194-gf/plain/.git"
check "prune --apply drops the members of 193-bad after the lock" test "$(manifest 193-bad '.repos | length')" = 0
GF="$W/worktree/194-gf/plain"
mv "$GF" "$TEMP/gf-aside"
ln -s "$W/worktree/194-gf/missing" "$GF"
prune_run --apply
check "prune --apply with a dangling linked member symlink" test "$PRUNE_RC" = 0
check "prune reports a linked member it cannot check" grep -q '194-gf/plain: .* is not a directory, or prune cannot check it' <<<"$PRUNE_OUT"
check "prune keeps a linked member it cannot check" test "$(manifest 194-gf '.repos | keys | join(",")')" = plain
check "prune keeps the Git worktree entry of a dangling member symlink" test "$(cat "$W/repo/plain/.git/worktrees/"*/gitdir | grep -c "worktree/194-gf/plain/.git$")" = 1
rm "$GF"
mv "$TEMP/gf-aside" "$GF"

# Config directories made by hand: one of a repository under repo/ that is
# gone, and one whose config-id is not a regular file.
fake_cfg() { # id repo-dir: a config directory as jj 0.47 writes it
  local dir="$XDG_CONFIG_HOME/jj/repos/$1" path="$2/.jj/repo" len o esc=''
  mkdir -p "$dir"
  len=${#path}
  while [ "$len" -ge 128 ]; do
    printf -v o '\\0%03o' $(((len & 127) | 128))
    esc+=$o
    len=$((len >> 7))
  done
  printf -v o '\\0%03o' "$len"
  esc+=$o
  { printf '\012'; printf '%b' "$esc"; printf '%s' "$path"; } >"$dir/metadata.binpb"
}
fake_cfg 0000000000000000gone "$W/repo/gone"
fake_cfg 0000000000000000fifo "$W/worktree/195-ff/r"
mkdir -p "$W/worktree/195-ff/r/.jj/repo"
mkfifo "$W/worktree/195-ff/r/.jj/repo/config-id"
ff_rc=0
ff_out=$(timeout 60 bash "$SCRIPT" prune 2>&1) || ff_rc=$?
check "prune with a FIFO as config-id" test "$ff_rc" = 0
check "prune reports the config of a gone canonical checkout" grep -qF "jj/repos/0000000000000000gone: jj repo config directory of $W/repo/gone," <<<"$ff_out"
check "prune reports a FIFO config-id as unknown" grep -qF "jj/repos/0000000000000000fifo: unable to read $W/worktree/195-ff/r/.jj/repo/config-id" <<<"$ff_out"
rm -rf "$W/worktree/195-ff" "$XDG_CONFIG_HOME/jj/repos/0000000000000000gone" "$XDG_CONFIG_HOME/jj/repos/0000000000000000fifo"

check "prune --apply after the busy set" test "$(rc_of wt prune --apply)" = 0
check "prune cleared the Git worktree entry of 193-bad" test "$(git -C "$W/repo/plain" worktree list --porcelain | grep -c "worktree/193-bad/plain" || true)" = 0
for k in 190-pr 191-id 192-ns 193-bad 194-gf; do
  check "remove $k" test "$(rc_of wt remove "$k" --force)" = 0
done
check "removed clone has no jj config left" test ! -e "$id_cfg"
check "unlisted repository kept after the removal" test -d "$W/worktree/190-pr/stray/.git"
check "orphan jj config kept after the removal" test -d "$pr_cfg"
rm -rf "$W/worktree/190-pr" "$W/worktree/192-ns" "$W/worktree/193-bad" "$pr_cfg" "$bad_cfg"
prune_run
check "prune at the end" test "$PRUNE_RC" = 0
check "prune reports no clone drift at the end" test -z "$(grep 'clone member\|jj repo config directory\|manifest does not list\|is not a JSON object' <<<"$PRUNE_OUT" || true)"
echo "passed=$PASSES failed=$FAILS"
[ "$FAILS" -eq 0 ]
