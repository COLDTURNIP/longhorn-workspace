---
name: copilot-review
description: Use after each push to one of our pull requests, when a Copilot review or a human review arrives, or when a pull request is ready to fold into its final commits. Runs the Copilot review loop until Copilot has no open issue, handles a human review round over all pull requests of the story, then folds the history.
---

# Copilot review loop

Team rule: each pull request of ours stays under Copilot review until
Copilot has no open issue on its head. Copilot often lacks the design scope,
so you check every finding before the user sees it, and the user decides
everything that is left in one round of questions.

Scripts (both print usage with no arguments):

- `agent-skills/copilot-review/scripts/pr-review-status.sh <repository>#<number>...`: head, the empty
  sections of the body, latest Copilot review and the commit it reviewed,
  open threads with their first comment id and author kind.
- `agent-skills/copilot-review/scripts/pr-copilot.sh request|wait|reply <repository>#<number> ...`:
  request a review, wait for the review of the current head, reply to and
  resolve a Copilot thread. It refuses a human reviewer's thread: write a
  draft under `ticket/<folder>/drafts/` for the user instead.

## 1. Request and wait

After each push, run `bash agent-skills/copilot-review/scripts/pr-copilot.sh request <repository>#<number>`,
then block on the review of the new head:

```sh
bash agent-skills/copilot-review/scripts/pr-copilot.sh wait <repository>#<number> --timeout 2700
```

To do other work while Copilot reviews, run the same command with
`hc run --bg --name copilot-<number> -- ...` and come back to it; the
return of `hc wait` alone is not a result.

Done when `bash agent-skills/copilot-review/scripts/pr-review-status.sh <repository>#<number>` shows
the latest Copilot review on the current head. Until then, the loop is
still running: do not end the turn or report the pull request as done.

## 2. Check every finding

For each open Copilot thread, find the facts; never ask the user for a fact.
Check the code at the pull request head and the settled decisions: the
decision lines in the ticket `STATUS.md` and `decision-log.md`, the LEP,
and earlier replies on the pull request.

Keep the code reading out of this session: when the round has more than one
thread, or one thread needs more than a few file reads, delegate the check
of the round to one `reviewer` subagent per pull request (it reads with a
shell, and it can judge a claim). Do not use `scout` for a check that needs
a judgement; use it only for a lookup with a known start. Give the
reviewer, for each thread:

- the repository, the checkout, and the pull request head revision;
- the comment id and the full Copilot text;
- the thread command `bash agent-skills/copilot-review/scripts/pr-threads.sh <repository>#<number>
  --out /tmp/<file>`, which writes every inline thread with the full text
  of each comment (the reviewer can run it; `gh pr view` does not show
  inline threads);
- the start points: the file and line of the comment, and the related
  files you know;
- the read commands `git -C repo/<name> show <rev>:<path>` and
  `git -C repo/<name> grep -n <pattern> <rev> -- <dir>`;
- the settled decisions that may apply (paths and lines).

Ask for: per thread, the class below, the evidence (file, line, quoted
code), and for class A a reply text; for a "not found", the places it
searched. Check the evidence of each class A item before you post it, and
read the code yourself for any item whose evidence is thin.

Then put each finding in one class:

- **A - not valid or already decided.** The claim is false for the current
  code, or it repeats a settled decision. Reply with the evidence or the
  decision link, and resolve:
  `bash agent-skills/copilot-review/scripts/pr-copilot.sh reply <repository>#<number> <comment-id> <body-file>`.
- **B - valid, no design change.** A bug, a missing test, or a leak inside
  the scope of the pull request.
- **C - design question.** The fix changes behavior that a user decision,
  the LEP, or another pull request owns, or the claim is valid only in part.

Name the class of the finding as the Human review round does (a section of
`docs/agents/review-standards.md`, or one new sentence). For a race window,
the class is the window: the reviewer lists every object and every point in
time that the same window reaches, in this pull request, and the fix closes
all of them in one round.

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
needed. Record each new decision in the ticket `STATUS.md` with its scope
(which files, objects, or cases it covers), so that the
next round classifies a repeated claim as A. Propose a change of the pull
request body when a decision changes its scope or non-goals (the body is
where Copilot reads the scope). Review the new tree as `repo/AGENTS.md`
describes, push, reply to each fixed thread with the fix commit, resolve
it, and go back to step 1.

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
  `bash scripts/pre-push-check.sh` (the `Review` line of the equal tree
  still holds), and push with `--force-with-lease`.
- A fold into one feature commit with an equal tree is approved in
  `AGENTS.md`; a split into more commits needs the user's yes. Do not
  request Copilot again after a fold with an equal tree.

Done when the pull request head is the folded commit, the trees are equal,
and the report names the old and new heads.

## Human review round

A human reviewer gives a standard, not only a fix. Read each comment as one
instance of a class, and close that class in every pull request of the story
in the same round: the reviewer then finds it one time, not one time per
pull request.

1. Read all of the round first: `bash agent-skills/copilot-review/scripts/pr-review-status.sh` on every
   pull request in the `Tracked:` line of the ticket `STATUS.md`. A reviewer
   often comments on several pull requests in one pass.
2. For each human thread, find the facts as in section 2. Then name its class:
   the section of `docs/agents/review-standards.md` that it applies, or one
   new sentence when no section fits. `Reviewer intent` in that file says how
   to read a pointer to existing code.
3. Sweep. For each class of the round, run a `reviewer` on the feature
   commits of every open pull request of the story, with that class as its
   question. A finding of the same class in another pull request is fixed in
   this round.
4. Ask the user in one round, as in section 3: each thread and each sweep
   finding, with your recommended fix.
5. Fix with child commits, as in section 4. Without an amend, the reviewer sees
   what changed since the last review, and the issue gets no repeated
   timeline entries. Review the new tree, then push each pull request one
   time for the round. Write one reply per thread, with the fix commit, as a
   draft under `ticket/<folder>/drafts/`; the user posts it.
6. A new class becomes a rule: add it to `docs/agents/review-standards.md`
   as one sentence that a reviewer can check, and commit the workspace.

Done when every human thread of the round has a draft reply, each class was
swept over every open pull request of the story, and each changed pull
request got one push.
