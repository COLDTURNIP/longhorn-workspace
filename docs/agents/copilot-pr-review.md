# Copilot review in this workspace

`skill://copilot-pr-review` runs the general loop. This file adds the rules of
this workspace; where they differ, this file wins.

## Scope

The loop runs on each pull request of ours, with these exceptions:

- `longhorn/website`: no Copilot review. This repository holds only
  documentation.
- `longhorn/longhorn`: Copilot review only when the pull request changes a
  Helm chart, a manifest, or a build file: a file under `chart/`, `deploy/`,
  or `uninstall/`, or a `Makefile` or `*.mk` file. A pull request that
  changes only other files (for example a LEP under `enhancements/`, or a
  document) gets no Copilot review. When a pull request changes files of
  the two groups, the loop runs on all of the pull request.

Make the decision again after each push, from the files of the full pull
request: `gh pr diff <number> -R longhorn/<repository> --name-only`.

For a pull request without Copilot review, do not request a review and do
not wait for it: steps 1 to 4 do not apply. The fold of step 5 occurs when
no human review is in progress, and the Human review round applies. If
Copilot reviews the pull request anyway, do steps 2 to 4 for its threads.

## Targets and scripts

- Run the scripts from the workspace root through their entry points:
  `bash scripts/pr-review-status.sh`, `scripts/pr-threads.sh`,
  `scripts/pr-copilot.sh`. They read `<repository>#<number>` as
  `longhorn/<repository>#<number>`; the workspace root is a different
  repository. A fork needs its owner: `COLDTURNIP/<repository>#<number>`.
- The root `AGENTS.md` allows a reply to and a resolve of a Copilot thread
  with `pr-copilot.sh reply`, and `docs/agents/issue-tracker.md` allows the
  Copilot request. Every other GitHub write is a draft for the user.
- Use `wait --bg`: agents here run in Herdr, so the wait runs in an hc
  terminal. Wait with the `hc wait` command that it prints.

## Project notes

The settled decisions are, in this order: the ticket `decisions.md` (each
with its scope), `decision-log.md`, the LEP, and earlier replies on the pull
request. The `Tracked:` line of `STATUS.md` lists the pull requests of the
story. Write each new decision of a round to `decisions.md`, and the final
report to the ticket `## Comments`.

## Checking findings

- Give the check of a round to the `reviewer` agent. Use `scout` only for a
  lookup with a known start, never for a check that needs a judgement.
- Read code at a revision with `git -C repo/<name> show <rev>:<path>` and
  `git -C repo/<name> grep -n <pattern> <rev> -- <dir>`. A `repo/<name>`
  checkout can stand on the commit of another ticket.
- Name the class of a finding as the Human review round does: a section of
  `docs/agents/review-standards.md`, or one new sentence.

## Commits and push

- The pull request branch is a jj bookmark. Before each push, the fold push
  included, run `bash scripts/pre-push-check.sh` (`repo/AGENTS.md`). A push
  that changes the tree also needs a new code review of `repo/AGENTS.md`
  (its `Review` line names the tree); the fold keeps the tree, so the
  `Review` line of that tree still holds.
- A fix that is not small (more than a few lines, or a C decision that adds
  work) gets its own ticket file under `ticket/<folder>/issues/` first.
- `build(deps): DO NOT MERGE` commits stay separate below the feature commit
  (`skill://longhorn-build-system`): the fold base is the last of them.
- Write the fold message with `skill://commit-message`. The root `AGENTS.md`
  approves a fold into one feature commit with an equal tree and its
  `--force-with-lease` push. A split into more commits needs the user's yes.

## Human review round

- Read every pull request in the `Tracked:` line of `STATUS.md`.
- Read a pointer to existing code as `Reviewer intent` in
  `docs/agents/review-standards.md` describes.
- The sweep covers the feature commits of each pull request
  (`<base>..<head>`, without the `DO NOT MERGE` commits).
- Write each draft reply to `ticket/<folder>/drafts/`; the user posts it.
- Add each new class to `docs/agents/review-standards.md` as one sentence,
  and commit the workspace.
