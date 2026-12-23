---
name: branch-cleanup
description: >
  Use when asked to find, preview, or delete finished branches of the repo/*
  checkouts, local and on the fork: branches whose pull requests are merged,
  local copies of pull requests that are done, or branches of closed tickets.
---

# Branch cleanup

[branch_cleanup.py](branch_cleanup.py) does the scan and the deletion. Run
`python3 -I <skill-directory>/branch_cleanup.py --help` for the categories,
the filters, and the exit codes. Its fork check reads the `origin` URL of
each entry in `repo/repo-list.json`, the per-user file that
`scripts/repo-init.sh` also reads. Thus no account name is in the script.

## Steps

1. Fetch the remote `upstream` of the repositories in scope (for jj:
   `jj git fetch --remote upstream`). `unique=` counts against these refs.
2. Preview from the workspace root:

   ```bash
   python3 -I agent-skills/branch-cleanup/branch_cleanup.py
   ```

   The preview is done when each `CANDIDATE`, `SKIP`, `UNLISTED`, and
   `ERROR` line is in the report to the user. Group the candidates by
   category. Mark each branch whose deletion removes work from the fork:
   - a `ticket-closed` branch with `unique>0`: its commits are not upstream;
   - a `merged` branch with `tip=-`: it has commits after the last commit
     of its pull request.
3. Get the approval of the user for the categories or the branches. Then
   run the same command with `--delete`, and with `--category` or `--branch
   REPO:NAME` for a part of the list. The script classifies again before
   it deletes, and it deletes only the branches that are still a
   `CANDIDATE` of a selected category.
4. Report the `DELETED` and `ERROR` lines and the exit code.

## Lines that need the user

- `SKIP`: the script does not touch that repository. The line gives the
  reason: for example, the remote `origin` or its push URL is not the fork
  in `repo-list.json`, the fork belongs to the upstream owner, or the entry
  has no `upstream`. The user corrects the remote or the entry.
- `UNLISTED`: a clone under `repo/` that `repo-list.json` does not list, for
  example a temporary clone of one ticket. Show it to the user. Before the
  user removes it by hand, count its commits that are not in
  `repo/<repository>`: they exist only in that clone.
- Worktree sets are not in scope: a branch that is the key of a set, or a
  `<key>-wip` branch, is `KEEP`. Remove a set with `scripts/worktree.sh
  remove` (`skill://worktree-set`), then run this skill again.

## Offline verification

```bash
bash agent-skills/branch-cleanup/tests/test_branch_cleanup.sh
```

The test uses a fake `gh` and local bare repositories; it reaches no GitHub
resource.
