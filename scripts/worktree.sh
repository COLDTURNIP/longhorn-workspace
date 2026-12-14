#!/usr/bin/env bash
# Manage worktree sets: one directory worktree/<key>/ per ticket or POC, holding
# one member per repository, all on branch <key>. A linked member is a Git
# worktree of the canonical checkout repo/<name>, and a jj workspace when the
# repository uses jj. A clone member is a local clone of repo/<name> with its
# own .git directory, for the repositories in UNSUPPORTED.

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
SCRIPT_NAME=worktree.sh
DRY_RUN=false
# shellcheck source-path=SCRIPTDIR source=lib/defensive_prelude.sh
source "$SCRIPT_DIR/lib/defensive_prelude.sh"

# Logs go to stderr so that stdout carries only results (path, key, JSON).
info() { log_line INFO "$1" >&2; }
warn() { log_line WARN "$1" >&2; }
EXIT_REFUSED=1
refuse() { error "$1"; exit "$EXIT_REFUSED"; }
usage_error() { error "$1"; echo "Run '$SCRIPT_NAME --help' for usage." >&2; exit "$EXIT_ARG"; }

KEY_RE='^([1-9][0-9]*-[a-z0-9]+(-[a-z0-9]+)*|[a-z][a-z0-9]*(-[a-z0-9]+)*)(-v[0-9]+\.[0-9]+\.x)?$'
KEY_MAX=64
SLUG_MAX=40
REPO_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)*$'
ISSUE_REPO=longhorn/longhorn
FIX_ISSUE_REF=longhorn/longhorn#14427
# The same issue as a commit message writes it (skill://commit-message).
FIX_COMMIT_REF=longhorn/longhorn-14427
JJ=(jj --color=never --no-pager)

# Repositories whose Makefile builds fail or pass silently from a worktree
# (longhorn/longhorn#14427). create and add make a clone member for them.
# Remove an entry once its fix is merged upstream and verified from a
# worktree; existing clone members stay clone members.
declare -A UNSUPPORTED=(
  [longhorn-manager]="make build/ci abort in scripts/version; make validate falsely reports stale crds.yaml"
  [longhorn-engine]="make build/ci abort in scripts/version; make sync-grpc-py passes silently"
  [longhorn-instance-manager]="make build/ci abort in scripts/version"
  [longhorn-share-manager]="make build/ci abort in scripts/version"
  [backing-image-manager]="make build/ci abort in scripts/version"
  [cli]="make build/ci abort in scripts/version"
  [sparse-tools]="Dapper ci aborts in scripts/version"
  [types]="make validate/ci pass silently (scripts/checkdiff)"
)

usage() {
  cat <<USAGE
Usage: $SCRIPT_NAME <subcommand> [args]

Manage worktree sets under worktree/<key>/. Every member repository is on the
branch <key>. The manifest records the kind of each member: a linked member
is a Git worktree of repo/<repo>, and a jj workspace named <key> when the
repository uses jj. A repository that 'repos' marks unsupported joins as a
clone member: a local clone of repo/<repo> (hardlinked objects, no
alternates) with its own .git directory, its own remotes, and its own
fetches. Rebase a clone member by hand, inside it.

Keys:
  <issue>-<slug>      ticket-bound, e.g. 12345-key-title (longhorn/longhorn issue)
  <slug>              unbound, starts with a letter, e.g. poc-nvme-tcp-frontend
  ...-v<M>.<m>.x      optional suffix; default base becomes v<M>.<m>.x@upstream
  Slug: lowercase [a-z0-9] words joined by single hyphens; key <= $KEY_MAX chars.

Subcommands:
  key (<key> | --issue <n> [--slug <s>])
        Print the canonical key. --issue without --slug derives the slug from
        the issue title (gh).
  create (<key> | --issue <n> [--slug <s>]) <repo>... [create options]
        Create a new set with the given member repositories.
  add <key> <repo>... [create options]
        Add member repositories to an existing set.
  drop <key> <repo>... [--force] [--delete-bookmarks] [-n|--dry-run]
        Remove member repositories from a set.
  remove <key> [--force] [--delete-bookmarks] [--archive] [-n|--dry-run]
        Remove the whole set. A kept clone member keeps the set.
  list [--json]
        List sets with their members, kinds, and bases.
  status [<key>] [--remote] [--json]
        Per member: kind, stale, uncommitted, commits, lag, behind,
        unpublished, merged. behind counts the commits of the base that
        <key> does not contain. status does not fetch: run 'sync' first.
        --remote also asks GitHub for a merged PR from branch <key>.
  sync [<key>...] [-n|--dry-run]
        Fetch for the members of the sets; without a key, for all sets. A
        clone member fetches upstream and its <key> from origin (a jj
        clone: the remotes of its git.fetch setting, when set). The
        repo/<repo> of linked members fetches once per run: for jj, only
        the remote branches of the bases and the <key> branches from
        origin.
        jj keeps the commits that become unreachable, so the fetch rebases
        nothing. sync runs no rebase.
  bookmark <key> [<repo>...]
        Run 'jj bookmark advance <key> --to @-' in each jj member.
  path <key> [<repo>]
        Print the absolute path of the set or of one member.
  prune [--apply]
        Report (and with --apply fix) drift between manifests, jj workspaces,
        and Git worktrees. --apply drops a member whose directory is gone
        (linked or clone). These are only reported, also with --apply:
        repository directories in a set that the manifest does not list;
        jj repo config directories of repositories under repo/ or
        worktree/ that are gone or have another config ID. prune deletes
        no member directory and no jj repo config directory.
  repos [--json]
        List repositories with worktree support status and the member kind
        that create would select.

Create options:
  --base <revset>          base for every member (default: trunk(), or the
                           release branch from a -v<M>.<m>.x key suffix); for
                           a clone member it must resolve in the clone too
  --base <repo>=<revset>   base for one member (repeatable)
  --adopt                  start from an existing <key> branch (local or on
                           origin) instead of creating it
  -n, --dry-run            print planned actions only

A clone member is made in this order: 'git clone --local --no-checkout'; the
branches and the remote origin that the clone copied are deleted; the remotes
upstream and origin (URLs and push URLs) and remote.upstream.gh-resolved of
repo/<repo>; for jj, 'jj git init --colocate', the jj repo config file of
repo/<repo>, and trunk() on the trunk branch of repo/<repo> at upstream;
a fetch of upstream (and origin with --adopt) in the clone; then the base and
the <key> branch. A failure deletes the clone and its jj repo config
directory. A repository that uses Git alternates cannot be a clone member.

Remove options:
  --force                  remove even with uncommitted or unpublished work;
                           linked jj members keep it as a commit in the
                           repository, linked Git-only members get a 'git
                           stash push -u' first, clone members fetch the
                           work that <key> does not hold into repo/<repo> as
                           the branch <key>-wip. Ignored files (build
                           output, .env) are deleted.
  --delete-bookmarks       forget the local <key> branch when it still points at
                           its base commit or its commits are on an upstream
                           branch; remote branches are never touched
  --archive                copy the manifest into the matching ticket/ folder

Before a clone member is deleted, its branch <key> is fetched into
repo/<repo> as the local branch <key>, fast-forward only, also with
--force. With --force, work that <key> does not contain goes to the
branch <key>-wip of repo/<repo> first. The command refuses before it
removes anything, also with --force, when the path of a clone is not a
plain directory, or when an existing clone has an unknown state, no
<key>, or work that a commit cannot hold (files that jj did not snapshot,
embedded repositories, submodules, assume-unchanged or skip-worktree
files). When the <key> of repo/<repo> is not an ancestor of the <key> of
the clone, the clone stays, also with --force, the other members are
removed, and the command exits 1. A clone whose directory is gone leaves
the manifest only with --force. After the fetch-back, the clone is
deleted, then its jj repo config directory (only the one named by its
.jj/repo/config-id).

Dry-run (-n) never creates, removes, or forgets anything, but computing member
state still snapshots each member like any jj command.

Exit codes: 0 ok, 1 refused by a guard or check, 2 usage error, 3 environment error.
USAGE
}

find_workspace_root() {
  local dir
  if [ -n "${LONGHORN_WORKSPACE_ROOT:-}" ]; then
    CDPATH='' cd -- "$LONGHORN_WORKSPACE_ROOT" && pwd -P
    return
  fi
  dir=$SCRIPT_DIR
  while [ ! -f "$dir/AGENTS.md" ] || [ ! -d "$dir/agent-skills" ] || [ ! -d "$dir/repo" ]; do
    if [ "$(dirname "$dir")" = "$dir" ]; then
      return 1
    fi
    dir=$(dirname "$dir")
  done
  printf '%s\n' "$dir"
}

# ---------------------------------------------------------------------------
# Command helpers

# log_command: log a planned or a run command; returns 1 in a dry run, when
# the caller must not run it.
log_command() {
  if [ "$DRY_RUN" = true ]; then
    info "[DRY-RUN] $*"
    return 1
  fi
  info "[EXEC] $*"
}

run() {
  log_command "$@" || return 0
  "$@" >&2
}

# run_quiet: as run, but the output of the command goes to stderr only when
# the command fails.
run_quiet() {
  log_command "$@" || return 0
  local out rc=0
  out=$("$@" 2>&1) || rc=$?
  [ "$rc" -eq 0 ] || printf '%s\n' "$out" >&2
  return "$rc"
}

jjq() {
  local repo=$1
  shift
  "${JJ[@]}" -R "$repo" --ignore-working-copy "$@"
}

jj_count() {
  local repo=$1 revset=$2 out
  out=$(jjq "$repo" log --no-graph -r "$revset" -T '"x\n"') || return 1
  printf '%s' "$out" | grep -c x || true
}

jj_commit() {
  local repo=$1 revset=$2
  jjq "$repo" log --no-graph -r "$revset" -T 'commit_id ++ "\n"'
}

jj_workspace_exists() {
  jjq "$1" workspace root --name "$2" >/dev/null 2>&1
}

json_or_null() {
  if [ -n "$1" ]; then printf '%s' "$1"; else printf 'null'; fi
}

# ---------------------------------------------------------------------------
# Keys

derive_slug() {
  local title=$1 cleaned word out='' next
  cleaned=$(printf '%s' "$title" |
    LC_ALL=C sed -E 's/^[[:space:]]*(\[[^]]*\][[:space:]]*)+//' |
    LC_ALL=C tr '[:upper:]' '[:lower:]' |
    LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
  local IFS=-
  for word in $cleaned; do
    next=${out:+$out-}$word
    [ "${#next}" -le "$SLUG_MAX" ] || break
    out=$next
  done
  printf '%s\n' "$out"
}

validate_key() {
  local key=$1
  if [ "${#key}" -gt "$KEY_MAX" ]; then
    usage_error "key '$key' is longer than $KEY_MAX characters"
  fi
  if ! [[ $key =~ $KEY_RE ]]; then
    usage_error "invalid key '$key': use <issue>-<slug> (e.g. 12345-key-title) or a <slug> starting with a letter; lowercase [a-z0-9] words joined by single hyphens"
  fi
  if ! git check-ref-format --branch "$key" >/dev/null 2>&1; then
    usage_error "key '$key' is not a valid branch name"
  fi
  if [ "$key" = default ]; then
    usage_error "key 'default' is reserved for the canonical jj workspace"
  fi
}

issue_of_key() {
  if [[ $1 =~ ^([1-9][0-9]*)- ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

release_of_key() {
  if [[ $1 =~ -(v[0-9]+\.[0-9]+\.x)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

# resolve_key <positional-key> <issue> <slug>
resolve_key() {
  local key=$1 issue=$2 slug=$3 title
  if [ -n "$issue" ]; then
    [ -z "$key" ] || usage_error "give either a key or --issue, not both"
    [[ $issue =~ ^[1-9][0-9]*$ ]] || usage_error "invalid issue number '$issue'"
    if [ -z "$slug" ]; then
      command -v gh >/dev/null 2>&1 || die "gh is required to derive the slug; pass --slug"
      title=$(gh issue view "$issue" -R "$ISSUE_REPO" --json title -q .title) ||
        die "unable to read the title of $ISSUE_REPO#$issue; pass --slug"
      slug=$(derive_slug "$title")
      [ -n "$slug" ] || die "issue title '$title' gives an empty slug; pass --slug"
      info "Slug from '$title': $slug"
    fi
    key="$issue-$slug"
  else
    [ -z "$slug" ] || usage_error "--slug requires --issue"
    [ -n "$key" ] || usage_error "missing key"
  fi
  validate_key "$key"
  printf '%s\n' "$key"
}

# ---------------------------------------------------------------------------
# Repositories and manifests

repo_dir() { printf 'repo/%s\n' "$1"; }
set_dir() { printf 'worktree/%s\n' "$1"; }
member_dir() { printf 'worktree/%s/%s\n' "$1" "$2"; }
manifest_path() { printf 'worktree/%s/worktree.json\n' "$1"; }

repo_vcs() {
  if [ -d "$(repo_dir "$1")/.jj" ]; then printf 'jj\n'; else printf 'git\n'; fi
}

# upstream_slug <dir>: the GitHub owner/name of the upstream remote of <dir>.
upstream_slug() {
  local url
  url=$(git -C "$1" remote get-url upstream 2>/dev/null) || return 1
  if [[ $url =~ github\.com[:/]([^/]+/[^/]+)$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]%.git}"
  else
    return 1
  fi
}

# git_trunk_ref <dir>: the upstream trunk branch of the Git repository <dir>.
git_trunk_ref() {
  local repo=$1
  if git -C "$repo" show-ref --verify --quiet refs/remotes/upstream/main; then
    printf 'upstream/main\n'
  elif git -C "$repo" show-ref --verify --quiet refs/remotes/upstream/master; then
    printf 'upstream/master\n'
  else
    return 1
  fi
}

# Translate a jj-style base into a Git revision for Git-only repositories.
# git_base <dir> <base>
git_base() {
  local repo=$1 base=$2
  case "$base" in
    'trunk()') git_trunk_ref "$repo" ;;
    *@*) printf '%s/%s\n' "${base#*@}" "${base%@*}" ;;
    *) printf '%s\n' "$base" ;;
  esac
}

manifest_require() {
  [ -f "$(manifest_path "$1")" ] || refuse "no worktree set '$1' (missing $(manifest_path "$1"))"
}

# manifest_write <path>: write stdin to <path>, only when stdin is one JSON
# object with a repos object. Thus a failed jq in front of it (no output)
# keeps the manifest as it is.
manifest_write() {
  local path=$1 tmp
  tmp=$(mktemp "$path.XXXX") || return 1
  if ! cat >"$tmp" ||
    ! jq -se 'length == 1 and (.[0] | type == "object" and (.repos | type) == "object")' "$tmp" >/dev/null 2>&1; then
    rm -f -- "$tmp"
    return 1
  fi
  mv -- "$tmp" "$path"
}

MANIFEST_VERSION=2
# Every manifest write gives the current version. A version 1 member has no
# kind and is a linked member; reads never rewrite a manifest.
# shellcheck disable=SC2016 # a jq program; jq binds $version.
MANIFEST_UPGRADE='.version = $version | .repos |= map_values(.kind //= "linked")'

manifest_init() {
  local key=$1 issue
  issue=$(issue_of_key "$key")
  jq -n --arg key "$key" --argjson issue "$(json_or_null "$issue")" \
    --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson version "$MANIFEST_VERSION" \
    '{version: $version, key: $key, issue: $issue, created: $created, repos: {}}' |
    manifest_write "$(manifest_path "$key")"
}

manifest_set_member() {
  local key=$1 repo=$2 kind=$3 vcs=$4 base=$5 base_commit=$6 path
  path=$(manifest_path "$key")
  jq --arg r "$repo" --arg kind "$kind" --arg vcs "$vcs" --arg base "$base" --arg bc "$base_commit" \
    --argjson version "$MANIFEST_VERSION" \
    '.repos[$r] = {kind: $kind, vcs: $vcs, base: $base, base_commit: $bc} | '"$MANIFEST_UPGRADE" \
    "$path" | manifest_write "$path"
}

manifest_del_member() {
  local key=$1 repo=$2 path
  path=$(manifest_path "$key")
  jq --arg r "$repo" --argjson version "$MANIFEST_VERSION" \
    'del(.repos[$r]) | '"$MANIFEST_UPGRADE" "$path" | manifest_write "$path"
}

manifest_members() {
  jq -r '.repos | keys[]' "$(manifest_path "$1")"
}

# manifest_valid <key>: the manifest of set <key> is one JSON object with a
# repos object, and each member entry is an object.
manifest_valid() {
  jq -se 'length == 1 and (.[0] | type == "object" and (.repos | type) == "object" and all(.repos[]; type == "object"))' \
    "$(manifest_path "$1")" >/dev/null 2>&1
}

# path_gone <path>: <path> does not exist, and its nearest existing parent
# is a directory that this user can search. Thus a path below a directory
# without search permission is not gone.
path_gone() {
  local p=$1
  { [ ! -e "$p" ] && [ ! -L "$p" ]; } || return 1
  while :; do
    p=$(dirname -- "$p")
    [ ! -e "$p" ] && [ ! -L "$p" ] || break
  done
  [ -d "$p" ] && [ -x "$p" ]
}

manifest_get() {
  jq -r --arg r "$2" --arg f "$3" '.repos[$r][$f] // empty' "$(manifest_path "$1")"
}

# Member kinds. linked: a Git worktree of repo/<name>, a jj workspace when the
# repository uses jj. clone: a local clone of repo/<name> with its own .git
# directory and, for jj, its own jj repository with the workspace 'default'.
# Only a version 1 member has no kind field.
member_kind() {
  jq -r --arg r "$2" '.repos[$r] | if has("kind") then .kind | tostring else "linked" end' \
    "$(manifest_path "$1")"
}


# The kind that create and add give to a new member of a repository: clone
# for a repository in UNSUPPORTED, else linked.
select_kind() {
  if [ -n "${UNSUPPORTED[$1]:-}" ]; then printf 'clone\n'; else printf 'linked\n'; fi
}

# The one place that selects where the state queries of a member run, from
# its kind; returns 1 for a kind that this script cannot handle. Sets:
#   Q_KIND     the member kind
#   Q_REPO     the repository that holds the member's branch
#   Q_WC       the revset of the member's working-copy commit in Q_REPO (jj)
#   Q_WS_NAME  the name of the member's jj workspace in Q_REPO (jj)
member_query_context() {
  local key=$1 r=$2
  Q_KIND=$(member_kind "$key" "$r")
  case "$Q_KIND" in
    linked) Q_REPO=$(repo_dir "$r"); Q_WC="\"$key\"@"; Q_WS_NAME=$key ;;
    clone) Q_REPO=$(member_dir "$key" "$r"); Q_WC=@; Q_WS_NAME=default ;;
    *) return 1 ;;
  esac
}

lock_set() {
  try_lock_set "$1" || refuse "another $SCRIPT_NAME run holds worktree set '$1'"
}

try_lock_set() {
  exec 9>"$(set_dir "$1")/.lock"
  flock -n 9
}

# Remove Git worktree metadata whose member directory under worktree/ is gone.
# Unlike 'git worktree prune' this leaves entries outside worktree/ alone.
# prune_set_worktree_entries <repo> [<key>]: with <key>, only the entries of
# set <key>, which the caller holds locked. Without <key>, the entries of
# each set that is not in PRUNE_SKIP_SETS and has no invalid manifest.
declare -A PRUNE_SKIP_SETS=()
prune_set_worktree_entries() {
  local repo=$1 own_key=${2:-} common meta target k found=0
  common=$(git -C "$repo" rev-parse --git-common-dir 2>/dev/null) || return 0
  case "$common" in /*) ;; *) common="$repo/$common" ;; esac
  for meta in "$common"/worktrees/*/; do
    [ -f "${meta}gitdir" ] || continue
    [ ! -e "${meta}locked" ] || continue
    target=$(cat "${meta}gitdir")
    # The metadata directory is resolved physically, as Git does; then -s
    # keeps a member path that is a symbolic link as it is.
    case "$target" in
      /*) ;;
      *) target=$(realpath -ms -- "$(realpath -- "$meta")/$target") || continue ;;
    esac
    case "$target" in "$ROOT/worktree/"*) ;; *) continue ;; esac
    # The gitdir file names <member>/.git: the member directory must be gone
    # too, else its files stay without their worktree metadata.
    path_gone "$target" || continue
    path_gone "${target%/.git}" || continue
    k=${target#"$ROOT/worktree/"}
    k=${k%%/*}
    if [ -n "$own_key" ]; then
      [ "$k" = "$own_key" ] || continue
    else
      [ -z "${PRUNE_SKIP_SETS[$k]:-}" ] || continue
      if [ -f "$(manifest_path "$k")" ] && ! manifest_valid "$k"; then continue; fi
    fi
    found=$((found + 1))
    run rm -rf -- "${meta%/}" || warn "unable to remove ${meta%/}"
  done
  PRUNED_ENTRIES=$found
}

# All repositories under repo/ (one or two levels deep).
all_repos() {
  local d
  for d in repo/*/; do
    d=${d%/}
    if [ -e "$d/.git" ]; then
      printf '%s\n' "${d#repo/}"
      continue
    fi
    local sub
    for sub in "$d"/*/; do
      sub=${sub%/}
      [ -e "$sub/.git" ] && printf '%s\n' "${sub#repo/}"
    done
  done
}

# ---------------------------------------------------------------------------
# key

cmd_key() {
  local key='' issue='' slug=''
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --issue) issue=${2:?--issue needs a value}; shift ;;
      --slug) slug=${2:?--slug needs a value}; shift ;;
      -*) usage_error "unknown option $1" ;;
      *) [ -z "$key" ] || usage_error "unexpected argument $1"; key=$1 ;;
    esac
    shift
  done
  resolve_key "$key" "$issue" "$slug"
}

# ---------------------------------------------------------------------------
# create / add

# A branch name that no key can be (keys are lowercase): HEAD of a new clone
# points to it, unborn, until the member starts on its base.
CLONE_UNBORN_BRANCH=WORKTREE_SH_UNBORN

# clone_config_dir <dir>: print the jj repo config directory of the jj
# repository <dir> ($XDG_CONFIG_HOME/jj/repos/<config-id>/), only when its
# name is the config ID in <dir>/.jj/repo/config-id.
clone_config_dir() {
  local dir=$1 id path
  [ -f "$dir/.jj/repo/config-id" ] || return 1
  id=$(cat "$dir/.jj/repo/config-id") || return 1
  [ -n "$id" ] || return 1
  path=$("${JJ[@]}" -R "$dir" --ignore-working-copy config path --repo 2>/dev/null) || return 1
  path=$(dirname "$path")
  [ "$(basename "$path")" = "$id" ] || return 1
  printf '%s\n' "$path"
}

# delete_clone <abs-dir>: delete a clone member directory, then its jj repo
# config directory, which is found before the directory is deleted.
delete_clone() {
  local dir=$1 cfg=''
  if [ "$DRY_RUN" = true ]; then
    # 'jj config path' can create a missing config directory.
    info "[DRY-RUN] rm -rf -- $dir, then its jj repo config directory (named by its .jj/repo/config-id)"
    return 0
  fi
  if ! cfg=$(clone_config_dir "$dir"); then
    cfg=''
    if [ -d "$dir/.jj" ]; then
      warn "unable to find the jj repo config directory of $dir; it stays under \$XDG_CONFIG_HOME/jj/repos/; show it to the user"
    fi
  fi
  run rm -rf -- "$dir" || return 1
  [ -z "$cfg" ] || run rm -rf -- "$cfg"
}

# clone_failed <repo> <abs-dir> <key> <message>: undo a clone member that
# was not completed, then stop.
clone_failed() {
  local r=$1 dir=$2 key=$3 msg=$4
  delete_clone "$dir" || die "$r: $msg; unable to delete the partial clone $dir; delete it by hand"
  die "$r: $msg; the partial clone is deleted; members created so far stay in $(manifest_path "$key")"
}

# Delete the local branches, their config, and the remote origin (the path
# of the canonical checkout, with its remote-tracking refs) that
# 'git clone --local' made, and leave HEAD unborn, so that jj starts on an
# empty working copy.
clone_drop_copied_refs() {
  local dir=$1 ref
  while IFS= read -r ref; do
    git -C "$dir" config --local --remove-section "branch.${ref#refs/heads/}" 2>/dev/null || true
    git -C "$dir" update-ref -d "$ref" || return 1
  done < <(git -C "$dir" for-each-ref --format='%(refname)' refs/heads/)
  git -C "$dir" remote remove origin || return 1
  git -C "$dir" symbolic-ref HEAD "refs/heads/$CLONE_UNBORN_BRANCH"
}

# clone_url <canonical> <url>: <url>, with a relative path made relative to
# the canonical checkout. A URL has a scheme or a colon before its first
# slash (scp-like syntax), as Git reads it.
clone_url() {
  case "$2" in
    /*|*://*) printf '%s\n' "$2" ;;
    *)
      if [[ ${2%%/*} == *:* ]]; then
        printf '%s\n' "$2"
      else
        (cd "$1" && realpath -m -- "$2")
      fi ;;
  esac
}

# clone_copy_remote <canonical> <clone> <name>: add remote <name> to the
# clone with the URLs that Git uses for the remote in the canonical checkout
# (after insteadOf), in order, and its push URLs when it has some. The log
# names the remote, not its URLs, which can hold credentials.
clone_copy_remote() {
  local repo=$1 dir=$2 name=$3 url
  local -a urls=()
  mapfile -t urls < <(git -C "$repo" remote get-url --all "$name" 2>/dev/null || true)
  [ "${#urls[@]}" -gt 0 ] || return 0
  if [ "$DRY_RUN" = true ]; then
    info "[DRY-RUN] add remote $name to the clone with the URLs of remote $name of $repo"
    return 0
  fi
  info "[EXEC] add remote $name to the clone with the URLs of remote $name of $repo"
  git -C "$dir" remote add "$name" "$(clone_url "$repo" "${urls[0]}")" >&2 || return 1
  for url in "${urls[@]:1}"; do
    git -C "$dir" config --add "remote.$name.url" "$(clone_url "$repo" "$url")" || return 1
  done
  git -C "$repo" config --get "remote.$name.pushurl" >/dev/null || return 0
  mapfile -t urls < <(git -C "$repo" remote get-url --push --all "$name")
  for url in "${urls[@]}"; do
    git -C "$dir" config --add "remote.$name.pushurl" "$(clone_url "$repo" "$url")" || return 1
  done
}

# clone_trunk_plan <canonical>: what to do with the trunk() alias of a clone
# of <canonical>. Prints 'set <alias>' (the trunk branch of the canonical
# checkout, on upstream), 'keep' (the canonical alias is a revset that names
# no single branch; the copied config holds it), or 'unset' (no trunk found).
clone_trunk_plan() {
  local repo=$1 value tref
  value=$(jjq "$repo" config list --repo 'revset-aliases."trunk()"' -T 'value.as_string() ++ "\n"' 2>/dev/null) || value=''
  if [ -n "$value" ]; then
    if [[ $value =~ ^([A-Za-z0-9._/-]+)@[A-Za-z0-9._-]+$ ]]; then
      printf 'set %s@upstream\n' "${BASH_REMATCH[1]}"
    else
      printf 'keep\n'
    fi
  elif tref=$(git_trunk_ref "$repo"); then
    printf 'set %s@upstream\n' "${tref#upstream/}"
  else
    printf 'unset\n'
  fi
}

# track_origin_bookmark <jj-repo> <key>: track <key>@origin.
track_origin_bookmark() {
  run "${JJ[@]}" -R "$1" bookmark track "$2" --remote=origin ||
    run "${JJ[@]}" -R "$1" bookmark track "$2@origin"
}

# create_clone_member <key> <repo> <base> <start>
# Make the clone member worktree/<key>/<repo>, in the order that the usage
# text gives. <start>: 'base' (a new branch <key> on <base>), 'local'
# (--adopt of the local branch <key> of the canonical checkout), or 'remote'
# (--adopt of <key>@origin). Sets CLONE_BASE_COMMIT to the base commit in the
# clone. A failure deletes the partial clone and its jj repo config
# directory, and stops the script.
create_clone_member() {
  local key=$1 r=$2 base=$3 start=$4
  local repo dest abs_repo dir vcs gh_resolved has_origin=false on_origin=false
  local cfg dest_cfg plan commit='' gb rev tref
  repo=$(repo_dir "$r")
  dest=$(member_dir "$key" "$r")
  abs_repo="$ROOT/$repo"
  dir="$ROOT/$dest"
  vcs=$(repo_vcs "$r")
  CLONE_BASE_COMMIT=''
  warn "$r: joins '$key' as a clone member, a local clone of $repo, because its builds fail in a linked member (${UNSUPPORTED[$r]:-}; $FIX_ISSUE_REF). The clone fetches by itself: fetch and rebase inside $dest."
  git -C "$repo" config --get remote.upstream.url >/dev/null || die "$r: $repo has no upstream remote"
  git -C "$repo" config --get remote.origin.url >/dev/null && has_origin=true
  gh_resolved=$(git -C "$repo" config --get remote.upstream.gh-resolved 2>/dev/null) || gh_resolved=''

  # Own the destination first, so that a cleanup never deletes a directory
  # that another writer made.
  if [ "$DRY_RUN" = false ]; then
    mkdir -- "$dir" || die "$r: unable to create $dir; nothing was cloned"
  fi
  run git clone --quiet --local --no-checkout --origin origin -- "$abs_repo" "$dir" ||
    clone_failed "$r" "$dir" "$key" "'git clone --local' failed"
  if [ "$DRY_RUN" = true ]; then
    info "[DRY-RUN] delete the branches and the remote origin ($repo) that the clone copied; leave HEAD unborn"
  else
    info "[EXEC] delete the branches and the remote origin ($repo) that the clone copied; leave HEAD unborn"
    clone_drop_copied_refs "$dir" >&2 || clone_failed "$r" "$dir" "$key" "unable to delete the copied refs"
  fi
  { clone_copy_remote "$repo" "$dir" upstream && clone_copy_remote "$repo" "$dir" origin; } ||
    clone_failed "$r" "$dir" "$key" "unable to copy the remotes of $repo"
  if [ -n "$gh_resolved" ]; then
    run git -C "$dir" config remote.upstream.gh-resolved "$gh_resolved" ||
      clone_failed "$r" "$dir" "$key" "unable to copy remote.upstream.gh-resolved"
  fi

  if [ "$vcs" = jj ]; then
    run_quiet "${JJ[@]}" git init --colocate "$dir" || clone_failed "$r" "$dir" "$key" "'jj git init --colocate' failed"
    # 'jj config path --repo' would create a config ID in a repository
    # without one; such a repository has no config file to copy.
    cfg=''
    if [ -f "$repo/.jj/repo/config-id" ]; then
      cfg=$(jjq "$repo" config path --repo 2>/dev/null) || cfg=''
    fi
    if [ -n "$cfg" ] && [ -f "$cfg" ]; then
      if [ "$DRY_RUN" = true ]; then
        info "[DRY-RUN] copy $cfg to the jj repo config file of the clone"
      else
        { dest_cfg=$(jjq "$dir" config path --repo) &&
          run cp -- "$cfg" "$dest_cfg"; } ||
          clone_failed "$r" "$dir" "$key" "unable to copy the jj repo config of $repo"
      fi
    fi
    # 'jj git init' writes its own trunk() alias, which can name a branch of
    # the canonical checkout.
    plan=$(clone_trunk_plan "$repo")
    case "$plan" in
      set\ *)
        run "${JJ[@]}" -R "$dir" --ignore-working-copy config set --repo 'revset-aliases."trunk()"' "${plan#set }" ||
          clone_failed "$r" "$dir" "$key" "unable to set trunk()" ;;
      unset)
        run "${JJ[@]}" -R "$dir" --ignore-working-copy config unset --repo 'revset-aliases."trunk()"' || true ;;
    esac
    run_quiet "${JJ[@]}" -R "$dir" --ignore-working-copy git fetch --remote upstream ||
      clone_failed "$r" "$dir" "$key" "fetching upstream failed"
    if [ "$start" != base ] && [ "$has_origin" = true ]; then
      run_quiet "${JJ[@]}" -R "$dir" --ignore-working-copy git fetch --remote origin ||
        clone_failed "$r" "$dir" "$key" "fetching origin failed"
    fi
    # A canonical alias kept as a revset must resolve in the clone too.
    if [ "$plan" = keep ] && [ "$DRY_RUN" = true ]; then
      info "[DRY-RUN] check that trunk() resolves in the clone; else set it to the upstream main or master"
    elif [ "$plan" = keep ]; then
      commit=$(jj_commit "$dir" 'trunk()' 2>/dev/null) || commit=''
      if { [ -z "$commit" ] || [[ $commit =~ ^0+$ ]]; } && tref=$(git_trunk_ref "$dir"); then
        warn "$r: the trunk() alias of $repo does not resolve in the clone; the clone uses ${tref#upstream/}@upstream"
        run "${JJ[@]}" -R "$dir" --ignore-working-copy config set --repo 'revset-aliases."trunk()"' "${tref#upstream/}@upstream" ||
          clone_failed "$r" "$dir" "$key" "unable to set trunk()"
      fi
      commit=''
    fi
  else
    run_quiet git -C "$dir" fetch --quiet upstream || clone_failed "$r" "$dir" "$key" "fetching upstream failed"
    if [ "$start" != base ] && [ "$has_origin" = true ]; then
      run_quiet git -C "$dir" fetch --quiet origin || clone_failed "$r" "$dir" "$key" "fetching origin failed"
    fi
  fi
  # Whether <key>@origin exists: in the clone after its fetch, or (dry run)
  # in the canonical checkout.
  if [ "$start" != base ]; then
    if [ "$DRY_RUN" = true ]; then
      git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$key" && on_origin=true
    else
      git -C "$dir" show-ref --verify --quiet "refs/remotes/origin/$key" && on_origin=true
    fi
  fi
  if [ "$vcs" = jj ] && [ "$on_origin" = true ]; then
    track_origin_bookmark "$dir" "$key" || clone_failed "$r" "$dir" "$key" "unable to track $key@origin"
  fi
  if [ "$start" = local ]; then
    # Forced: the tracking or the fetch of origin can have made <key> at the
    # origin tip; the clone starts where the canonical checkout is.
    run git -C "$dir" fetch --quiet "$abs_repo" "+refs/heads/$key:refs/heads/$key" ||
      clone_failed "$r" "$dir" "$key" "unable to fetch branch $key from $repo"
    if [ "$vcs" = jj ]; then
      run "${JJ[@]}" -R "$dir" --ignore-working-copy git import ||
        clone_failed "$r" "$dir" "$key" "'jj git import' failed"
    fi
  fi

  if [ "$DRY_RUN" = false ]; then
    if [ "$vcs" = jj ]; then
      commit=$(jj_commit "$dir" "$base" 2>/dev/null) ||
        clone_failed "$r" "$dir" "$key" "base '$base' does not resolve in the clone (a clone member has no local bookmarks of $repo)"
    else
      { gb=$(git_base "$dir" "$base") && commit=$(git -C "$dir" rev-parse --verify --quiet "$gb^{commit}"); } ||
        clone_failed "$r" "$dir" "$key" "base '$base' does not resolve in the clone (a clone member has no local branches of $repo)"
    fi
    [ "$(printf '%s\n' "$commit" | grep -c .)" -eq 1 ] ||
      clone_failed "$r" "$dir" "$key" "base '$base' must resolve to exactly one commit in the clone"
    [[ ! $commit =~ ^0+$ ]] ||
      clone_failed "$r" "$dir" "$key" "base '$base' resolves to the root commit in the clone"
  fi

  if [ "$vcs" = jj ]; then
    rev=$base
    [ "$start" = base ] || rev="bookmarks(exact:\"$key\")"
    run "${JJ[@]}" -R "$dir" new "$rev" || clone_failed "$r" "$dir" "$key" "'jj new $rev' failed"
    if [ "$start" = base ]; then
      run "${JJ[@]}" -R "$dir" bookmark create "$key" -r @- ||
        clone_failed "$r" "$dir" "$key" "unable to create bookmark $key"
    fi
  else
    [ "$DRY_RUN" = false ] || gb=$(git_base "$repo" "$base") || gb=$base
    case "$start" in
      base) run git -C "$dir" checkout --quiet --no-track -b "$key" "$gb" ;;
      local)
        run git -C "$dir" checkout --quiet "$key" &&
          { [ "$on_origin" = false ] || run git -C "$dir" branch --quiet --set-upstream-to="origin/$key" "$key"; } ;;
      remote) run git -C "$dir" checkout --quiet --track -b "$key" "origin/$key" ;;
    esac || clone_failed "$r" "$dir" "$key" "'git checkout' of $key failed"
  fi
  CLONE_BASE_COMMIT=$commit
}

cmd_create_or_add() {
  local mode=$1
  shift
  local key='' issue='' slug='' adopt=false
  local -a repos=() base_args=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --issue) [ "$mode" = create ] || usage_error "--issue is only valid for create"
        issue=${2:?--issue needs a value}; shift ;;
      --slug) [ "$mode" = create ] || usage_error "--slug is only valid for create"
        slug=${2:?--slug needs a value}; shift ;;
      --base) base_args+=("${2:?--base needs a value}"); shift ;;
      --adopt) adopt=true ;;
      -n|--dry-run) DRY_RUN=true ;;
      -*) usage_error "unknown option $1" ;;
      *) repos+=("$1") ;;
    esac
    shift
  done

  if [ -z "$issue" ]; then
    [ "${#repos[@]}" -gt 0 ] || usage_error "missing key"
    key=${repos[0]}
    repos=("${repos[@]:1}")
  fi
  key=$(resolve_key "$key" "$issue" "$slug")
  [ "${#repos[@]}" -gt 0 ] || usage_error "name at least one member repository"

  # Bases: global default, then per-repo overrides.
  local default_base='trunk()' release arg r global_base=''
  release=$(release_of_key "$key")
  [ -z "$release" ] || default_base="$release@upstream"
  declare -A base_of=() in_repos=()
  for r in "${repos[@]}"; do in_repos[$r]=1; done
  for arg in "${base_args[@]}"; do
    r=${arg%%=*}
    if [ "$r" != "$arg" ] && [ -n "${in_repos[$r]:-}" ]; then
      base_of[$r]=${arg#*=}
    else
      [ -z "$global_base" ] || usage_error "give at most one --base without a <repo>= prefix"
      global_base=$arg
    fi
  done
  [ -z "$global_base" ] || default_base=$global_base

  # Static checks on every member before any network or mutation.
  local -a errors=() all_members=("${repos[@]}")
  declare -A seen=() kind_of=()
  local set_path dest repo vcs other okind common
  set_path=$(set_dir "$key")
  if [ "$mode" = create ]; then
    [ ! -e "$set_path" ] || refuse "worktree set '$key' already exists; use 'add' to add members"
  else
    manifest_require "$key"
    [ "$DRY_RUN" = true ] || lock_set "$key"
    mapfile -t -O "${#all_members[@]}" all_members < <(manifest_members "$key")
  fi
  for r in "${repos[@]}"; do
    if ! [[ $r =~ $REPO_NAME_RE ]]; then
      errors+=("$r: invalid repository name"); continue
    fi
    if [ -n "${seen[$r]:-}" ]; then errors+=("$r: listed twice"); continue; fi
    seen[$r]=1
    # A clone member must not hold another member or sit inside one: its
    # cleanup deletes its whole directory, and jj would snapshot the other.
    for other in "${all_members[@]}"; do
      [[ $other == "$r/"* || $r == "$other/"* ]] || continue
      if [ "$mode" = add ] && [ -n "$(manifest_get "$key" "$other" vcs)" ]; then
        okind=$(member_kind "$key" "$other")
      else
        okind=$(select_kind "$other")
      fi
      if [ "$(select_kind "$r")" = clone ] || [ "$okind" = clone ]; then
        errors+=("$r: $other would be inside it or hold it; a clone member cannot hold or sit inside another member"); continue 2
      fi
    done
    repo=$(repo_dir "$r")
    dest=$(member_dir "$key" "$r")
    if [ ! -e "$repo/.git" ]; then errors+=("$r: $repo is not a Git repository"); continue; fi
    if [ "$mode" = add ] && [ -n "$(manifest_get "$key" "$r" vcs)" ]; then
      errors+=("$r: already a member of '$key'"); continue
    fi
    [ ! -e "$dest" ] || { errors+=("$r: $dest already exists"); continue; }
    vcs=$(repo_vcs "$r")
    if [ "$vcs" = jj ]; then
      command -v jj >/dev/null 2>&1 || die "jj is required for $repo"
    fi
    kind_of[$r]=$(select_kind "$r")
    if [ "${kind_of[$r]}" = clone ]; then
      # A clone of a repository with alternates gets them too, and a build
      # that copies the clone needs every object.
      common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)
      if [ -e "$common/objects/info/alternates" ]; then
        errors+=("$r: $repo uses Git alternates ($common/objects/info/alternates), so a clone member would too"); continue
      fi
      # A clone member has its own repository: the workspaces and worktrees
      # of repo/<name> do not concern it.
      continue
    fi
    if [ "$vcs" = jj ]; then
      if jj_workspace_exists "$repo" "$key"; then
        errors+=("$r: jj workspace '$key' already exists (see '$SCRIPT_NAME prune')"); continue
      fi
    else
      local wt_list
      wt_list=$(git -C "$repo" worktree list --porcelain)
      if [[ $'\n'$wt_list$'\n' == *$'\n'"branch refs/heads/$key"$'\n'* ]]; then
        errors+=("$r: branch '$key' is checked out in another worktree"); continue
      fi
    fi
  done
  if [ "${#errors[@]}" -gt 0 ]; then
    printf '  %s\n' "${errors[@]}" >&2
    refuse "nothing was created"
  fi

  # Fetch, then branch and base checks.
  declare -A start_of=() commit_of=() vcs_of=() track_of=()
  local base commit local_exists remote_exists gb
  for r in "${repos[@]}"; do
    repo=$(repo_dir "$r")
    vcs=$(repo_vcs "$r")
    vcs_of[$r]=$vcs
    base=${base_of[$r]:-$default_base}
    base_of[$r]=$base
    if [ "$DRY_RUN" = false ]; then
      if [ "$vcs" = jj ]; then
        run_quiet "${JJ[@]}" -R "$repo" --ignore-working-copy git fetch --remote upstream ||
          { errors+=("$r: fetching upstream failed"); continue; }
        if [ "$adopt" = true ] && git -C "$repo" remote get-url origin >/dev/null 2>&1; then
          run_quiet "${JJ[@]}" -R "$repo" --ignore-working-copy git fetch --remote origin ||
            { errors+=("$r: fetching origin failed"); continue; }
        fi
      else
        run_quiet git -C "$repo" fetch upstream || { errors+=("$r: fetching upstream failed"); continue; }
        if [ "$adopt" = true ] && git -C "$repo" remote get-url origin >/dev/null 2>&1; then
          run_quiet git -C "$repo" fetch origin || { errors+=("$r: fetching origin failed"); continue; }
        fi
      fi
    fi

    if [ "$vcs" = jj ]; then
      local_exists=$(jj_count "$repo" "bookmarks(exact:\"$key\")") || { errors+=("$r: unable to query bookmarks"); continue; }
      remote_exists=$(jj_count "$repo" "remote_bookmarks(exact:\"$key\", exact:\"origin\")") || remote_exists=0
      if [ "${kind_of[$r]}" = clone ]; then
        # The clone takes the Git refs of repo/<name>, also those that jj
        # has not imported yet.
        git -C "$repo" show-ref --verify --quiet "refs/heads/$key" && local_exists=$((local_exists + 1))
        git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$key" && remote_exists=$((remote_exists + 1))
      fi
      commit=$(jj_commit "$repo" "$base" 2>/dev/null) || { errors+=("$r: base '$base' is not a valid revision"); continue; }
    else
      local_exists=0; remote_exists=0
      git -C "$repo" show-ref --verify --quiet "refs/heads/$key" && local_exists=1
      git -C "$repo" show-ref --verify --quiet "refs/remotes/origin/$key" && remote_exists=1
      gb=$(git_base "$repo" "$base") || { errors+=("$r: unable to resolve base '$base'"); continue; }
      commit=$(git -C "$repo" rev-parse --verify --quiet "$gb^{commit}") || { errors+=("$r: base '$base' ($gb) is not a valid revision"); continue; }
    fi
    if [ "$(printf '%s\n' "$commit" | grep -c .)" -ne 1 ]; then
      errors+=("$r: base '$base' must resolve to exactly one commit"); continue
    fi
    commit_of[$r]=$commit

    if [ "$adopt" = true ]; then
      if [ "$local_exists" -gt 0 ]; then
        start_of[$r]=existing
      elif [ "$remote_exists" -gt 0 ]; then
        start_of[$r]=existing; track_of[$r]=1
      else
        errors+=("$r: --adopt needs a branch '$key' locally or on origin"); continue
      fi
    else
      if [ "$local_exists" -gt 0 ] || [ "$remote_exists" -gt 0 ]; then
        errors+=("$r: branch '$key' already exists (locally or on origin); use --adopt to continue it"); continue
      fi
      start_of[$r]=base
    fi
  done
  if [ "${#errors[@]}" -gt 0 ]; then
    printf '  %s\n' "${errors[@]}" >&2
    refuse "nothing was created"
  fi

  if [ "$DRY_RUN" = false ]; then
    if [ "$mode" = create ]; then
      mkdir -p worktree
      mkdir "$set_path" || refuse "worktree set '$key' already exists"
      lock_set "$key"
      manifest_init "$key"
    fi
  elif [ "$mode" = create ]; then
    info "[DRY-RUN] create $set_path and its manifest"
  else
    info "[DRY-RUN] add members to $(manifest_path "$key")"
  fi

  local abs_dest start
  for r in "${repos[@]}"; do
    repo=$(repo_dir "$r")
    dest=$(member_dir "$key" "$r")
    abs_dest="$ROOT/$dest"
    base=${base_of[$r]}
    if [ "$DRY_RUN" = false ]; then mkdir -p "$(dirname "$abs_dest")"; fi
    if [ "${kind_of[$r]}" = clone ]; then
      start=base
      if [ "${start_of[$r]}" = existing ]; then
        if [ -n "${track_of[$r]:-}" ]; then start=remote; else start=local; fi
      fi
      create_clone_member "$key" "$r" "$base" "$start"
      [ "$DRY_RUN" = true ] || commit_of[$r]=$CLONE_BASE_COMMIT
    elif [ "${vcs_of[$r]}" = jj ]; then
      start=$base
      if [ "${start_of[$r]}" = existing ]; then
        if [ -n "${track_of[$r]:-}" ]; then
          track_origin_bookmark "$repo" "$key" || die "$r: unable to track $key@origin"
        fi
        start="bookmarks(exact:\"$key\")"
      fi
      if ! run "${JJ[@]}" -R "$repo" workspace add --name "$key" -r "$start" "$abs_dest"; then
        if jj_workspace_exists "$repo" "$key"; then
          manifest_set_member "$key" "$r" "${kind_of[$r]}" jj "$base" "${commit_of[$r]}"
          die "$r: 'jj workspace add' failed after creating the workspace; inspect it, then run '$SCRIPT_NAME drop $key $r --force'"
        fi
        die "$r: 'jj workspace add' failed; members created so far stay in $(manifest_path "$key")"
      fi
      if [ "${start_of[$r]}" = base ]; then
        run "${JJ[@]}" -R "$abs_dest" bookmark create "$key" -r @- ||
          warn "$r: unable to create bookmark $key; create it with 'jj bookmark create $key -r @-' inside $dest"
      fi
    else
      gb=$(git_base "$repo" "$base")
      if [ "${start_of[$r]}" = existing ]; then
        if [ -n "${track_of[$r]:-}" ]; then
          run git -C "$repo" worktree add --relative-paths -b "$key" "$abs_dest" "origin/$key" ||
            die "$r: 'git worktree add' failed"
        else
          run git -C "$repo" worktree add --relative-paths "$abs_dest" "$key" || die "$r: 'git worktree add' failed"
        fi
      else
        run git -C "$repo" worktree add --relative-paths --no-track -b "$key" "$abs_dest" "$gb" ||
          die "$r: 'git worktree add' failed"
      fi
    fi
    if [ "$DRY_RUN" = false ]; then
      manifest_set_member "$key" "$r" "${kind_of[$r]}" "${vcs_of[$r]}" "$base" "${commit_of[$r]}"
    fi
    info "$r: $dest on branch $key (base $base)"
  done
  if [ "$DRY_RUN" = false ]; then
    info "Worktree set ready: $set_path. Work inside each member directory; push with 'jj git push --remote origin --bookmark $key'."
  fi
}

# ---------------------------------------------------------------------------
# Member state

# Sets S_* globals for one member. Branch facts (bookmark, commits, merged)
# come from the repository and are computed even when the member directory is
# gone; working-copy facts need the workspace. Every failed query sets S_ERROR
# so that guards fail closed.
member_state() {
  local key=$1 r=$2 remote=${3:-false}
  local repo dest out rc gb bm_commit pr
  repo=$(repo_dir "$r")
  dest=$(member_dir "$key" "$r")
  local known_kind=yes
  member_query_context "$key" "$r" || known_kind=no
  S_KIND=$Q_KIND
  S_VCS=$(manifest_get "$key" "$r" vcs)
  S_BASE=$(manifest_get "$key" "$r" base)
  S_BASE_COMMIT=$(manifest_get "$key" "$r" base_commit)
  S_PRESENT=yes; S_WORKSPACE=yes; S_STALE=no; S_UNCOMMITTED=no; S_COMMITS=0; S_LAG=0; S_BEHIND=0
  S_UNPUBLISHED=0; S_MERGED=no; S_BOOKMARK=ok; S_AT_BASE=no; S_PR=''; S_ERROR=''
  S_UNSUPPORTED=${UNSUPPORTED[$r]:-}

  [ -d "$dest" ] || S_PRESENT=no
  if [ "$known_kind" = no ]; then
    S_ERROR="unknown member kind '$S_KIND'"
    return 0
  fi
  # The branch of a clone member lives only in the clone.
  if [ "$S_KIND" = clone ]; then
    if [ "$S_PRESENT" = no ]; then
      S_WORKSPACE=no
      S_BOOKMARK=unknown
      S_ERROR="the clone $dest is gone"
      return 0
    fi
    # Without its own .git, Git and jj would find the workspace root.
    if [ ! -d "$dest/.git" ]; then
      S_WORKSPACE=no
      S_BOOKMARK=unknown
      S_ERROR="the clone $dest has no .git directory"
      return 0
    fi
  elif [ ! -e "$repo/.git" ]; then
    S_WORKSPACE=no
    S_ERROR="$repo is missing"
    return 0
  fi
  local query_repo=$Q_REPO wc_revset=$Q_WC

  if [ "$S_VCS" = jj ]; then
    jj_workspace_exists "$query_repo" "$Q_WS_NAME" || S_WORKSPACE=no
    # Snapshot the member so that queries from the repository see its files.
    if [ "$S_PRESENT" = yes ] && [ "$S_WORKSPACE" = yes ]; then
      rc=0
      out=$("${JJ[@]}" -R "$dest" log --no-graph -r @ -T 'empty' 2>&1) || rc=$?
      if [ "$rc" -ne 0 ]; then
        # Only a linked member shares its repository with other workspaces.
        if [ "$S_KIND" = linked ] && [[ ${out,,} == *stale* ]]; then
          S_STALE=yes
        else
          S_ERROR=${out%%$'\n'*}
          return 0
        fi
      fi
    fi
    out=$(jj_count "$query_repo" "bookmarks(exact:\"$key\")") || { S_ERROR="unable to query bookmark $key"; return 0; }
    if [ "$out" -eq 0 ]; then
      S_BOOKMARK=missing
    else
      S_COMMITS=$(jj_count "$query_repo" "($S_BASE)..bookmarks(exact:\"$key\")") ||
        { S_ERROR="base '$S_BASE' no longer resolves"; return 0; }
      # behind: the base commits that the branch does not contain.
      out=$(jj_count "$query_repo" "bookmarks(exact:\"$key\")..($S_BASE)") ||
        { S_ERROR="unable to count the commits of base '$S_BASE' that $key does not contain"; return 0; }
      S_BEHIND=$out
      bm_commit=$(jj_commit "$query_repo" "bookmarks(exact:\"$key\")") ||
        { S_ERROR="unable to resolve bookmark $key"; return 0; }
      if [ "$bm_commit" = "$S_BASE_COMMIT" ]; then
        S_AT_BASE=yes
      else
        out=$(jj_count "$query_repo" "bookmarks(exact:\"$key\") & ::remote_bookmarks(remote=exact:\"upstream\")") ||
          { S_ERROR="unable to compare $key with upstream"; return 0; }
        [ "$out" -eq 0 ] || S_MERGED=upstream
      fi
    fi
    if [ "$S_WORKSPACE" = yes ]; then
      out=$(jjq "$query_repo" log --no-graph -r "$wc_revset" -T 'empty') ||
        { S_ERROR="unable to read the working-copy commit of $key"; return 0; }
      [ "$out" != false ] || S_UNCOMMITTED=yes
      if [ "$S_BOOKMARK" = ok ]; then
        S_LAG=$(jj_count "$query_repo" "bookmarks(exact:\"$key\")..$wc_revset-") ||
          { S_ERROR="unable to compare $key with the working copy"; return 0; }
      fi
      S_UNPUBLISHED=$(jj_count "$query_repo" "(($S_BASE)..$wc_revset) ~ empty() ~ ::remote_bookmarks(exact:\"$key\", exact:\"origin\")") ||
        { S_ERROR="unable to count unpublished commits"; return 0; }
    fi
  else
    gb=$(git_base "$query_repo" "$S_BASE") || { S_ERROR="unable to resolve base $S_BASE"; return 0; }
    if git -C "$query_repo" show-ref --verify --quiet "refs/heads/$key"; then
      S_COMMITS=$(git -C "$query_repo" rev-list --count "$gb..refs/heads/$key" 2>/dev/null) ||
        { S_ERROR="base '$S_BASE' no longer resolves"; return 0; }
      out=$(git -C "$query_repo" rev-list --count "refs/heads/$key..$gb" 2>/dev/null) ||
        { S_ERROR="unable to count the commits of base '$S_BASE' that $key does not contain"; return 0; }
      S_BEHIND=$out
      bm_commit=$(git -C "$query_repo" rev-parse "refs/heads/$key")
      if [ "$bm_commit" = "$S_BASE_COMMIT" ]; then
        S_AT_BASE=yes
      else
        out=$(git -C "$query_repo" for-each-ref --contains "$bm_commit" --format='%(refname)' refs/remotes/upstream/) ||
          { S_ERROR="unable to compare $key with upstream"; return 0; }
        [ -z "$out" ] || S_MERGED=upstream
      fi
    else
      S_BOOKMARK=missing
    fi
    if [ "$S_PRESENT" = yes ]; then
      out=$(git -C "$dest" status --porcelain --untracked-files=normal) || { S_ERROR="git status failed in $dest"; return 0; }
      [ -z "$out" ] || S_UNCOMMITTED=yes
      if git -C "$query_repo" show-ref --verify --quiet "refs/remotes/origin/$key"; then
        S_UNPUBLISHED=$(git -C "$dest" rev-list --count HEAD "^$gb" "^refs/remotes/origin/$key") ||
          { S_ERROR="unable to count unpublished commits"; return 0; }
      else
        S_UNPUBLISHED=$(git -C "$dest" rev-list --count "$gb..HEAD") ||
          { S_ERROR="unable to count unpublished commits"; return 0; }
      fi
    else
      S_WORKSPACE=no
    fi
  fi

  if [ "$remote" = true ] && [ "$S_MERGED" = no ] && [ "$S_AT_BASE" = no ]; then
    local slug
    if slug=$(upstream_slug "$query_repo") && command -v gh >/dev/null 2>&1; then
      pr=$(gh pr list -R "$slug" --head "$key" --author @me --state merged --json url -q '.[0].url' 2>/dev/null) || pr=''
      if [ -n "$pr" ]; then S_MERGED='pr'; S_PR=$pr; fi
    fi
  fi
}

member_state_json() {
  jq -n --arg key "$1" --arg repo "$2" --arg kind "$S_KIND" --arg vcs "$S_VCS" --arg base "$S_BASE" \
    --arg present "$S_PRESENT" --arg workspace "$S_WORKSPACE" --arg stale "$S_STALE" \
    --arg uncommitted "$S_UNCOMMITTED" --argjson commits "$S_COMMITS" --argjson lag "$S_LAG" --argjson behind "$S_BEHIND" \
    --argjson unpublished "$S_UNPUBLISHED" --arg merged "$S_MERGED" --arg pr "$S_PR" \
    --arg bookmark "$S_BOOKMARK" --arg at_base "$S_AT_BASE" --arg unsupported "$S_UNSUPPORTED" --arg error "$S_ERROR" \
    '{key: $key, repo: $repo, kind: $kind, vcs: $vcs, base: $base, present: ($present == "yes"),
      workspace: ($workspace == "yes"), stale: ($stale == "yes"),
      uncommitted: ($uncommitted == "yes"), commits: $commits, lag: $lag, behind: $behind,
      unpublished: $unpublished, merged: $merged, pr: (if $pr == "" then null else $pr end),
      bookmark: $bookmark, at_base: ($at_base == "yes"),
      unsupported: (if $unsupported == "" then null else $unsupported end),
      error: (if $error == "" then null else $error end)}'
}

member_state_line() {
  local line="$1/$2: kind=$S_KIND "
  if [ -n "$S_ERROR" ]; then
    printf '%serror: %s\n' "$line" "$S_ERROR"
    return
  fi
  if [ "$S_PRESENT" = no ]; then
    printf '%smissing directory (workspace %s); run '\''%s prune'\''\n' "$line" "$S_WORKSPACE" "$SCRIPT_NAME"
    return
  fi
  line+="commits=$S_COMMITS lag=$S_LAG behind=$S_BEHIND uncommitted=$S_UNCOMMITTED unpublished=$S_UNPUBLISHED merged=$S_MERGED bookmark=$S_BOOKMARK"
  [ "$S_STALE" = no ] || line+=" STALE"
  [ -z "$S_PR" ] || line+=" pr=$S_PR"
  # A clone member is the working form of an unsupported repository.
  [ -z "$S_UNSUPPORTED" ] || [ "$S_KIND" = clone ] || line+=" UNSUPPORTED($S_UNSUPPORTED)"
  printf '%s\n' "$line"
}

all_keys() {
  local m
  for m in worktree/*/worktree.json; do
    [ -f "$m" ] || continue
    m=${m#worktree/}
    m=${m%/worktree.json}
    if [[ $m =~ $KEY_RE ]]; then printf '%s\n' "$m"; fi
  done
}

cmd_status() {
  local key='' remote=false json=false k r
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --remote) remote=true ;;
      --json) json=true ;;
      -*) usage_error "unknown option $1" ;;
      *) [ -z "$key" ] || usage_error "unexpected argument $1"; key=$1 ;;
    esac
    shift
  done
  local -a keys=()
  if [ -n "$key" ]; then
    validate_key "$key"
    manifest_require "$key"
    keys=("$key")
  else
    mapfile -t keys < <(all_keys)
  fi
  local -a objs=()
  for k in "${keys[@]}"; do
    while IFS= read -r r; do
      member_state "$k" "$r" "$remote"
      if [ "$json" = true ]; then
        objs+=("$(member_state_json "$k" "$r")")
      else
        member_state_line "$k" "$r"
      fi
    done < <(manifest_members "$k")
  done
  if [ "$json" = true ]; then
    if [ "${#objs[@]}" -eq 0 ]; then echo '[]'; else printf '%s\n' "${objs[@]}" | jq -s .; fi
  fi
}

# ---------------------------------------------------------------------------
# drop / remove

# Refs that the fetch-back writes in a clone member just before it fetches
# them; jj does not import this namespace, and the clone is deleted next.
FETCH_BACK_NS=refs/worktree-sh

# git_branch_commit <dir> <branch>: print the commit of a local branch, or
# nothing when the branch does not exist; return 1 when the lookup fails.
git_branch_commit() {
  local rc=0
  git -C "$1" show-ref --exists "refs/heads/$2" 2>/dev/null || rc=$?
  case "$rc" in
    0) git -C "$1" rev-parse --verify --quiet "refs/heads/$2^{commit}" ;;
    2) return 0 ;;
    *) return 1 ;;
  esac
}

# jj_bookmark_commit <repo> <name>: print the commit of a local bookmark, or
# nothing when it does not exist; return 1 when the lookup fails or the
# bookmark is conflicted.
jj_bookmark_commit() {
  local out err rc=0
  # jj warns about a name that matches no bookmark, the normal case here.
  err=$(mktemp) || return 1
  out=$(jjq "$1" bookmark list "exact:$2" \
    -T 'if(!remote, if(conflict, "conflict", if(normal_target, normal_target.commit_id(), "")) ++ "\n")' 2>"$err") || rc=$?
  grep -v '^Warning: No matching bookmarks for names: ' "$err" >&2 || true
  rm -f -- "$err"
  [ "$rc" -eq 0 ] || return 1
  out=$(printf '%s\n' "$out" | grep -v '^$') || out=''
  case "$out" in
    *conflict*|*$'\n'*) return 1 ;;
  esac
  printf '%s' "$out"
}

# git_wip_commit <dir> <key>: print a commit, on top of HEAD, of every file
# in <dir> that is not ignored. When the index differs from HEAD, the
# commit has a second parent that holds the index, as 'git stash' does. The
# commits get the date of HEAD, so the same work gives the same commit. The
# index and the files of <dir> do not change.
git_wip_commit() {
  local dir=$1 key=$2 head head_tree date itree wtree index tmp icommit
  local -a parents=()
  head=$(git -C "$dir" rev-parse --verify --quiet 'HEAD^{commit}') || return 1
  head_tree=$(git -C "$dir" rev-parse --verify --quiet "$head^{tree}") || return 1
  date=$(git -C "$dir" log -1 --format=%cD "$head") || return 1
  itree=$(git -C "$dir" write-tree) || return 1
  index=$(git -C "$dir" rev-parse --path-format=absolute --git-path index) || return 1
  tmp=$(mktemp) || return 1
  if ! { cp -- "$index" "$tmp" &&
    GIT_INDEX_FILE=$tmp git -C "$dir" add --all &&
    wtree=$(GIT_INDEX_FILE=$tmp git -C "$dir" write-tree); }; then
    rm -f -- "$tmp"
    return 1
  fi
  rm -f -- "$tmp" || return 1
  parents=(-p "$head")
  if [ "$itree" != "$head_tree" ]; then
    icommit=$(GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date \
      git -C "$dir" commit-tree "$itree" -p "$head" -m "index on $key") || return 1
    parents+=(-p "$icommit")
  fi
  GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date \
    git -C "$dir" commit-tree "$wtree" "${parents[@]}" -m "$SCRIPT_NAME remove $key: uncommitted work"
}

# described_copy <dir> <commit> <message>: print a commit with the tree,
# parents, authors, and dates of <commit>, and the description <message>.
# The same commit gives the same copy; <dir> changes only by a new object.
described_copy() {
  local dir=$1 commit=$2 msg=$3 p
  local -a f=() pargs=()
  mapfile -t f < <(git -C "$dir" show -s --format='%an%n%ae%n%aD%n%cn%n%ce%n%cD%n%T%n%P' "$commit")
  [ "${#f[@]}" -ge 7 ] && [ -n "${f[6]}" ] || return 1
  for p in ${f[7]:-}; do pargs+=(-p "$p"); done
  GIT_AUTHOR_NAME=${f[0]} GIT_AUTHOR_EMAIL=${f[1]} GIT_AUTHOR_DATE=${f[2]} \
    GIT_COMMITTER_NAME=${f[3]} GIT_COMMITTER_EMAIL=${f[4]} GIT_COMMITTER_DATE=${f[5]} \
    git -C "$dir" commit-tree "${f[6]}" "${pargs[@]}" -m "$msg"
}
keep_clone() { warn "$1: keeping the clone $2: $3"; }

# clone_inspect <key> <repo>: inspect a clone member before its removal.
# Sets CI_BLOCK (why the clone must stay also with --force, or empty),
# CI_DIRTY (yes: the working copy has changes), CI_WORK (yes: work that
# <key> does not contain), and CI_KEY (the commit of <key> in the clone).
# For jj, the working copy is snapshotted first.
clone_inspect() {
  local key=$1 r=$2 dest dir vcs base_commit stop out n=0 phys
  dest=$(member_dir "$key" "$r")
  dir="$ROOT/$dest"
  CI_BLOCK=''; CI_DIRTY=no; CI_WORK=no; CI_KEY=''
  { vcs=$(manifest_get "$key" "$r" vcs) && base_commit=$(manifest_get "$key" "$r" base_commit); } ||
    { CI_BLOCK="unable to read the manifest"; return 0; }
  # Removal deletes this directory: it must be the clone itself, with no
  # symbolic link on its path.
  phys=$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P) || phys=''
  if [ "$phys" != "$dir" ] || [ -L "$dir" ]; then
    CI_BLOCK="its path $dest is not a plain directory under $(set_dir "$key")"; return 0
  fi
  if [ ! -e "$(repo_dir "$r")/.git" ]; then
    CI_BLOCK="$(repo_dir "$r") is missing, so branch $key cannot be fetched back"; return 0
  fi
  if [ "$vcs" = jj ]; then
    # Without --ignore-working-copy: snapshot the working copy first.
    "${JJ[@]}" -R "$dir" log --no-graph -r @ -T '""' >/dev/null ||
      { CI_BLOCK="unable to snapshot its working copy"; return 0; }
  fi
  # Work that a commit of the clone cannot hold: files that jj did not
  # snapshot (too large, or not auto-tracked), embedded repositories and
  # submodules, and files that Git does not inspect (assume-unchanged,
  # skip-worktree). Git shows the first two as untracked.
  local tmp entry
  local -a entries=() lost=()
  tmp=$(mktemp) || { CI_BLOCK="unable to make a temporary file"; return 0; }
  # NUL-separated: Git quotes paths with special characters otherwise.
  if ! git -C "$dir" status --porcelain -z --untracked-files=all --ignore-submodules=none >"$tmp"; then
    rm -f -- "$tmp"; CI_BLOCK="git status failed"; return 0
  fi
  mapfile -d '' -t entries <"$tmp"
  [ "${#entries[@]}" -eq 0 ] || CI_DIRTY=yes
  for entry in "${entries[@]}"; do
    case "$entry" in
      '?? '*/) lost+=("${entry#?? }") ;;
      '?? '*) [ "$vcs" = git ] || lost+=("${entry#?? }") ;;
    esac
  done
  if [ "${#lost[@]}" -gt 0 ]; then
    rm -f -- "$tmp"
    CI_BLOCK="a commit cannot hold these files or directories, so they would be lost: ${lost[*]}; track them ('jj file track'), ignore, move, or delete them"
    return 0
  fi
  if ! git -C "$dir" ls-files -z -v -s >"$tmp"; then
    rm -f -- "$tmp"; CI_BLOCK="git ls-files failed"; return 0
  fi
  local rc=0
  grep -q -z -E '^(S|[a-z]) |^[A-Za-z] 160000 ' "$tmp" || rc=$?
  rm -f -- "$tmp"
  case "$rc" in
    0) CI_BLOCK="it has submodules, or files marked assume-unchanged or skip-worktree; remove them or clear the marks"; return 0 ;;
    1) ;;
    *) CI_BLOCK="unable to read the index flags"; return 0 ;;
  esac
  if [ "$vcs" = jj ]; then
    stop='root()'
    [ -z "$base_commit" ] || stop=$base_commit
    CI_KEY=$(jj_bookmark_commit "$dir" "$key") ||
      { CI_BLOCK="unable to resolve bookmark $key, or it is conflicted; resolve it inside the clone"; return 0; }
    n=$(jj_count "$dir" "(::@ ~ ::(bookmarks(exact:\"$key\") | remote_bookmarks() | $stop)) ~ empty()") ||
      { CI_BLOCK="unable to find work beyond $key"; return 0; }
    out=$(jjq "$dir" log --no-graph -r @ -T 'empty') || { CI_BLOCK="unable to read its working copy"; return 0; }
    if [ "$out" = true ]; then CI_DIRTY=no; else CI_DIRTY=yes; fi
  else
    CI_KEY=$(git_branch_commit "$dir" "$key") || { CI_BLOCK="unable to resolve branch $key"; return 0; }
    if [ -n "$CI_KEY" ]; then
      n=$(git -C "$dir" rev-list --count HEAD --not "$CI_KEY" --remotes ${base_commit:+"$base_commit"}) ||
        { CI_BLOCK="unable to find work beyond $key"; return 0; }
    fi
  fi
  if [ -z "$CI_KEY" ]; then
    CI_BLOCK="it has no branch $key to fetch back; create it again inside the clone (jj bookmark create $key -r <commit>, or git branch $key <commit>)"
    return 0
  fi
  if [ "$CI_DIRTY" = yes ] || [ "$n" -gt 0 ]; then CI_WORK=yes; fi
}

# clone_fetch_back <key> <repo> <force>: fetch the branch <key> of a clone
# member into the canonical checkout, fast-forward only, as the usage text
# describes. Returns 1, after a warning, when the clone must stay.
clone_fetch_back() {
  local key=$1 r=$2 force=$3
  local repo dest dir vcs dirty k_commit c_commit c_git c_wip wip='' out rc described
  repo=$(repo_dir "$r")
  dest=$(member_dir "$key" "$r")
  dir="$ROOT/$dest"
  vcs=$(manifest_get "$key" "$r" vcs) || { keep_clone "$r" "$dest" "unable to read the manifest"; return 1; }
  clone_inspect "$key" "$r"
  if [ -n "$CI_BLOCK" ]; then keep_clone "$r" "$dest" "$CI_BLOCK"; return 1; fi
  dirty=$CI_DIRTY
  k_commit=$CI_KEY
  if [ "$CI_WORK" = yes ] && [ "$force" = false ]; then
    keep_clone "$r" "$dest" "it has work that branch $key does not contain; commit it and run '$SCRIPT_NAME bookmark $key', or pass --force to keep it as branch $key-wip in $repo"
    return 1
  fi

  # The <key> and <key>-wip of the canonical checkout, from jj and from Git:
  # they must agree.
  { c_git=$(git_branch_commit "$repo" "$key") && c_wip=$(git_branch_commit "$repo" "$key-wip"); } ||
    { keep_clone "$r" "$dest" "unable to resolve branch $key or $key-wip in $repo"; return 1; }
  c_commit=$c_git
  if [ "$vcs" = jj ]; then
    run "${JJ[@]}" -R "$repo" --ignore-working-copy git import ||
      { keep_clone "$r" "$dest" "'jj git import' failed in $repo"; return 1; }
    { c_commit=$(jj_bookmark_commit "$repo" "$key") && out=$(jj_bookmark_commit "$repo" "$key-wip"); } ||
      { keep_clone "$r" "$dest" "unable to resolve bookmark $key or $key-wip in $repo, or one is conflicted; resolve it there first"; return 1; }
    # In a dry run without the import, a difference means that the real
    # run would import a changed Git branch first.
    if [ "$c_commit" != "$c_git" ] || [ "$out" != "$c_wip" ]; then
      keep_clone "$r" "$dest" "bookmark $key or $key-wip in $repo differs from its Git branch; run 'jj git import' there and check the bookmarks first"
      return 1
    fi
    c_wip=$out
  fi

  # 1. With --force, the work goes to <key>-wip, also when <key> diverges.
  if [ "$CI_WORK" = yes ]; then
    if [ "$vcs" = jj ] && [ "$dirty" = yes ]; then
      wip=$(jj_commit "$dir" @) &&
        described=$(jjq "$dir" log --no-graph -r @ -T 'if(conflict, "conflict", if(description, "yes"))') &&
        if [ -z "$described" ]; then
          # A working-copy commit without a description: a copy with one.
          # A conflicted commit stays as it is: a Git copy would lose the
          # jj conflict data.
          if [ "$DRY_RUN" = false ]; then
            wip=$(described_copy "$dir" "$wip" "$SCRIPT_NAME remove $key: uncommitted work")
          else
            info "[DRY-RUN] copy the working-copy commit of $dest with the description '$SCRIPT_NAME remove $key: uncommitted work'"
            wip=HEAD
          fi
        fi
    elif [ "$vcs" = jj ]; then
      wip=$(jj_commit "$dir" @-)
    elif [ "$dirty" = no ]; then
      wip=$(git -C "$dir" rev-parse --verify HEAD)
    elif [ "$DRY_RUN" = false ]; then
      wip=$(git_wip_commit "$dir" "$key")
    else
      info "[DRY-RUN] commit the files of $dest that are not ignored on top of HEAD, with a temporary index"
      wip=HEAD
    fi || { keep_clone "$r" "$dest" "unable to make a commit of its work"; return 1; }
    # A dry run makes no commit for a Git-only clone, so it cannot compare.
    if [ -n "$c_wip" ] && [ "$c_wip" != "$wip" ] && ! { [ "$DRY_RUN" = true ] && [ "$wip" = HEAD ]; }; then
      keep_clone "$r" "$dest" "branch $key-wip exists in $repo already ($c_wip); rename it there, then run again"
      return 1
    fi
    { run git -C "$dir" update-ref "$FETCH_BACK_NS/wip" "$wip" &&
      run git -C "$repo" fetch --quiet --no-tags "$dir" "$FETCH_BACK_NS/wip:refs/heads/$key-wip"; } ||
      { keep_clone "$r" "$dest" "unable to fetch its work into $repo as branch $key-wip"; return 1; }
    if [ "$DRY_RUN" = true ]; then
      info "[DRY-RUN] the work beyond $key would go to branch $key-wip in $repo"
    else
      if [ "$vcs" = jj ]; then
        { "${JJ[@]}" -R "$repo" --ignore-working-copy git import >&2 &&
          out=$(jj_bookmark_commit "$repo" "$key-wip") && [ "$out" = "$wip" ]; } ||
          { keep_clone "$r" "$dest" "bookmark $key-wip in $repo is not at $wip after the fetch; run 'jj git import' in $repo, then run again"; return 1; }
      fi
      info "$r: work beyond $key saved as branch $key-wip in $repo"
    fi
  fi

  # 2. and 3. Fast-forward only. The objects of the canonical checkout are
  # read without a fetch, so the check changes nothing.
  if [ -n "$c_commit" ] && [ "$c_commit" != "$k_commit" ]; then
    rc=0
    out=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || rc=2
    [ "$rc" -ne 0 ] ||
      GIT_ALTERNATE_OBJECT_DIRECTORIES="$out/objects" git -C "$dir" merge-base --is-ancestor "$c_commit" "$k_commit" || rc=$?
    case "$rc" in
      0) ;;
      1)
        keep_clone "$r" "$dest" "branch $key in $repo is not an ancestor of branch $key in the clone, so a fetch-back would not be a fast-forward"
        warn "$r:   $repo $key: $c_commit"
        warn "$r:   $dest $key: $k_commit"
        if [ "$vcs" = jj ]; then out="jj -R $repo bookmark rename $key $key-old"; else out="git -C $repo branch -m $key $key-old"; fi
        warn "$r: to keep both, rename the branch in $repo ('$out'), or rebase the work of the clone onto $c_commit; then run the command again for $r"
        return 1 ;;
      *)
        keep_clone "$r" "$dest" "unable to compare branch $key of $repo and of the clone"
        return 1 ;;
    esac
  fi
  if [ "$c_commit" != "$k_commit" ]; then
    { run git -C "$dir" update-ref "$FETCH_BACK_NS/key" "$k_commit" &&
      run git -C "$repo" fetch --quiet --no-tags "$dir" "$FETCH_BACK_NS/key:refs/heads/$key"; } ||
      { keep_clone "$r" "$dest" "unable to fetch branch $key into $repo"; return 1; }
  fi
  # 4. jj makes bookmarks of the fetched branches; check the result before
  # the clone goes.
  if [ "$vcs" = jj ] && [ "$DRY_RUN" = false ]; then
    { "${JJ[@]}" -R "$repo" --ignore-working-copy git import >&2 &&
      out=$(jj_bookmark_commit "$repo" "$key") && [ "$out" = "$k_commit" ]; } ||
      { keep_clone "$r" "$dest" "bookmark $key in $repo is not at $k_commit after the fetch; run 'jj git import' in $repo, then run again"; return 1; }
  fi
  if [ "$DRY_RUN" = true ]; then
    info "[DRY-RUN] branch $key would be fetched back into $repo at ${k_commit:0:12}"
  else
    info "$r: branch $key fetched back into $repo at ${k_commit:0:12}"
  fi
}

# remove_members <key> <force> <delete_bookmarks> <repo>...
remove_members() {
  local key=$1 force=$2 delete_bookmarks=$3
  shift 3
  local r repo dest
  local -a offenders=() errors=() blockers=()
  declare -A at_base_of=() merged_of=() present_of=() ws_of=() error_of=() dirty_of=() kind_of=() seen=()

  for r in "$@"; do
    if [ -n "${seen[$r]:-}" ]; then errors+=("$r: listed twice"); continue; fi
    seen[$r]=1
    # Removal deletes directories by this name; the manifest is input too.
    if ! [[ $r =~ $REPO_NAME_RE ]]; then errors+=("$r: invalid repository name"); continue; fi
    if [ -z "$(manifest_get "$key" "$r" vcs)" ]; then
      errors+=("$r: not a member of '$key'")
    elif ! member_query_context "$key" "$r"; then
      # Also with --force: this script does not know how to remove it.
      errors+=("$r: unknown member kind '$Q_KIND'")
    fi
  done
  if [ "${#errors[@]}" -gt 0 ]; then
    printf '  %s\n' "${errors[@]}" >&2
    refuse "nothing was removed"
  fi

  local phys
  for r in "$@"; do
    dest=$(member_dir "$key" "$r")
    # The removal of a clone member deletes its directory: the path must be
    # a plain directory of the set, or not exist at all.
    if [ "$(member_kind "$key" "$r")" = clone ] && { [ -e "$dest" ] || [ -L "$dest" ]; }; then
      phys=$(CDPATH='' cd -- "$dest" 2>/dev/null && pwd -P) || phys=''
      if [ "$phys" != "$ROOT/$dest" ]; then
        blockers+=("$r: $dest is not a plain directory under $(set_dir "$key")")
        continue
      fi
    fi
    member_state "$key" "$r"
    if [ "$S_STALE" = yes ]; then
      dest=$(member_dir "$key" "$r")
      run "${JJ[@]}" -R "$dest" workspace update-stale || warn "$r: update-stale failed"
      [ "$DRY_RUN" = true ] || member_state "$key" "$r"
    fi
    [ -z "$S_ERROR" ] || errors+=("$r: $S_ERROR")
    error_of[$r]=$S_ERROR
    kind_of[$r]=$S_KIND
    present_of[$r]=$S_PRESENT
    ws_of[$r]=$S_WORKSPACE
    at_base_of[$r]=$S_AT_BASE
    merged_of[$r]=$S_MERGED
    dirty_of[$r]=$S_UNCOMMITTED
    if [ "$S_PRESENT" = yes ] && { [ "$S_UNCOMMITTED" = yes ] || [ "$S_UNPUBLISHED" -gt 0 ]; }; then
      offenders+=("$r: uncommitted=$S_UNCOMMITTED unpublished=$S_UNPUBLISHED")
    fi
    # A clone member that would stay also with --force stops the command
    # before any member is removed.
    if [ "$S_KIND" = clone ] && [ "$S_PRESENT" = yes ] && [ -n "$S_ERROR" ]; then
      blockers+=("$r: its state is unknown ($S_ERROR), so branch $key cannot be fetched back")
    elif [ "$S_KIND" = clone ] && [ "$S_PRESENT" = yes ]; then
      clone_inspect "$key" "$r"
      if [ -n "$CI_BLOCK" ]; then
        blockers+=("$r: $CI_BLOCK")
      elif [ "$CI_WORK" = yes ] && [ "$S_UNCOMMITTED" = no ] && [ "$S_UNPUBLISHED" -eq 0 ]; then
        offenders+=("$r: work that branch $key does not contain")
      fi
    fi
  done
  if [ "${#blockers[@]}" -gt 0 ]; then
    printf '  %s\n' "${blockers[@]}" >&2
    refuse "a clone member cannot be fetched back safely, also with --force; nothing was removed"
  fi
  if [ "${#errors[@]}" -gt 0 ] && [ "$force" = false ]; then
    printf '  %s\n' "${errors[@]}" >&2
    refuse "unable to inspect every member; fix the errors or use --force"
  fi
  if [ "${#offenders[@]}" -gt 0 ] && [ "$force" = false ]; then
    printf '  %s\n' "${offenders[@]}" >&2
    refuse "work would be left behind; commit and push it, or pass --force (linked jj members keep it as a commit, linked Git-only members stash it, clone members fetch the work that $key does not hold into branch $key-wip)"
  fi

  for r in "$@"; do
    repo=$(repo_dir "$r")
    dest=$(member_dir "$key" "$r")
    if [ "${kind_of[$r]}" = clone ]; then
      # The clone can hold the only copy of its branch: fetch it back, also
      # with --force, before the clone is deleted.
      if [ "${present_of[$r]}" = no ]; then
        warn "$r: the clone $dest is gone; there is nothing to fetch back"
      else
        clone_fetch_back "$key" "$r" "$force" || { R_KEPT+=("$r"); continue; }
        delete_clone "$ROOT/$dest" || die "$r: unable to delete the clone $dest; branch $key is in $repo now"
      fi
    elif [ "$(manifest_get "$key" "$r" vcs)" = jj ]; then
      if [ "${present_of[$r]}" = yes ] && [ "${ws_of[$r]}" = yes ]; then
        run "${JJ[@]}" -R "$repo" workspace remove "$key" || die "$r: 'jj workspace remove' failed"
      elif [ "${ws_of[$r]}" = yes ]; then
        run "${JJ[@]}" -R "$repo" workspace forget "$key" || die "$r: 'jj workspace forget' failed"
      elif [ "${present_of[$r]}" = yes ]; then
        warn "$r: $dest exists but jj has no workspace '$key'; leaving the directory in place"
      fi
    else
      if [ "${present_of[$r]}" = yes ]; then
        if [ "${dirty_of[$r]}" = yes ]; then
          # Only reachable with --force: keep the work in the shared stash.
          run git -C "$dest" stash push --include-untracked -m "$SCRIPT_NAME remove $key" ||
            die "$r: unable to stash uncommitted work; nothing removed for this member"
          info "$r: uncommitted work stashed; see 'git -C $repo stash list'"
        fi
        run git -C "$repo" worktree remove --force "$ROOT/$dest" || die "$r: 'git worktree remove' failed"
      fi
    fi
    [ "${kind_of[$r]}" = clone ] || prune_set_worktree_entries "$repo" "$key"

    if [ "$delete_bookmarks" = true ]; then
      if [ -n "${error_of[$r]}" ]; then
        warn "$r: keeping branch $key because its state is unknown (${error_of[$r]})"
      elif [ "${at_base_of[$r]}" = yes ] || [ "${merged_of[$r]}" != no ]; then
        if [ "${kind_of[$r]}" = clone ] && [ "$DRY_RUN" = true ]; then
          info "[DRY-RUN] forget the fetched-back branch $key in $repo"
        elif [ "$(manifest_get "$key" "$r" vcs)" = jj ]; then
          if [ "$(jj_count "$repo" "bookmarks(exact:\"$key\")")" -gt 0 ]; then
            run "${JJ[@]}" -R "$repo" --ignore-working-copy bookmark forget "exact:$key" ||
              warn "$r: unable to forget bookmark $key"
          fi
        elif git -C "$repo" show-ref --verify --quiet "refs/heads/$key"; then
          run git -C "$repo" branch -D "$key" || warn "$r: unable to delete branch $key"
        fi
      else
        warn "$r: keeping branch $key: it has commits that no upstream branch contains (a rebase or squash merge looks like this too; check the PR, then 'jj bookmark forget $key' in $repo)"
      fi
    fi
    if [ "$DRY_RUN" = false ]; then manifest_del_member "$key" "$r"; fi
    if [ "$DRY_RUN" = true ]; then info "[DRY-RUN] $r: would be removed from $key"; else info "$r: removed from $key"; fi
  done
}

parse_remove_opts() {
  R_FORCE=false; R_DELETE_BOOKMARKS=false; R_ARCHIVE=false; R_ARGS=(); R_KEPT=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --force) R_FORCE=true ;;
      --delete-bookmarks) R_DELETE_BOOKMARKS=true ;;
      --archive) R_ARCHIVE=true ;;
      -n|--dry-run) DRY_RUN=true ;;
      -*) usage_error "unknown option $1" ;;
      *) R_ARGS+=("$1") ;;
    esac
    shift
  done
}

cmd_drop() {
  parse_remove_opts "$@"
  [ "$R_ARCHIVE" = false ] || usage_error "--archive is only valid for remove"
  [ "${#R_ARGS[@]}" -ge 2 ] || usage_error "usage: drop <key> <repo>..."
  local key=${R_ARGS[0]}
  validate_key "$key"
  manifest_require "$key"
  [ "$DRY_RUN" = true ] || lock_set "$key"
  remove_members "$key" "$R_FORCE" "$R_DELETE_BOOKMARKS" "${R_ARGS[@]:1}"
  if [ "${#R_KEPT[@]}" -gt 0 ] && [ "$DRY_RUN" = true ]; then
    refuse "[DRY-RUN] would keep clone member(s) ${R_KEPT[*]} (see the warnings above) and remove the other members"
  elif [ "${#R_KEPT[@]}" -gt 0 ]; then
    refuse "kept clone member(s) ${R_KEPT[*]} (see the warnings above); the other members were removed"
  fi
}

cmd_remove() {
  parse_remove_opts "$@"
  [ "${#R_ARGS[@]}" -eq 1 ] || usage_error "usage: remove <key>"
  local key=${R_ARGS[0]} set_path issue
  local -a members=()
  validate_key "$key"
  manifest_require "$key"
  set_path=$(set_dir "$key")
  [ "$DRY_RUN" = true ] || lock_set "$key"
  # A removal that keeps a clone member keeps the manifest from before it
  # in $kept_path, for the archive of a later removal.
  local snapshot='' kept_path="$set_path/.worktree-archive.json"
  if [ "$R_ARCHIVE" = true ] && [ "$DRY_RUN" = false ]; then
    snapshot=$(mktemp)
    if [ -f "$kept_path" ]; then
      # The kept copy, with the members that were added since.
      jq -s '.[0] as $kept | .[1] as $now | $kept | .repos = ($kept.repos + $now.repos)' \
        "$kept_path" "$(manifest_path "$key")" >"$snapshot"
    else
      cp "$(manifest_path "$key")" "$snapshot"
    fi
  fi
  mapfile -t members < <(manifest_members "$key")
  if [ "${#members[@]}" -gt 0 ]; then
    remove_members "$key" "$R_FORCE" "$R_DELETE_BOOKMARKS" "${members[@]}"
  fi
  if [ "${#R_KEPT[@]}" -gt 0 ]; then
    if [ "$DRY_RUN" = true ]; then
      refuse "[DRY-RUN] would keep clone member(s) ${R_KEPT[*]} (see the warnings above), $set_path, and its manifest, and remove the other members"
    fi
    if [ -n "$snapshot" ]; then
      manifest_write "$kept_path" <"$snapshot"
      rm -f "$snapshot"
    fi
    refuse "kept clone member(s) ${R_KEPT[*]} (see the warnings above); the other members were removed; $set_path and its manifest stay"
  fi
  if [ "$DRY_RUN" = true ]; then
    info "[DRY-RUN] remove $(manifest_path "$key") and $set_path"
    return 0
  fi
  if [ "$R_ARCHIVE" = true ]; then
    issue=$(issue_of_key "$key")
    if [ -n "$issue" ]; then
      local -a matches=()
      shopt -s nullglob
      matches=(ticket/*-"$issue"-*/)
      shopt -u nullglob
      if [ "${#matches[@]}" -eq 1 ]; then
        cp "$snapshot" "${matches[0]}worktree-$key.json"
        info "Archived manifest to ${matches[0]}worktree-$key.json"
      else
        warn "archive skipped: ${#matches[@]} ticket directories match issue $issue"
      fi
    else
      warn "archive skipped: '$key' is not bound to an issue"
    fi
    rm -f "$snapshot"
  fi
  rm -f "$(manifest_path "$key")" "$set_path/.lock" "$kept_path"
  if rmdir "$set_path" 2>/dev/null; then
    info "Removed worktree set $key"
  else
    warn "$set_path still holds files that belong to no member; show them to the user before deleting them by hand:"
    ls -A "$set_path" >&2
  fi
}

# ---------------------------------------------------------------------------
# list / path / bookmark

cmd_list() {
  local json=false k
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) json=true ;;
      *) usage_error "unexpected argument $1" ;;
    esac
    shift
  done
  local -a manifests=()
  for k in $(all_keys); do manifests+=("$(manifest_path "$k")"); done
  if [ "$json" = true ]; then
    # A version 1 member has no kind; show it as linked.
    if [ "${#manifests[@]}" -eq 0 ]; then echo '[]'; else jq -s 'map(.repos |= map_values(.kind //= "linked"))' "${manifests[@]}"; fi
    return 0
  fi
  for k in "${manifests[@]}"; do
    jq -r '"\(.key)\tissue=\(.issue // "-")\t" + ([.repos | to_entries[] | "\(.key)[\(.value.kind // "linked")](\(.value.base))"] | join(" "))' "$k"
  done
}

cmd_path() {
  [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage_error "usage: path <key> [<repo>]"
  validate_key "$1"
  manifest_require "$1"
  if [ "$#" -eq 2 ]; then
    [ -n "$(manifest_get "$1" "$2" vcs)" ] || refuse "$2 is not a member of '$1'"
    printf '%s/%s\n' "$ROOT" "$(member_dir "$1" "$2")"
  else
    printf '%s/%s\n' "$ROOT" "$(set_dir "$1")"
  fi
}

cmd_bookmark() {
  [ "$#" -ge 1 ] || usage_error "usage: bookmark <key> [<repo>...]"
  local key=$1 r rc=0
  shift
  validate_key "$key"
  manifest_require "$key"
  lock_set "$key"
  local -a members=("$@")
  [ "${#members[@]}" -gt 0 ] || mapfile -t members < <(manifest_members "$key")
  for r in "${members[@]}"; do
    case "$(manifest_get "$key" "$r" vcs)" in
      jj) run "${JJ[@]}" -R "$(member_dir "$key" "$r")" bookmark advance "$key" --to @- || {
            warn "$r: unable to advance $key"; rc=$EXIT_REFUSED; } ;;
      git) info "$r: Git branches follow commits; nothing to do" ;;
      *) warn "$r: not a member of '$key'"; rc=$EXIT_REFUSED ;;
    esac
  done
  return "$rc"
}

# ---------------------------------------------------------------------------
# sync

# sync_base_ref <dir> <vcs> <base>: print '<remote> <branch>', the remote
# branch that base <base> follows: the branch of a <branch>@<remote> base,
# or the branch of trunk() for the base trunk(); nothing for another base.
sync_base_ref() {
  local dir=$1 vcs=$2 base=$3 value='' tref
  local re='^([A-Za-z0-9._/-]+)@([A-Za-z0-9._-]+)$'
  if [[ $base =~ $re ]]; then
    printf '%s %s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
    return 0
  fi
  [ "$base" = 'trunk()' ] || return 0
  if [ "$vcs" = jj ]; then
    value=$(jjq "$dir" config get 'revset-aliases."trunk()"' 2>/dev/null) || value=''
  fi
  if [[ $value =~ $re ]]; then
    printf '%s %s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
  elif tref=$(git_trunk_ref "$dir"); then
    printf 'upstream %s\n' "${tref#upstream/}"
  fi
}

# jj_fetch_remotes <dir>: print the remotes of the git.fetch setting of the
# jj repository <dir>, one per line; nothing when it is not set.
jj_fetch_remotes() {
  local value
  # One JSON value per config level; the last level wins.
  value=$(jjq "$1" config list git.fetch -T 'json(value) ++ "\n"' 2>/dev/null | tail -n 1) || return 0
  [ -n "$value" ] || return 0
  printf '%s\n' "$value" | jq -r 'if type == "array" then .[] else . end'
}

# sync_fetch_jj <dir> <remote> <branch>...: fetch the branches ('*': all)
# from <remote> into the jj repository <dir>.
# Commits that become unreachable stay, so no commit is rebased.
sync_fetch_jj() {
  local dir=$1 remote=$2 b
  shift 2
  local -a args=()
  for b in "$@"; do
    # '*' is all branches, also those that a fetch-bookmarks setting omits.
    if [ "$b" = '*' ]; then args=(--branch '*'); break; fi
    args+=(--branch "exact:$b")
  done
  run_quiet "${JJ[@]}" -R "$dir" --ignore-working-copy --config git.abandon-unreachable-commits=false \
    git fetch --remote "$remote" "${args[@]}"
}

# sync [<key>...]: fetch for every member of the sets, all sets without a
# key; returns 1 when a fetch fails or a member cannot be fetched.
cmd_sync() {
  local k r dir vcs base ref phys fd rc=0 fetched_count=0 out what rem
  local -a keys=() members=() order=() branches=() remotes=() wanted=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -n|--dry-run) DRY_RUN=true ;;
      -*) usage_error "unknown option $1" ;;
      *) keys+=("$1") ;;
    esac
    shift
  done
  [ "${#keys[@]}" -gt 0 ] || mapfile -t keys < <(all_keys)
  for k in "${keys[@]}"; do
    validate_key "$k"
    manifest_require "$k"
  done
  # Lock every set before the first fetch; the locks stay until the script
  # ends. Two descriptors of one lock file would block each other.
  declare -A locked=() t_vcs=() t_label=() t_remotes=() t_need=() t_br=()
  if [ "$DRY_RUN" = false ]; then
    for k in "${keys[@]}"; do
      [ -z "${locked[$k]:-}" ] || continue
      locked[$k]=1
      exec {fd}>"$(set_dir "$k")/.lock"
      flock -n "$fd" || refuse "another $SCRIPT_NAME run holds worktree set '$k'; nothing was fetched"
    done
  fi

  # One fetch target per repository directory: a clone, or a canonical
  # checkout that linked members of several sets can share. Per remote,
  # t_br holds the branches to fetch; '*' means all of them.
  for k in "${keys[@]}"; do
    # 'input' fails on an empty file; a manifest needs a repos object.
    out=$(jq -rn 'input | if (.repos | type) == "object" then .repos | keys[] else error("no repos object") end' \
      "$(manifest_path "$k")" 2>&1) ||
      { warn "$k: unable to read $(manifest_path "$k") ($out); not fetched"; rc=$EXIT_REFUSED; continue; }
    mapfile -t members <<<"$out"
    for r in "${members[@]}"; do
      [ -n "$r" ] || continue
      if ! [[ $r =~ $REPO_NAME_RE ]]; then
        warn "$k/$r: invalid repository name in the manifest; not fetched"; rc=$EXIT_REFUSED; continue
      fi
      if ! member_query_context "$k" "$r"; then
        warn "$k/$r: unknown member kind '$Q_KIND'; not fetched"; rc=$EXIT_REFUSED; continue
      fi
      dir=$Q_REPO
      if [ "$Q_KIND" = clone ]; then
        vcs=$(manifest_get "$k" "$r" vcs)
        if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
          warn "$k/$r: the clone $dir is gone; not fetched"; rc=$EXIT_REFUSED; continue
        fi
        # A symbolic link could lead the fetch into another repository.
        phys=$(CDPATH='' cd -- "$dir" 2>/dev/null && pwd -P) || phys=''
        if [ "$phys" != "$ROOT/$dir" ]; then
          warn "$k/$r: $dir is not a plain directory under $(set_dir "$k"); not fetched"; rc=$EXIT_REFUSED; continue
        fi
        if [ ! -d "$dir/.git" ]; then
          warn "$k/$r: the clone $dir has no .git directory; not fetched"; rc=$EXIT_REFUSED; continue
        fi
      else
        vcs=$(repo_vcs "$r")
        if [ ! -e "$dir/.git" ]; then
          warn "$k/$r: $dir is missing; not fetched"; rc=$EXIT_REFUSED; continue
        fi
      fi
      case "$vcs" in
        jj|git) ;;
        *) warn "$k/$r: unknown vcs '$vcs' in the manifest; not fetched"; rc=$EXIT_REFUSED; continue ;;
      esac
      if [ -z "${t_vcs[$dir]:-}" ]; then
        order+=("$dir"); t_vcs[$dir]=$vcs; t_label[$dir]="$k/$r"
      else
        t_label[$dir]+=", $k/$r"
      fi
      # Remotes: a jj clone takes those of its git.fetch setting when it has
      # one; else upstream and origin. upstream is required.
      wanted=()
      [ "$Q_KIND" != clone ] || [ "$vcs" != jj ] || mapfile -t wanted < <(jj_fetch_remotes "$dir")
      [ "${#wanted[@]}" -gt 0 ] || wanted=(upstream origin)
      t_need[$dir]+=upstream$'\n'
      for rem in "${wanted[@]}"; do
        t_remotes[$dir]+="$rem"$'\n'
        if [ "$vcs" = git ] || { [ "$Q_KIND" = clone ] && [ "$rem" != origin ]; }; then
          t_br["$dir $rem"]+='*'$'\n'
        elif [ "$rem" = origin ]; then
          t_br["$dir $rem"]+="$k"$'\n'
        fi
      done
      # The remote branch of the base, for behind; required.
      base=$(manifest_get "$k" "$r" base)
      ref=$(sync_base_ref "$dir" "$vcs" "$base")
      if [ -z "$ref" ]; then
        warn "$k/$r: sync cannot fetch base '$base' (only trunk() and <branch>@<remote> bases); behind can stay old"
        rc=$EXIT_REFUSED
      else
        t_remotes[$dir]+="${ref%% *}"$'\n'
        t_need[$dir]+="${ref%% *}"$'\n'
        t_br["$dir ${ref%% *}"]+="${ref#* }"$'\n'
      fi
    done
  done

  # A jj fetch in a canonical checkout takes only the branches that its
  # members need, because the other branches can belong to other tickets
  # (repo/AGENTS.md). A Git fetch moves no local branch, so it takes all.
  for dir in "${order[@]}"; do
    mapfile -t remotes < <(printf '%s' "${t_need[$dir]}" | awk 'NF && !seen[$0]++')
    for rem in "${remotes[@]}"; do
      if ! git -C "$dir" remote get-url "$rem" >/dev/null 2>&1; then
        warn "${t_label[$dir]}: $dir has no remote $rem; not fetched"; rc=$EXIT_REFUSED
      fi
    done
    mapfile -t remotes < <(printf '%s' "${t_remotes[$dir]}" | awk 'NF && !seen[$0]++')
    what=''
    for rem in "${remotes[@]}"; do
      # A missing required remote is reported above.
      git -C "$dir" remote get-url "$rem" >/dev/null 2>&1 || continue
      mapfile -t branches < <(printf '%s' "${t_br["$dir $rem"]:-}" | awk 'NF && !seen[$0]++')
      if [ "${#branches[@]}" -eq 0 ]; then continue; fi
      if [ "${t_vcs[$dir]}" = git ]; then
        run_quiet git -C "$dir" fetch --quiet "$rem"
      else
        sync_fetch_jj "$dir" "$rem" "${branches[@]}"
      fi || { warn "${t_label[$dir]}: the fetch of $rem failed in $dir"; rc=$EXIT_REFUSED; continue; }
      what+=" $rem"
    done
    if [ -n "$what" ]; then
      fetched_count=$((fetched_count + 1))
      [ "$DRY_RUN" = true ] || info "${t_label[$dir]}: fetched$what in $dir"
    fi
  done
  if [ "$DRY_RUN" = false ]; then
    info "Fetched $fetched_count repositories; nothing was rebased. Read 'behind' in '$SCRIPT_NAME status', and rebase inside each member."
  fi
  return "$rc"
}

# ---------------------------------------------------------------------------
# prune

# set_repo_dirs <set-dir>: print, each followed by a NUL byte, the path in
# <set-dir> of each repository directory (with a .git or .jj entry). The
# names in the associative array WALK_SKIP are not printed. The search
# includes names that start with a dot, and does not go into repositories,
# names in WALK_SKIP, or symbolic links.
declare -A WALK_SKIP=()
set_repo_dirs() {
  repo_dirs_below "$1" ''
}

# repo_dirs_below <set-dir> <prefix>
repo_dirs_below() {
  local sdir=$1 prefix=$2 child rel
  local -a children=()
  shopt -s nullglob dotglob
  children=("$sdir/$prefix"*/)
  shopt -u nullglob dotglob
  for child in "${children[@]}"; do
    child=${child%/}
    rel=${child#"$sdir/"}
    [ -z "${WALK_SKIP[$rel]:-}" ] || continue
    [ ! -L "$child" ] || continue
    if [ -e "$child/.git" ] || [ -L "$child/.git" ] || [ -e "$child/.jj" ]; then
      printf '%s\0' "$rel"
      continue
    fi
    repo_dirs_below "$sdir" "$rel/"
  done
}

# read_config_id <file>: print the jj config ID in <file>. Returns 1 when
# <file> is gone (see path_gone), and 2 when it is not a regular file that
# this user can read, or when its directory cannot be searched.
read_config_id() {
  local f=$1
  if [ -e "$f" ] || [ -L "$f" ]; then
    { [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ]; } || return 2
    cat -- "$f" 2>/dev/null || return 2
    return 0
  fi
  path_gone "$f" && return 1
  return 2
}

# store_config_id <store>: print the jj config ID of the jj repository store
# <store> (<repo>/.jj/repo), with the status codes of read_config_id. A jj
# workspace other than the default one has a file <store> that names the
# repository; it has no config ID of its own (status 1).
store_config_id() {
  if [ -f "$1" ] && [ ! -L "$1" ]; then return 1; fi
  read_config_id "$1/config-id"
}

# The directory in which jj keeps a repo config directory per repository
# ($XDG_CONFIG_HOME/jj/repos/<config-id>/).
jj_repo_config_root() {
  printf '%s/jj/repos\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
}

# jj_config_repo_path <config-dir>: print the path of the .jj/repo directory
# that jj recorded in <config-dir>/metadata.binpb: protobuf field 1, a
# string with a varint length. Returns 1 for a missing file or another
# layout.
jj_config_repo_path() {
  local f=$1/metadata.binpb byte path_len=0 shift_bits=0 i=1 n esc='' oct out
  local -a bytes=()
  [ -f "$f" ] || return 1
  read -ra bytes < <(od -An -v -tu1 -- "$f" | tr '\n' ' ') || true
  n=${#bytes[@]}
  # Tag byte 10: field 1, length-delimited.
  { [ "$n" -ge 2 ] && [ "${bytes[0]}" = 10 ]; } || return 1
  # The varint length: 7 bits per byte, low bits first; at most 5 bytes.
  while :; do
    [ "$i" -lt "$n" ] || return 1
    byte=${bytes[i]}
    i=$((i + 1))
    path_len=$((path_len | (byte & 127) << shift_bits))
    shift_bits=$((shift_bits + 7))
    [ "$byte" -ge 128 ] || break
    [ "$shift_bits" -lt 35 ] || return 1
  done
  { [ "$path_len" -gt 0 ] && [ $((i + path_len)) -le "$n" ]; } || return 1
  for ((; path_len > 0; path_len--, i++)); do
    byte=${bytes[i]}
    [ "$byte" -ne 0 ] || return 1
    printf -v oct '\\0%03o' "$byte"
    esc+=$oct
  done
  printf -v out '%b' "$esc"
  case "$out" in /*) printf '%s\n' "$out" ;; *) return 1 ;; esac
}

cmd_prune() {
  local apply=false issues=0 rc=0 r repo name root rel qrel k member key_part out members
  local cfg_root cfg path id cur f st
  local -A used_ids=()
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --apply) apply=true ;;
      *) usage_error "unexpected argument $1" ;;
    esac
    shift
  done
  [ "$apply" = true ] || DRY_RUN=true

  # Manifest members whose directory is gone. Each set is locked while it is
  # repaired; a busy set or a set with an invalid manifest is skipped, also
  # by the Git worktree metadata cleanup below.
  for k in $(all_keys); do
    if [ "$apply" = true ] && ! try_lock_set "$k"; then
      warn "$k: busy (another $SCRIPT_NAME run holds it); skipped"
      issues=$((issues + 1))
      PRUNE_SKIP_SETS[$k]=1
      continue
    fi
    if ! manifest_valid "$k" || ! members=$(manifest_members "$k"); then
      issues=$((issues + 1))
      warn "$k: $(manifest_path "$k") is not a JSON object with a repos object of member objects; the set is kept as it is; show it to the user"
      PRUNE_SKIP_SETS[$k]=1
      continue
    fi
    while IFS= read -r member; do
      [ -n "$member" ] || continue
      local present=yes ws=yes vcs dir
      vcs=$(manifest_get "$k" "$member" vcs)
      if ! member_query_context "$k" "$member"; then
        issues=$((issues + 1))
        warn "$k/$member: unknown member kind '$Q_KIND'; member kept"
        continue
      fi
      if [ "$Q_KIND" = clone ]; then
        # A clone member has no workspace and no Git worktree in
        # repo/<repo>; only its directory counts. A symbolic link is not
        # gone, also when its target is gone.
        dir=$Q_REPO
        if [ -L "$dir" ]; then
          issues=$((issues + 1))
          warn "$k/$member: $dir is a symbolic link, not a clone directory; member kept; show it to the user"
          continue
        elif ! path_gone "$dir"; then
          if [ ! -d "$dir" ] || [ -L "$dir/.git" ] || [ ! -d "$dir/.git" ]; then
            issues=$((issues + 1))
            warn "$k/$member: $dir/.git is not a directory; member kept; show it to the user"
          elif [ "$vcs" = jj ] && [ ! -d "$dir/.jj" ]; then
            issues=$((issues + 1))
            warn "$k/$member: $dir has no .jj directory, but its vcs is jj; member kept; show it to the user"
          fi
          continue
        fi
        issues=$((issues + 1))
        warn "$k/$member: clone member directory is gone; nothing can be fetched back from it"
      else
        repo=$(repo_dir "$member")
        dir=$(member_dir "$k" "$member")
        if path_gone "$dir"; then
          present=no
        elif [ ! -d "$dir" ]; then
          issues=$((issues + 1))
          warn "$k/$member: $dir is not a directory, or prune cannot check it; member kept; show it to the user"
          continue
        fi
        if [ ! -e "$repo/.git" ]; then
          ws=no
        elif [ "$vcs" = jj ]; then
          jj_workspace_exists "$repo" "$k" || ws=no
        fi
        if [ "$present" = yes ]; then
          if [ "$vcs" = jj ] && [ "$ws" = no ]; then
            issues=$((issues + 1))
            warn "$k/$member: directory exists but the repository has no workspace '$k'; show it to the user"
          fi
          continue
        fi
        issues=$((issues + 1))
        warn "$k/$member: directory is gone (workspace: $ws)"
        if [ "$vcs" = jj ] && [ "$ws" = yes ]; then
          run "${JJ[@]}" -R "$repo" --ignore-working-copy workspace forget "$k" ||
            { warn "$k/$member: 'jj workspace forget' failed; member kept"; continue; }
        fi
        if [ -e "$repo/.git" ]; then prune_set_worktree_entries "$repo" "$k"; fi
      fi
      if [ "$apply" = true ]; then
        if manifest_del_member "$k" "$member"; then
          info "$k/$member: dropped from manifest"
        else
          warn "$k/$member: unable to write $(manifest_path "$k"); member kept"
          rc=$EXIT_REFUSED
        fi
      fi
    done <<<"$members"

    # Repository directories in the set that the manifest does not list.
    WALK_SKIP=()
    while IFS= read -r member; do
      [ -z "$member" ] || WALK_SKIP[$member]=1
    done <<<"$members"
    while IFS= read -r -d '' rel; do
      printf -v qrel '%q' "$rel"
      issues=$((issues + 1))
      warn "worktree/$k/$qrel: repository directory that the manifest does not list; show it to the user"
    done < <(set_repo_dirs "$(set_dir "$k")")
  done

  # Directories under worktree/ without a manifest.
  for root in worktree/*/; do
    [ -d "$root" ] || continue
    if [ ! -f "${root}worktree.json" ]; then
      issues=$((issues + 1))
      warn "${root%/}: directory without worktree.json; show it to the user"
    fi
  done

  # jj workspaces rooted under worktree/ that no manifest lists, and Git
  # worktree metadata for member directories under worktree/ that are gone.
  while IFS= read -r r; do
    repo=$(repo_dir "$r")
    if [ -d "$repo/.jj" ] && command -v jj >/dev/null 2>&1; then
      if ! out=$(jjq "$repo" workspace list -T 'name ++ "\t" ++ root ++ "\n"' 2>&1); then
        issues=$((issues + 1))
        warn "$r: unable to list jj workspaces: ${out%%$'\n'*}"
      else
        while IFS=$'\t' read -r name root; do
          case "$root" in
            "$ROOT/worktree/"*) ;;
            *) continue ;;
          esac
          rel=${root#"$ROOT/worktree/"}
          key_part=${rel%%/*}
          member=${rel#*/}
          if [ ! -f "$(manifest_path "$key_part")" ] ||
            [ -z "$(manifest_get "$key_part" "$member" vcs)" ] || [ "$name" != "$key_part" ]; then
            issues=$((issues + 1))
            warn "$r: jj workspace '$name' at worktree/$rel is not listed in any manifest; show it to the user"
          fi
        done <<<"$out"
      fi
    fi
    PRUNED_ENTRIES=0
    prune_set_worktree_entries "$repo"
    if [ "$PRUNED_ENTRIES" -gt 0 ]; then
      issues=$((issues + 1))
      warn "$r: $PRUNED_ENTRIES Git worktree entr(y/ies) under worktree/ point to missing directories"
    fi
  done < <(all_repos)

  # jj repo config directories of repositories under repo/ or worktree/
  # that are gone or have another config ID now. Other repositories are not
  # checked. The config IDs in use come from the .jj/repo/config-id files
  # of the workspace and of the repositories in it; prune runs no jj
  # command here, because a jj command can create or rewrite repo config
  # metadata.
  # The search stops at a repository, so a repository inside another one
  # (other than below repo/ or worktree/ themselves) is not in it.
  local -a id_files=(.jj/repo) id_unknown=()
  WALK_SKIP=()
  for root in repo worktree; do
    [ -d "$root" ] || continue
    while IFS= read -r -d '' rel; do
      [ -e "$root/$rel/.jj" ] || [ -L "$root/$rel/.jj" ] || continue
      id_files+=("$root/$rel/.jj/repo")
    done < <(set_repo_dirs "$root")
  done
  for f in "${id_files[@]}"; do
    st=0
    cur=$(store_config_id "$f") || st=$?
    case $st in
      0) [ -z "$cur" ] || used_ids[$cur]=1 ;;
      1) ;;
      *) id_unknown+=("$f/config-id") ;;
    esac
  done
  cfg_root=$(jj_repo_config_root)
  for cfg in "$cfg_root"/*/; do
    [ -d "$cfg" ] || continue
    cfg=${cfg%/}
    path=$(jj_config_repo_path "$cfg") || continue
    case "$path" in "$ROOT/worktree/"* | "$ROOT/repo/"*) ;; *) continue ;; esac
    id=${cfg##*/}
    [ -z "${used_ids[$id]:-}" ] || continue
    st=0
    cur=$(store_config_id "$path") || st=$?
    case $st in
      0) ;;
      1) cur='' ;;
      *)
        issues=$((issues + 1))
        warn "$cfg: unable to read $path/config-id, so prune cannot tell whether this jj repo config directory is in use; show it to the user"
        continue
        ;;
    esac
    [ "$cur" != "$id" ] || continue
    issues=$((issues + 1))
    if [ "${#id_unknown[@]}" -gt 0 ]; then
      warn "$cfg: jj repo config directory of ${path%/.jj/repo}, which is gone or has another config ID, unless the directory belongs to a repository whose config ID prune cannot read (${id_unknown[*]}); show it to the user"
    else
      warn "$cfg: jj repo config directory of ${path%/.jj/repo}, which is gone or has another config ID; prune does not delete it; show it to the user"
    fi
  done

  if [ "$issues" -eq 0 ]; then
    info "No drift found"
  elif [ "$apply" = false ]; then
    info "$issues issue(s) found; rerun with --apply to fix the fixable ones"
  fi
  return "$rc"
}

# ---------------------------------------------------------------------------
# repos

fix_hint() {
  local r=$1 repo trunk
  repo=$(repo_dir "$r")
  if [ -d "$repo/.jj" ] && command -v jj >/dev/null 2>&1; then
    jjq "$repo" log --no-graph --limit 1 \
      -r "::trunk() & (description(substring:\"$FIX_ISSUE_REF\") | description(substring:\"$FIX_COMMIT_REF\"))" \
      -T 'commit_id.short()' 2>/dev/null || true
  elif trunk=$(git_trunk_ref "$repo"); then
    git -C "$repo" log -1 --format=%h --grep "$FIX_ISSUE_REF" --grep "$FIX_COMMIT_REF" --fixed-strings "$trunk" 2>/dev/null || true
  fi
}

cmd_repos() {
  local json=false r reason hint kind
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --json) json=true ;;
      *) usage_error "unexpected argument $1" ;;
    esac
    shift
  done
  local -a objs=()
  while IFS= read -r r; do
    reason=${UNSUPPORTED[$r]:-}
    hint=''
    [ -z "$reason" ] || hint=$(fix_hint "$r")
    kind=$(select_kind "$r")
    if [ "$json" = true ]; then
      objs+=("$(jq -n --arg repo "$r" --arg reason "$reason" --arg hint "$hint" --arg kind "$kind" \
        '{repo: $repo, supported: ($reason == ""), kind: $kind,
          reason: (if $reason == "" then null else $reason end),
          fix_commit_on_trunk: (if $hint == "" then null else $hint end)}')")
    elif [ -z "$reason" ]; then
      printf '%s\tsupported\tkind=%s\n' "$r" "$kind"
    else
      printf '%s\tunsupported\tkind=%s\t%s' "$r" "$kind" "$reason"
      [ -z "$hint" ] || printf '\t(trunk has %s referencing %s; verify and update the table in %s)' "$hint" "$FIX_ISSUE_REF" "scripts/$SCRIPT_NAME"
      printf '\n'
    fi
  done < <(all_repos)
  if [ "$json" = true ]; then
    if [ "${#objs[@]}" -eq 0 ]; then echo '[]'; else printf '%s\n' "${objs[@]}" | jq -s .; fi
  fi
}

# ---------------------------------------------------------------------------

main() {
  [ "$#" -gt 0 ] || { usage; exit "$EXIT_ARG"; }
  local sub=$1
  shift
  case "$sub" in
    -h|--help|help) usage; exit "$EXIT_OK" ;;
  esac
  local tool
  for tool in git jq flock; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
  done
  ROOT=$(find_workspace_root) || die "Longhorn workspace root not found"
  cd "$ROOT"
  case "$sub" in
    key) cmd_key "$@" ;;
    create) cmd_create_or_add create "$@" ;;
    add) cmd_create_or_add add "$@" ;;
    drop) cmd_drop "$@" ;;
    remove) cmd_remove "$@" ;;
    list) cmd_list "$@" ;;
    status) cmd_status "$@" ;;
    bookmark) cmd_bookmark "$@" ;;
    sync) cmd_sync "$@" ;;
    path) cmd_path "$@" ;;
    prune) cmd_prune "$@" ;;
    repos) cmd_repos "$@" ;;
    *) usage_error "unknown subcommand '$sub'" ;;
  esac
}

main "$@"
