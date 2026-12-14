---
name: worktree-set
description: Use when starting a ticket or POC that needs its own checkout of repo/* repositories, running tickets in parallel, or inspecting, syncing, or removing a worktree set under worktree/.
---

# Worktree sets

A worktree set is `worktree/<key>/`: one member per repository, all on the
branch `<key>`, plus a `worktree.json` manifest that records the `kind` of
each member. A `linked` member is a Git worktree of `repo/<name>`, and a jj
workspace when the repository uses jj. A `clone` member is a local clone of
`repo/<name>` with its own `.git` directory. `create` selects the kind;
`list`, `status`, and `repos` show it. `scripts/worktree.sh` is the
implementation and
`bash scripts/worktree.sh --help` is the source of truth for its flags.
`worktree/AGENTS.md` holds the rules for working inside a member.
[DESIGN.md](DESIGN.md) records the rationale and the full behavior; read it
only when changing this workflow.

Use this workflow instead of harness worktree features (for example Claude
Code `--worktree`), which nest worktrees inside `repo/*`.

## 1. Choose the key

- Ticket work: `bash scripts/worktree.sh key --issue <n>` proposes
  `<n>-<slug>` from the longhorn/longhorn issue title. Add `--slug <s>` for a
  shorter slug.
- Work without an issue (personal POC, spike): a slug that starts with a
  letter, for example `poc-nvme-tcp-frontend`.
- Backport: append `-v<major>.<minor>.x`; the base becomes that release
  branch.

Done when `key` prints the key you will use. The key is also the branch name
in every member, so pick it before creating anything.

## 2. Check which repositories can join

Run `bash scripts/worktree.sh repos`. A repository marked `unsupported`
still breaks its Makefile builds from a linked member
(longhorn/longhorn#14427), so it joins as a clone member (`kind=clone`),
unless its canonical checkout uses Git alternates.
A clone member fetches by itself: the fetches of `repo/<name>` do not reach
it. Fetch it with `sync <key>` (or inside the member), and rebase it by hand
inside the member.

When `repos` reports a fix commit on trunk for an unsupported repository,
tell the user the table in `scripts/worktree.sh` may be outdated; the user
decides whether to change it.

## 3. Create the set

```bash
bash scripts/worktree.sh create <key> <repo>... [-n]
bash scripts/worktree.sh create --issue <n> [--slug <s>] <repo>...
```

- `--adopt` continues an existing `<key>` branch (local or on `origin`);
  `create` refuses an existing branch without it.
- `--base <revset>` or `--base <repo>=<revset>` overrides the base.
- `add <key> <repo>...` adds members later; `drop <key> <repo>...` removes
  some.

`create` fetches `upstream` in each canonical checkout. Each linked jj
member snapshots its canonical checkout, like any jj command. For each clone
member, `create` prints a warning, clones `repo/<name>` with hardlinks and no
alternates, and copies its remotes, its `gh` default repository, and its jj
repo config. It sets `trunk()` to the trunk branch of `repo/<name>` at
`upstream`, and fetches `upstream` in the clone (and `origin` with
`--adopt`). A base for a clone member must resolve in the clone: a local
bookmark of `repo/<name>` does not. `-n` shows these steps. Done when it
exits 0 and `status <key>` lists every member with `bookmark=ok`.

## 4. Work in the members

Follow `worktree/AGENTS.md`. After each `jj commit`, run
`bash scripts/worktree.sh bookmark <key>` so the branch points at the new
work. Push a member with `jj git push --remote origin --bookmark <key>` once
the PR workflow's checks pass.

## 5. Inspect

`bash scripts/worktree.sh status [<key>] [--remote] [--json]` reports per
member:

| Field | Meaning | Action |
|---|---|---|
| `kind` | the member kind from the manifest (`linked` or `clone`); the other fields of a clone member come from the clone's own refs | for a clone member, fetch inside it first |
| `uncommitted` | the working-copy commit has changes | commit them |
| `lag` | commits the branch does not point to yet | `worktree.sh bookmark <key>` |
| `commits` | commits on the branch beyond its base | none |
| `behind` | commits of the base that the branch does not contain, from the refs of the repository that holds the branch (the clone, or `repo/<name>`) at the last fetch | rebase inside the member when the work needs them |
| `unpublished` | non-empty commits not on `origin/<key>` | push, or decide with the user |
| `at_base` | the branch still points at the commit it started from | none |
| `merged` | `upstream` (an upstream branch contains the commits), `pr` (merged PR, needs `--remote`), `no` | remove the set when the ticket is done |
| `STALE` | another workspace rewrote this one's commit | `jj workspace update-stale` inside the member |

`status` does not fetch: `behind` and `merged` use the refs of the last
fetch. Before deciding that work is merged, run `sync <key>`, then
`status <key> --remote`: a clone member does not see the fetches of
`repo/<name>`, and GitHub rebase and squash merges rewrite commits, so only
the PR lookup sees them.

## Sync

```bash
bash scripts/worktree.sh sync [<key>...] [-n]
```

`sync` fetches for the members of the sets; without a key, it fetches for
all sets. A clone member fetches all of `upstream` and its `<key>` from
`origin` (a jj clone: the remotes of its `git.fetch` setting, when set).
The `repo/<name>` of linked members fetches once per run. For jj, it takes
only the remote branches of the bases and the `<key>` branches from
`origin`, because its other branches can belong to other tickets.
`sync` runs no rebase, and its jj fetches keep the commits that become
unreachable, so no work moves to a new commit. A tracked local bookmark
can move with its remote bookmark, as in any `jj git fetch`.

`sync` takes the lock of each set and refuses before the first fetch when
another command holds one. When a fetch fails, or a member cannot be
fetched, `sync` shows the failure, runs the other fetches, and exits 1.
Done when it exits 0; then read `behind` in `status`.

## 6. Remove the set

Remove a set when the user asks or the ticket's PRs are merged. Run
`sync <key>` and `status <key> --remote` first, then:

```bash
bash scripts/worktree.sh remove <key> [--delete-bookmarks] [--archive]
```

- `remove` refuses while any member has uncommitted or unpublished work and
  names each one. `--force` overrides that guard; use it only with the
  user's approval for that set. Linked jj members keep the work as a commit,
  linked Git-only members stash it, and clone members fetch it back (see
  below). Ignored files (build output, `.env`) are deleted in all members.
- Before `remove` or `drop` deletes a clone member, it fetches the clone's
  `<key>` into `repo/<name>` as the local branch `<key>`, fast-forward only.
  With `--force`, work that `<key>` does not contain goes to the branch
  `<key>-wip` in `repo/<name>`; the script prints that name. Only these two
  branches come back: other branches and stashes in the clone are deleted.
- When `<key>` in `repo/<name>` is not an ancestor of the clone's `<key>`,
  the clone stays, also with `--force`. The other members are removed, and
  the command exits 1. Read the two commits that it prints, and ask the
  user which work to keep. Then rename the branch in `repo/<name>` (for
  example `jj bookmark rename <key> <key>-old`), or rebase the work of the
  clone. Then run the same command again, with the same options (also
  `--archive` and an approved `--force`); for `drop`, name only the
  members that stayed.
- Before it removes any member, `remove` or `drop` refuses, also with
  `--force`, when an existing clone member has work that a commit cannot
  hold (files that jj did not snapshot, an embedded repository or
  submodule, files marked assume-unchanged or skip-worktree), has no
  `<key>`, has an unknown state, or is not a plain directory. The message names the files
  and what to do. A clone whose directory is gone leaves the set only with
  `--force`.
- `--delete-bookmarks` forgets a local `<key>` branch only when it still
  points at its starting commit or an upstream branch contains its commits;
  remote branches stay. For a clone member, the rule applies to the branch
  that was fetched back. A rebase- or squash-merged branch is kept: after
  confirming the merged PR, forget it with `jj bookmark forget <key>` in
  `repo/<name>`.
- `--archive` copies the manifest into the matching `ticket/*-<issue>-*/`
  folder.

Done when `list` no longer shows the key and `prune` reports no drift.

## Repair

`bash scripts/worktree.sh prune` reports drift between manifests, jj
workspaces, and Git worktrees. `prune --apply` repairs what it can. Retire
members only through `drop`, `remove`, or `prune`. When you delete a
linked member directory by hand, its jj workspace and Git worktree stay
registered. When you delete a clone member directory by hand, the work
that is only in the clone is lost. For `vcs=jj`, its jj repo config
directory also stays.

`prune` reports these items:

- A member whose directory is gone. `--apply` drops it from the manifest.
  For a linked member, `--apply` also forgets the jj workspace and removes
  the Git worktree entry. A clone member has no workspace and no entry,
  and `prune` cannot fetch back its branch.
- A clone member path that is a symbolic link, has no `.git` directory, or
  has no `.jj` directory (`vcs=jj`), and a member path that `prune` cannot
  check. `prune` keeps the member. Show it to the user.
- A repository directory (with `.git` or `.jj`) in a set that the manifest
  does not list, for example a stray clone. `prune` does not change it,
  also with `--apply`. Show it to the user.
- A jj repo config directory (`$XDG_CONFIG_HOME/jj/repos/<id>/`) of a
  repository under `repo/` or `worktree/` when that repository is gone or
  has another config ID. `prune` does not change it, also with `--apply`.
  The user decides whether to delete it. `prune` does not examine the
  config directories of other repositories.
- A set with a manifest that is not valid, and a set that another command
  holds. `prune` does not change such a set.

`prune` deletes no member directory and no jj repo config directory.
