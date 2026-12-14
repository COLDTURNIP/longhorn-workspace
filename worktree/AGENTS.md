# Worktree Set Router

This file applies to everything under `worktree/`. Each `worktree/<key>/`
is a worktree set: one member per repository, all on the branch `<key>`.
Its `worktree.json` records the `kind` of each member. A `linked` member is
a Git worktree of `repo/<repo>`, and a jj workspace when the repository uses
jj. A `clone` member is a local clone of `repo/<repo>` with its own `.git`
directory, and its own jj repository when the repository uses jj (`vcs` in
`status --json` and in `worktree.json`). Create, inspect, and remove sets with
`skill://worktree-set` and `scripts/worktree.sh`.

## Working in a member

- Treat `worktree/<key>/<repo>/` exactly like `repo/<repo>/`: read and
  follow `repo/AGENTS.md` and the repository's own `AGENTS.md` before acting.
- Run jj, git, and make with the member as the working directory (`cd` into
  it, or `-R` / `-C` with the member path). `worktree/` and `worktree/<key>/`
  belong to the workspace-root jj repository, so jj commands there act on
  the root repository, not the member.
- One writer per member directory. Give each parallel agent its own set or
  member, never a member or canonical checkout (`repo/<repo>`) that another
  writer holds.
- Commit with jj, then move the branch to the new work with
  `bash scripts/worktree.sh bookmark <key>` (it runs
  `jj bookmark advance <key> --to @-` per member). Push only that branch:
  `jj git push --remote origin --bookmark <key>`.
- Pass the member path to `skill://go-import-check`, for example
  `python3 agent-skills/go-import-check/scripts/check.py worktree/<key>/<repo>`.
- The sync-crd-helm and interaction-mapper skill scripts always read or
  write `repo/longhorn-manager`, `repo/longhorn`, and `repo/types`. From a
  worktree set they act on the canonical checkouts, not the member. These
  repositories are often clone members: do not trust the result of these
  scripts for the member.

## Clone members

- Recognize a clone member: `kind=clone` in `status`, or its `.git` is a
  directory (the `.git` of a linked member is a file).
- A clone member fetches by itself. A fetch in `repo/<repo>` does not reach
  it, and a query in `repo/<repo>` does not see its commits or bookmarks.
  Fetch with `bash scripts/worktree.sh sync <key>` (all members of the set),
  or inside the member: `jj git fetch --remote upstream --remote origin`
  (`vcs=jj`), or `git fetch upstream` and `git fetch origin` (`vcs=git`).
  `status` does not fetch: run `sync <key>` before you read `behind` or
  `merged`.
- Rebase a clone member by hand, inside it, after a fetch (`sync` runs
  no rebase):
  `jj rebase -b @ -o 'trunk()'` (`vcs=jj`), or `git rebase upstream/<trunk>`
  (`vcs=git`). In a `vcs=git` member, use Git only: jj there acts on the
  workspace-root repository.
- `drop` and `remove` fetch the branch `<key>` of a clone member back into
  `repo/<repo>` before they delete the clone; other branches and stashes in
  the clone are deleted.
- `prune --apply` drops a clone member whose directory is gone. `prune`
  only reports the jj repo config directory of a clone that is gone. It
  also only reports a repository directory in a set that the manifest does
  not list.

## Finishing

Run `bash scripts/worktree.sh sync <key>`, then check
`bash scripts/worktree.sh status <key> --remote` before removing a set,
then run `bash scripts/worktree.sh remove <key>`. Retire members only through
that script. Files it reports as leftovers belong to no member; show them to
the user before deleting them by hand.
