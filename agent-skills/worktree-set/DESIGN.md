# Design: worktree sets

Status: implemented 2026-11-04 in `scripts/worktree.sh`, tested by
`scripts/tests/test_worktree.sh`; clone members (create and status) added
2026-12-14. Related upstream work: longhorn/longhorn#14427
(make repository builds work in Git worktrees and jj workspaces).

## 1. Problem and constraints

- A story ticket usually touches 2-5 of the ~25 repositories under `repo/`,
  several tickets run at once, and coding agents often work in parallel.
  Switching the canonical checkouts `repo/<name>` between branches
  serializes that work.
- Worktrees must live in a gitignored subfolder of the workspace root.
- Every repository is a jj-colocated Git clone made by `scripts/repo-init.sh`
  (`trunk()` aliased to the upstream default branch). Host tools when this
  was designed: git 2.56, jj 0.46.0, mise.
- The workspace root is itself a jj repository. A jj command run in a
  directory without its own `.jj` acts on the root repository.

## 2. Facts the design relies on

Verified in scratch repositories with jj 0.46.0 and git 2.56:

- In a colocated repo, `jj workspace add` creates a real Git worktree. Its
  `.git` file holds a relative `gitdir:` path, jj enables
  `extensions.relativeworktrees`, and the secondary `.jj/repo` pointer is
  relative too. Moving the whole workspace root keeps everything working.
- Git names worktree metadata after the destination basename and
  de-duplicates it, so two sets can each hold a member of the same repo.
- jj keeps Git `HEAD` detached in every workspace, so two workspaces can sit
  on the same bookmark without Git's "branch already used by worktree" error.
- `jj workspace add` and `jj workspace remove` refuse
  `--ignore-working-copy`; they snapshot the canonical checkout like any jj
  command. A refused `add` still leaves a half-created workspace on the root
  commit, so all checks run before the first `add`. `jj git fetch` and read
  queries accept `--ignore-working-copy`.
- `jj workspace add` needs the destination's parent directory to exist, and
  it happily populates an existing empty directory.
- `jj workspace remove` snapshots a dirty member into a commit before
  deleting the directory, so jj does not lose that work.
- `jj workspace forget` leaves the directory; a directory deleted before
  `forget` leaves a prunable Git worktree entry.
- `jj log` from the canonical repo does not snapshot another workspace;
  state checks first run a jj command inside the member.
- `jj bookmark advance <key> --to @-` moves only the named bookmark, leaves
  the trunk bookmark on the same base commit alone, and refuses to move
  backwards or sideways. Without a name it would also move the trunk
  bookmark.
- A `git stash push --include-untracked` taken inside a Git worktree lands in
  the shared stash of the repository.
- jj's own `workspace remove` and `forget` run a repository-wide
  `git worktree prune`, which also prunes stale entries outside `worktree/`.
- Revsets quote keys: `bookmarks(exact:"<key>")` for the branch and
  `"<key>"@` for the workspace's working-copy commit, because keys may start
  with digits.
- jj stores `--repo` config under `$XDG_CONFIG_HOME/jj/repos/`, so tests
  redirect `HOME` and `XDG_CONFIG_HOME`.

From the survey of multi-repo tooling (2024-2026):

- Tools that model "ticket = worktrees across repos" (gion, multree, clawk,
  repoweave, teatree) use an external `<root>/<dir>/<ticket>/<repo>` layout
  plus a manifest, because `git worktree list` is per repository. General
  multi-repo runners (mani, gita, git-workspace, tsrc, myrepos) do not model
  this.
- Agent harnesses (Claude Code `.claude/worktrees/`, Cursor, Codex) nest
  worktrees in the repo or the home directory. Nested worktrees pollute
  Docker build contexts and file watchers, and JetBrains warns against them.
- Container builds that run git inside `COPY . .` fail from any worktree;
  relative worktree paths do not help because the build context is the
  worktree alone. That is longhorn/longhorn#14427.

## 3. Layout

```
worktree/                 gitignored except worktree/AGENTS.md
  AGENTS.md               rules for agents working inside members
  <key>/
    worktree.json         manifest
    .lock                 flock target
    <repo>/               linked member: jj workspace <key> of repo/<repo>
                          clone member: local clone of repo/<repo>
```

`worktree/` sits at the root because `ticket/` entries are deleted by
ticket-cleanup, `repo/<name>/` is a Docker build context and a jj working
copy, and a root subfolder inherits the root `mise.toml` (Go, Node,
`KUBECONFIG`) without another trust step.

## 4. Key

One key names the set directory, the jj workspace in each linked jj member,
the local branch, and the pushed branch.

- Ticket-bound `<issue>-<slug>` (longhorn/longhorn issue, no leading zeros);
  unbound `<slug>` starting with a letter for POCs and spikes.
- Slug: lowercase `[a-z0-9]` words joined by single hyphens; key at most 64
  characters; optional `-v<major>.<minor>.x` suffix selecting the release
  branch as default base.
- Regex:
  `^([1-9][0-9]*-[a-z0-9]+(-[a-z0-9]+)*|[a-z][a-z0-9]*(-[a-z0-9]+)*)(-v[0-9]+\.[0-9]+\.x)?$`
  plus `git check-ref-format --branch`; `default` is reserved for the
  canonical jj workspace.
- Slug from an issue title: drop leading `[...]` tags, lowercase, collapse
  non-`[a-z0-9]` runs into `-`, keep whole words up to 40 characters.
- One key owns one branch per repo. `create` refuses an existing `<key>`
  branch, local or on `origin`, unless `--adopt` continues it. After a PR
  from `<key>` merges, follow-up work takes a new key.
- `ticket/` keeps its `lh-<issue>-<snake_case>` names; the issue number links
  the two.

## 5. Manifest

```json
{
  "version": 2,
  "key": "12345-key-title",
  "issue": 12345,
  "created": "2026-11-04T09:00:00Z",
  "repos": {
    "go-common-libs": { "kind": "linked", "vcs": "jj", "base": "trunk()", "base_commit": "<sha>" }
  }
}
```

`kind` is the member kind. A `linked` member is a Git worktree of the
canonical checkout `repo/<name>`, and a jj workspace when the repository uses
jj. A `clone` member is a local clone of `repo/<name>` with its own `.git`
directory and, for jj, its own jj repository (section 7). `create` and `add`
select the kind: `clone` for a repository in `UNSUPPORTED`, `linked` for all
others; there is no flag. A member keeps its kind when the table changes.

A version 1 manifest has no `kind`, and its members are `linked`. The script
reads version 1 manifests as they are and does not migrate them. Each change
to a manifest (`add`, `drop`, `prune --apply`) writes version 2 and records
`kind` for every member.

A member with an unknown `kind` is a `status` error. `drop`, `remove`, and
`prune` refuse it, also with `--force`. One function selects, from the kind,
the repository in which the state queries of a member run.

`issue` is null for unbound keys. `vcs` is `git` for repositories without
`.jj` (plain `git worktree add --relative-paths -b <key>`). `base` is the
revset that commits are counted against; `base_commit` is its value at
creation. A branch still at `base_commit` has no work of its own, whatever the
base revset resolves to later. The
manifest groups members; jj and Git stay the source of truth, and `prune`
reconciles them.

## 6. Behavior

- Repository names are paths under `repo/` whose segments start with a
  letter or digit, so `foo/.` cannot alias `foo` or slip past the member
  kind that the unsupported list selects. At most one global `--base` is
  accepted.
- `create`/`add` validate every member first (repository exists, destination
  free, no workspace or branch named `<key>`; the workspace and worktree
  checks apply only to linked members; a clone member cannot hold or sit
  inside another member), fetch `upstream` (and `origin` with `--adopt`) in
  each canonical checkout, check the `<key>` branch there (for a clone
  member also in the Git refs that jj has not imported), resolve each base
  to one commit, and only then create workspaces and the `<key>` bookmark
  at `@-`. A clone member is made as section 7 describes, and its
  `base_commit` comes from the clone. On a mid-way failure the manifest
  lists exactly the members that exist. `-n` prints every step.
- `status` fields: `kind` (from the manifest), `uncommitted` (`"<key>"@` non-empty), `commits`
  (`base..<key>`), `lag` (`<key>.."<key>"@-`), `behind` (`<key>..base`,
  0 when `<key>` is missing), `unpublished`
  (`(base.."<key>"@) ~ empty() ~ ::remote_bookmarks(exact:"<key>", exact:"origin")`),
  `at_base` (bookmark still at `base_commit`), `merged` (`upstream` when an
  upstream remote branch contains the bookmark, independent of the base
  revset; `pr` from `gh pr list --head <key> --author @me --state merged`
  with `--remote`), `bookmark`, `stale`, and `unsupported`. A failed query
  becomes an `error` so that guards fail closed. For a clone member the
  queries run in the clone, with `@` instead of `"<key>"@`, because its jj
  workspace is `default`; its refs are as new as its last fetch. `status`
  does not fetch, so `behind` and `merged` use the refs of the last fetch
  of the repository that holds the branch. The text output shows the
  `UNSUPPORTED(...)` reason only for a linked member: for a clone member
  it is the expected state, and `status --json` keeps `unsupported` for
  every member.
- `sync [<key>...]` (every set without a key) takes the lock of each set
  before the first fetch, and refuses when one is busy. Then it fetches
  each clone member in the clone, and each distinct canonical checkout of
  the linked members once per run; the canonical checkout of a clone
  member is not fetched. A canonical jj checkout is shared with other
  tickets, so it fetches only the branches that the members need
  (repo/AGENTS.md): the remote branch of each base (the branch of a
  `<branch>@<remote>` base, or the branch of `trunk()` for the base
  `trunk()`), and from `origin` the `<key>` of each set. For another
  base, `sync` cannot know the branch: it says so and exits 1. A jj clone fetches the remotes of its `git.fetch` setting
  when it has one, else `upstream` and `origin`: all branches of each
  remote (`--branch '*'`, also those that a `fetch-bookmarks` setting
  omits), for `merged`, but only its `<key>` from `origin`. A clone also fetches the
  remote branch of its base. `upstream` and the remote of the base are
  required: when one is missing, the command exits 1. Every jj fetch of `sync`
  sets `git.abandon-unreachable-commits=false`: a rewritten remote branch
  then does not abandon its old commits, and jj does not rebase the work
  on them. A Git fetch moves no local branch, so Git fetches `upstream`,
  `origin`, and the remote of the base in full. A canonical checkout does
  not use its `git.fetch` setting: it selects remotes, not branches. A
  failed fetch, or a member that
  cannot be fetched (the clone is gone, is not a plain directory, or has
  no `.git`; an unknown kind or `vcs`; an unreadable manifest), makes the
  command exit 1 after the other fetches. `sync` runs no rebase and sets
  no bookmark itself; jj moves a tracked local bookmark with its remote
  bookmark. `-n` prints the fetches only.
- Remote fetches in `create`, `add`, and `sync`, and `jj git init` in a
  new clone, show their output only on failure: a first fetch prints a
  line for each new branch and tag, and jj warns that the `trunk()` alias
  of a new clone does not resolve before its first fetch.
- `drop`/`remove` inspect every member first, run `update-stale` on stale
  members (jj 0.46 `workspace remove` refuses stale workspaces,
  jj-vcs/jj#10276), refuse uncommitted or unpublished work unless `--force`,
  then `jj workspace remove` (or `forget` when the directory is gone). A
  forced linked Git-only member is stashed with `git stash push --include-untracked`
  before `git worktree remove --force`. Afterwards only Git worktree metadata
  of the set for missing directories under `worktree/` is removed; `git worktree prune`
  is never run. A clone member is fetched back first, as the next item
  describes. `--delete-bookmarks` runs `jj bookmark forget exact:<key>`
  (local only) or `git branch -D` when the branch is at `base_commit` or
  `merged` is not `no`. For a clone member, it applies to the fetched-back
  `<key>` in the canonical checkout. `remove --archive` archives a copy of
  the manifest taken before any member is removed. `remove` deletes only the manifest and
  lock, then `rmdir`s the set; leftover files are reported.
- A clone member can hold the only copy of new work. Thus `drop` and
  `remove` fetch its branch back into the canonical checkout before they
  delete the clone, also with `--force`. The steps, after the guards:
  1. Checks in the guard pass, before any member is removed, that refuse
     the command also with `--force`: the path of the clone is not a plain
     directory of the set (also a symbolic link); its state is unknown (a
     failed query, no `.git`); the clone has no `<key>`; it has work that a
     commit cannot hold (files that jj did not snapshot because they are
     too large or not auto-tracked, embedded repositories, submodules,
     files marked assume-unchanged or skip-worktree). In the removal step,
     the clone also stays when the jj bookmark and the Git branch `<key>`
     or `<key>-wip` of the canonical checkout do not agree after a
     `jj git import`. A clone whose directory is gone leaves the manifest
     only with `--force`, as a linked member does; there is nothing to
     fetch back.
  2. Work that `<key>` does not contain is a non-empty working copy, or
     non-empty commits of the working-copy history that `<key>`, a remote
     branch, and `base_commit` do not contain. Without `--force`, such work
     keeps the clone. With `--force`, it goes to the local branch
     `<key>-wip` of the canonical checkout, and the script prints that
     name. jj takes `@`, or `@-` when `@` is empty. For an `@` without a
     description, it takes a copy of `@` with the description
     `worktree.sh remove <key>: uncommitted work` (same tree, parents,
     authors, and dates, so a retry gives the same commit); the clone
     itself does not change. A conflicted `@` is taken as it is, because
     a Git copy loses the jj conflict data.
     A Git-only clone gets a
     commit of all files that Git does not ignore, on top of `HEAD`, made
     with a temporary index. When the index differs from `HEAD`, the commit
     has a second parent with the index, as `git stash` does. These commits
     get the date of `HEAD`, so a retry with the same work gives the same
     commit. An existing `<key>-wip` at another commit keeps the clone.
  3. `<key>` is fetched into the canonical checkout as the local branch
     `<key>`, fast-forward only. The refspec has no `+`. First the script
     checks the ancestry with the objects of the canonical checkout, read
     through `GIT_ALTERNATE_OBJECT_DIRECTORIES`, so the check changes
     nothing.
  4. When the canonical `<key>` is not an ancestor of the clone's `<key>`,
     the clone and its manifest entry stay, also with `--force`. The work
     of step 2 is already in `<key>-wip`. The script prints both commits
     and how to resolve: rename the canonical branch, or rebase the work in
     the clone. The other members are removed, and the command exits 1.
     `remove` keeps the set and its manifest. With `--archive`, it keeps
     the manifest from before the removal in
     `worktree/<key>/.worktree-archive.json`. A later `remove --archive`
     archives that copy, with the members that `add` gave the set since.
  5. For jj, `jj git import` makes bookmarks of the fetched branches, and
     the script checks that `<key>` is at the clone's commit. Then the
     clone directory is deleted, then its jj repo config directory, only
     the one whose name is the clone's `.jj/repo/config-id`.
  The fetches read the commits from refs under `refs/worktree-sh/` that the
  script writes in the clone; jj does not import them.
- `prune` reports members whose directory is gone, directories without a
  manifest, workspaces under `worktree/` that no manifest lists, and
  Git worktree metadata pointing to missing directories under `worktree/`;
  `--apply` forgets dead workspaces, removes that metadata, and drops dead
  members, holding each set's lock and skipping busy sets. It never deletes a
  directory and ignores workspaces and worktrees outside `worktree/`.
- `prune` and clone members: when the path of a clone member does not
  exist (also no symbolic link), `prune` reports the member, and `--apply`
  drops it from the manifest. A clone member has no workspace and no Git
  worktree entry in the canonical checkout. `prune` cannot fetch back its
  branch, so the work that is only in the clone is lost. When the path is
  a symbolic link, or has no `.git` directory, or has no `.jj` directory
  (`vcs=jj`), `prune` reports the member and keeps it.
- `prune` also reports a repository directory (with `.git` or `.jj`) in a
  set that the manifest does not list, for every member kind. The search
  also goes into names that start with a dot. It does not go into
  members, repositories, or symbolic links. A plain directory is not
  drift.
- `prune` reports a jj repo config directory under
  `$XDG_CONFIG_HOME/jj/repos/` when all of these are true: the path in its
  `metadata.binpb` is under `repo/` or `worktree/`; no `.jj/repo/config-id`
  of the workspace or of a repository directory below `repo/` or
  `worktree/` (any level, also names that start with a dot) has its name;
  and the recorded path has no `config-id` with its name. A jj workspace
  other than the default one has a file `.jj/repo` and no config ID of
  its own. Thus a moved
  repository does not make its config directory an orphan. When `prune`
  cannot read the `config-id` at the recorded path, it reports the config
  directory as unknown. When it cannot read the `config-id` of another
  repository, each orphan report names that file, because the config
  directory can belong to it. `prune`
  reads these files only and runs no jj command for this check, because a
  jj command can create or rewrite repo config metadata.
- These reports stay as they are, also with `--apply`.
- `prune` skips a set whose manifest is not one JSON object with a `repos`
  object of member objects, and with `--apply` a set that another command
  holds. The Git worktree cleanup of `prune` also skips the entries of these
  sets. It removes an entry only when the member directory is gone, not
  only its `.git` file. A path is gone only when its nearest existing
  parent is a directory that the user can search, so a member below a
  directory without search permission stays. A linked member path that is
  not gone and is not a directory (for example a dangling symbolic link)
  is reported and kept. A manifest write refuses
  output that is not one JSON object with a `repos` object, so a failed
  `jq` keeps the manifest. A failed manifest write makes `prune` exit 1.
- Invariants: files change only under `worktree/<key>/`, repository
  metadata, the jj repo config directory of a clone member, and
  `ticket/*/worktree-<key>.json` for `--archive`; the only bookmarks that
  the script sets are `<key>` and, for a forced removal of a clone member,
  `<key>-wip` (the removal of a clone member also runs `jj git import` in
  the canonical checkout, which imports every Git ref change there); the
  fetches of `create`, `add`, and `sync` move remote bookmarks, and jj
  moves a tracked local bookmark with them; `sync` changes nothing else,
  and its jj fetches abandon no commit;
  network access is fetches and read-only `gh`; `status` makes no fetch;
  `add`, `drop`, `remove`, `bookmark`, `sync`, and `prune --apply` hold
  `flock` on the set's lock before their checks (`create` right after
  creating the set).

## 7. Unsupported repositories and clone members

Repositories whose Makefile builds fail or pass silently from a linked
member join a set as clone members. In a linked member, `.git` is a file that
points outside the build context, so a container build that runs `git` on a
copy of the source tree fails (longhorn/longhorn#14427). A clone member has
a complete `.git` directory, so these builds work as in the canonical
checkout. The list lives in `UNSUPPORTED` in `scripts/worktree.sh`, and
`worktree.sh repos` shows it, with the kind that `create` selects and a
hint when trunk already contains a commit referencing
longhorn/longhorn#14427.

A clone member is made in this order, after all checks:

1. `mkdir` of the destination (a cleanup deletes only a directory that this
   run made), then `git clone --local --no-checkout --origin origin` of the
   canonical checkout: objects are hardlinked (almost no extra disk space;
   less than a second for longhorn-manager), never `--shared`,
   `--reference`, or an alternates file, because a container that copies
   the tree needs every object. A canonical checkout with an alternates
   file is refused, because the clone would copy it.
2. The local branches and the remote `origin` (the path of the canonical
   checkout, with its remote-tracking refs) that the clone made are
   deleted, and `HEAD` is left unborn, so that `jj git init` starts on an
   empty working copy. The `upstream` and `origin` remotes of the canonical
   checkout are added with all their URLs and push URLs, in order; a
   relative path becomes absolute. The log lines of the script name the
   remotes, not the URLs.
3. `remote.upstream.gh-resolved`, when the canonical checkout has it.
4. For jj: `jj git init --colocate`, then a copy of the canonical jj repo
   config file (`$XDG_CONFIG_HOME/jj/repos/<config-id>/config.toml`) when it
   exists. `jj git init` writes its own `trunk()` alias, which can name a
   branch of the canonical checkout. The clone's alias becomes
   `<branch>@upstream`, where `<branch>` is the branch of the canonical
   `trunk()` alias (any remote), or else the upstream `main` or `master`. A
   canonical alias that is a more complex revset stays as copied, unless it
   resolves to no commit or to the root commit in the clone after step 5;
   then the clone uses the upstream `main` or `master`.
5. A fetch of `upstream` in the clone, and of `origin` with `--adopt`. An
   adopted local branch of the canonical checkout is fetched from it.
6. The base is resolved in the clone and must be one commit that is not the
   root commit. A new branch starts with `jj new <base>` and
   `jj bookmark create <key> -r @-` (Git: `git checkout -b <key>`). An
   adopted branch tracks `<key>@origin` when it exists and starts with
   `jj new <key>` (Git: `git checkout <key>`, with `origin/<key>` as
   upstream); `base_commit` is still the base.

A failure in these steps deletes the clone and its jj repo config directory
(only when its name is the clone's `.jj/repo/config-id`), and the manifest
keeps only the members that exist. A clone member fetches by itself
(`sync`, or a fetch inside it) and is rebased by hand inside it. Initial entries, from an evaluation of upstream
main/master:

| Repo | Reason |
|---|---|
| longhorn-manager | make build/ci abort in scripts/version; make validate falsely reports stale crds.yaml |
| longhorn-engine | make build/ci abort in scripts/version; make sync-grpc-py passes silently |
| longhorn-instance-manager | make build/ci abort in scripts/version |
| longhorn-share-manager | make build/ci abort in scripts/version |
| backing-image-manager | make build/ci abort in scripts/version |
| cli | make build/ci abort in scripts/version |
| sparse-tools | Dapper ci aborts in scripts/version |
| types | make validate/ci pass silently (scripts/checkdiff) |

Remove an entry once its fix is merged and `make ci` passes from a linked
member. New sets then make linked members for it; existing clone members
stay clone members until their set is removed.

## 8. Alternatives considered

- Worktrees under `ticket/<key>/`: ticket-cleanup deletes inactive entries
  recursively.
- Worktrees under `repo/<name>/.worktrees/`: nested in the build context and
  the canonical jj working copy.
- A central `~/worktrees/`: loses the root `mise.toml` and `.venv`, and the
  relative links would cross the workspace boundary.
- Plain `git worktree add` in colocated repos: the worktree has no `.jj`, so
  jj inside it would act on the workspace-root repository.
- gion, multree, clawk, worktrunk: none understands jj workspaces except the
  young grove and renri; the logic is small and must follow this workspace's
  guardrails anyway.
- `git clone --local` for every member: works with today's builds, but each
  clone fetches by itself and needs its own removal path. The chosen design
  uses it only for the repositories in `UNSUPPORTED`, because the team does
  not plan to fix #14427 soon and these repositories (longhorn-manager in
  particular) often have several stories open at once.
- Keep unsupported repositories out of sets (the first design): their work
  had to stay in `repo/<name>`, one branch at a time.
- `git clone --shared` or `--reference`: faster, but the alternates file
  points outside the build context, which breaks the same builds.

## 9. Known limitations

- Deferred until every repository supports worktrees: the VCS is chosen per
  repository from the presence of `.jj`, not from whether jj is installed.
  Without jj, `create` stops on colocated repositories instead of falling
  back to Git; with jj, a repository without `.jj` becomes a Git-only member.
  The agent documents describe only the jj commands. The intended rule is to
  choose jj when it is installed and the repository is colocated, Git
  otherwise, record the choice per member, and let that record decide the
  tools later, because jj inside a Git-only member acts on the workspace-root
  repository.
- jj's `workspace remove`/`forget` prune stale Git worktree entries
  repository-wide, including entries outside `worktree/`.
- Removal deletes ignored files in the member (build output, `.env`); the
  guards do not report them.
- Stale-workspace handling and a failure in the middle of creating a linked
  member are not covered by the offline tests.
- The sync-crd-helm and interaction-mapper skill scripts always use
  `repo/longhorn-manager`, `repo/longhorn`, and `repo/types`, also when
  these are clone members of a set.
- A base of a clone member must resolve in the clone: a local bookmark of
  the canonical checkout does not.
- A canonical `trunk()` alias that is a revset other than
  `<branch>@<remote>` is copied as it is; the clone only checks that it
  resolves to a commit other than the root commit. `scripts/repo-init.sh`
  writes only `<branch>@upstream`.
- The check of jj repo config directories reads the layout of
  `metadata.binpb` that jj 0.47 writes (field 1, the path of `.jj/repo`).
  `prune` does not examine a directory with another layout or without that
  file. It examines only repositories under `repo/` and `worktree/`, so it
  does not report an orphan config directory of another repository.
- The search for repository directories stops at a repository. Thus the
  config ID of a repository inside another repository (for example a
  nested jj repository) is not in the inventory, and `prune` can report
  its config directory as an orphan.
- `prune --apply` locks one set at a time. The Git worktree cleanup at the
  end does not lock each set whose entries it examines, so a command that
  starts on such a set after the per-set step can race with it.
- Removal of a clone member fetches back only `<key>` and, with `--force`,
  the work in the history of the working copy. Other bookmarks, branches,
  and commits in the clone, and the `git stash` of a Git-only clone, are
  deleted with the clone. The fetch-back needs Git 2.43 or later
  (`git show-ref --exists`).
- Without `--adopt`, the check for an existing `<key>` on `origin` uses the
  refs of the canonical checkout from its last fetch of `origin`, for a
  clone member as for a linked member.
- `gh pr list --head` matches by branch name; `--author @me` narrows it.
- Fixed container image and container names in some Makefiles (for example
  `go-iscsi-helper-test`, `longhorn-spdk-engine-test`, and the
  `backupstore-test` container) collide when two sets run `make test` for the
  same repository at once.

## 10. Sources

- https://git-scm.com/docs/git-worktree
- https://docs.jj-vcs.dev/latest/working-copy/
- https://docs.jj-vcs.dev/latest/changelog/
- https://github.com/jj-vcs/jj/issues/10276
- https://github.com/tasuku43/gion
- https://github.com/gileze33/multree
- https://github.com/longhorn/longhorn/issues/14427
