---
name: copilot-review
description: Use after each push to one of our pull requests, when a Copilot review arrives, or when a pull request is ready to fold into its final commits. Runs the Copilot review loop until Copilot has no open issue, then folds the history.
---

# Copilot review loop

Team rule: each pull request of ours stays under Copilot review until
Copilot has no open issue on its head. Copilot often lacks the design scope,
so you check every finding before the user sees it, and the user decides
everything that is left in one round of questions.

Scripts (both print usage with no arguments):

- `scripts/pr-review-status.sh <repository>#<number>...`: head, latest
  Copilot review and the commit it reviewed, open threads with their first
  comment id and author kind.
- `scripts/pr-copilot.sh request|wait|reply <repository>#<number> ...`:
  request a review, wait for the review of the current head, reply to and
  resolve a Copilot thread. It refuses a human reviewer's thread: write a
  draft under `ticket/<folder>/drafts/` for the user instead.

## 1. Request and wait

After each push, run `bash scripts/pr-copilot.sh request <repository>#<number>`,
then start the wait in the background and continue other work:

```sh
hc run --bg --rm --name copilot-<number> -- bash scripts/pr-copilot.sh wait <repository>#<number>
```

Done when `hc wait copilot-<number>` returns and
`bash scripts/pr-review-status.sh <repository>#<number>` shows the latest
Copilot review on the current head.

## 2. Check every finding

For each open Copilot thread, find the facts yourself; never ask the user
for a fact. Read the code at the pull request head, and check the settled
decisions: the decision lines in the ticket `STATUS.md` and
`decision-log.md`, the LEP, and earlier replies on the pull request.
Dispatch a subagent with a fresh context when a check needs a long search.
Then put the finding in one class:

- **A - not valid or already decided.** The claim is false for the current
  code, or it repeats a settled decision. Reply with the evidence or the
  decision link, and resolve:
  `bash scripts/pr-copilot.sh reply <repository>#<number> <comment-id> <body-file>`.
- **B - valid, no design change.** A bug, a missing test, or a leak inside
  the scope of the pull request.
- **C - design question.** The fix changes behavior that a user decision,
  the LEP, or another pull request owns, or the claim is valid only in part.

Done when every open Copilot thread has a class and every class A thread is
answered and resolved.

## 3. Ask the user in one round

Run `skill://grilling` on the B and C findings. Each finding is a question
with your recommended answer: for B, the fix (files, behavior, tests); for
C, the options and your choice. Worded so that "yes" accepts the
recommendation. A question that depends on the answer to another open
question goes to a later round. Open the message with the class A threads
that you answered (links). If `skill://grilling` is not available, use its
format: number each question, give the recommendation after it, and ask the
whole round at once.

Done when the user has answered every question of the round.

## 4. Fix with child commits

For each decided fix, add a child commit on the pull request bookmark (a
ticket when the change is not small); do not amend, so no force-push is
needed. Record each new decision in the ticket `STATUS.md`, so that the
next round classifies a repeated claim as A. Propose a change of the pull
request body when a decision changes its scope or non-goals (the body is
where Copilot reads the scope). Push, reply to each fixed thread with the
fix commit, resolve it, and go back to step 1.

Done when the push is on `origin` and every fixed thread is resolved.

## 5. Fold when Copilot has no issue

Fold when the latest Copilot review is on the current head with no open
issue and no human review is in progress; while a human reviewer works,
keep adding child commits (each push still runs steps 1 to 4) and fold
when the reviewer approves.

- Default: one feature commit. Each `build(deps): DO NOT MERGE` commit stays
  a separate commit below it (`skill://longhorn-build-system`).
- If a few commits make the human review easier (for example a refactor
  that moves code, then the change), explain the cut and ask the user
  before you fold.
- Make the new commit with the same tree as the head, for example
  `jj new <parent>`, `jj restore --from <head>`, then the message by
  `skill://commit-message` describing the whole change. Check
  `git rev-parse <old head>^{tree} <new head>^{tree}` (equal), run
  `bash scripts/pre-push-check.sh`, and push with `--force-with-lease`.
- A fold into one feature commit with an equal tree is approved in
  `AGENTS.md`; a split into more commits needs the user's yes. Do not
  request Copilot again after a fold with an equal tree.

Done when the pull request head is the folded commit, the trees are equal,
and the report names the old and new heads.
