---
name: copilot-pr-review
description: Use after each push to one of our pull requests, when a Copilot review or a human review arrives, or when a pull request is ready to fold into its final commits. Runs the Copilot review loop until Copilot has no open issue, handles a human review round over all pull requests of the story, then folds the history.
---

# Copilot review loop

Team rule: each pull request of ours stays under Copilot review until
Copilot has no open issue on its head. Copilot often lacks the design scope,
so you check every finding against the code and the settled decisions, fix
what is clearly in scope, answer what is not, and bring only the design
questions to the user.

If the project's instructions name an adaptation of this skill (for example
`docs/agents/copilot-pr-review.md`), read it first; where it differs, it wins.

## Tools

Paths below are relative to the directory of this file.

- `scripts/pr-review-status.sh <target>...`: head, the empty sections of the
  body, latest Copilot review and the commit it reviewed, open threads with
  their first comment id and author kind.
- `scripts/pr-threads.sh <target> [--out <file>]`: every inline thread with
  the full text of each comment (`gh pr view` does not show them).
- `scripts/pr-copilot.sh request|wait|reply <target> ...`: request a review,
  wait for the review of the current head, reply to and resolve a Copilot
  thread. `reply` refuses a human reviewer's thread.

A `<target>` is `owner/name#<number>`. `name#<number>` takes the owner from
`$PR_REVIEW_OWNER`, else from the current repository; `<number>` is a pull
request of the current repository. The scripts need `gh` and `jq`. Each
prints its usage with no arguments.

Optional tools, used when present:

- `hc` (Herdr): `wait --bg` runs the wait in a background terminal.
- Jujutsu: `vcs.md` gives the jj commands, and the git commands for a
  checkout that is not a jj repository.
- A reviewer subagent: checks the findings of a round (step 2).
- `skill://grilling`: the format of the questions to the user (step 3);
  without it, read `questions.md`.

**Project notes** below means the places where the project keeps its settled
scope and decisions: for example a ticket `STATUS.md`, a `decision-log.md`, a
design document, scope discussion notes, the pull request body, and earlier
replies on the pull request.

## 1. Request and wait

After each push, run `bash scripts/pr-copilot.sh request <target>`. It skips
the request when Copilot is already a requested reviewer.

Then wait for the review of the new head. The wait counts only a review
after the recorded time of the request, so it also works after a request
with no push (replies only). GitHub sends no event for a review, so the
wait polls:

- To keep working while Copilot reviews, run
  `bash scripts/pr-copilot.sh wait <target> --bg --timeout 2700`. With `hc`,
  it starts the wait in an hc terminal and prints the `hc wait` command to
  run next; without `hc`, it waits in the foreground.
- Else run `bash scripts/pr-copilot.sh wait <target> --timeout 2700`.

Done when `bash scripts/pr-review-status.sh <target>` shows the latest
Copilot review on the current head. Until then the loop is still running:
keep the turn open and report the pull request as waiting, not done. When
the wait times out with no review, tell the user: Copilot can fail or run
out of quota without a sign on the pull request.

## 2. Check every finding

For each open thread, find the facts yourself; the user decides only design
questions. Check the claim against the code at the pull request head and the
project notes.

When the harness has subagents, and the round has more than one thread or a
thread needs more than a few file reads, give the check of the round to one
reviewer subagent per pull request (a role that reads with a shell and can
judge a claim). Give it, for each thread: the repository, the checkout and
the head revision, the comment id and the full comment text, the command
`bash <this directory>/scripts/pr-threads.sh <target> --out <file>`, the file
and line of the comment and the related files, read commands that do not
change the checkout (for example `git show <rev>:<path>`), and the project
notes that may apply, each with its path and line. Ask for the class of each
thread, the evidence (file, line, quoted code), and a reply text for class
A; for a "not found", the places it searched. Without subagents, do the same
check yourself.

Put each Copilot finding in one class:

- **A - answer.** The claim is false for the current code, repeats a settled
  decision, is out of the scope of the pull request, or its fix causes other
  problems. You have the evidence or the decision to show.
  - **Unreachable** is an A: the claim needs a state that an invariant
    prevents, for example a value that only this code writes, a field that
    the API cannot change, or an input that a validator already rejects.
    Name the invariant and the code that enforces it. The reply explains the
    invariant; the code gets no guard and no test for that state.
- **B - fix.** The claim is valid, the defect can occur in production, and
  the fix needs no design decision. All are true:
  - the fix changes only files that the pull request changes, and their tests;
  - it changes no public API, schema, CRD, setting default, or dependency;
  - it keeps the scope and non-goals that the pull request body states;
  - the project's tests and review gates pass after it (step 3 checks this).
- **C - discuss.** The claim is valid, but the fix changes behavior that a
  user decision, a design document, or another pull request owns, or the
  claim is valid only in part. When you are not sure between B and C, use C.

A human reviewer's thread in the round is not classed A, B, or C: it follows
the Human review round below, in the same round.

For a race window, the finding is the window: list every object and every
point in time that the same window reaches in this pull request, so one fix
closes all of them.

Done when every open thread has a class (or is a human thread) and evidence,
and you read the code yourself for each item whose evidence is thin.

## 3. Act on each class

- **A:** write the reply with the evidence or a link to the decision, then
  `bash scripts/pr-copilot.sh reply <target> <comment-id> <body-file>`
  (it replies and resolves).
- **B:** fix each item in a new child commit on the pull request branch, with
  a test when the behavior changes (`vcs.md`; no amend). Then run the
  project's tests and review gates. When a gate fails, correct the fix, or
  move the item to C. Push later, in step 4.
- **C:** stop and ask the user in one round, with `skill://grilling` (or the
  format in `questions.md`). The round also holds the questions of the
  human threads. Open the message with the A threads you answered (links)
  and the B commits you made. For each C item: the problem in plain words,
  its evidence in the code, the options, and your recommendation. Then wait
  for the answers. A question that depends on another answer goes to a next
  question round, before the push of step 4.
  - A fix: a child commit, as for B.
  - No change: reply on the thread with the decision and its reason, and
    resolve it.
  - Deferred: an **open question**. Reply on the thread that it is deferred
    and why, resolve it, and keep it for the report.

Record each new decision, with its scope (which files, objects, or cases it
covers), in the project notes, so that the next round classifies a repeated
claim as A. When a decision changes the scope or the non-goals, propose a
change of the pull request body: Copilot reads the scope there.

Done when each A thread is answered and resolved, each B item has a commit
that passes the gates, each C item is fixed, rejected, or deferred, and each
human thread has its fix or decision.

## 4. Push once per round

When the round made commits, for each changed pull request: run the
project's tests and review gates on the new tree, push one time (the fixes
of Copilot and human threads together), then reply to each fixed Copilot
thread with its fix commit and resolve it.

Then decide the next round. From round 4, when the round had only A items or
nit-level B items, ask the user before the next request. On a "no", stop the
loop and report (step 6) that Copilot has not reviewed the new head. Else go
back to step 1.

Done when the push is on the remote, every fixed Copilot thread is resolved,
and the next round is started or stopped. A round without a commit has no
push: when no Copilot thread is open, go to step 5.

## 5. Fold when Copilot has no issue

Copilot has no issue when its latest review is on the current head and no
Copilot thread is open. Give the step 6 report at that point. Fold when, in
addition, no human review is in progress. While a human reviewer works, keep
adding child commits (each push still runs steps 1 to 4) and fold after the
approval.

- Default: one feature commit with the same tree as the head (`vcs.md`),
  with a message that describes the whole change. Run the gates, then push
  it with the lease that `vcs.md` gives.
- If a few commits make the human review easier (for example a refactor that
  moves code, then the change), explain the cut and ask the user first.
- After a fold with an equal tree, do not request Copilot again:
  `pr-review-status.sh` shows that the review of the old head covers the
  new head (same tree).

Done when the pull request head is the folded commit, the trees are equal,
and the report names the old and the new head.

## 6. Report

Give the user one report, and write it also to the project notes (for
example the status file of the ticket):

- per round: the A threads (link and reason), the B fixes (commit and
  change), the C decisions (commit, rejection, or deferral), and the human
  threads (fix and draft);
- the old and the new head of the fold, added when the fold is done;
- **Open questions**: the deferred C items, follow-ups out of scope, and
  proposed body changes not yet made.

Done when the report lists every thread of every round and every open
question.

## Human review round

A human reviewer gives a standard, not only a fix. Read each comment as one
instance of a class, and close that class in every open pull request of the
same story in the same round: the reviewer then finds it one time, not one
time per pull request.

1. Read all of the round first: `scripts/pr-review-status.sh` on every open
   pull request of the story. A reviewer often comments on several in one
   pass.
2. For each human thread, find the facts as in step 2. When the reviewer
   points at existing code, read it as "do it the way that code does".
   Then name its class: a rule of the project's review standards, or one new
   sentence.
3. Sweep: check the feature commits of every open pull request of the story
   for each class of the round (a reviewer subagent per class when you have
   one). Fix a finding of the same class in this round.
4. Ask the user in the question round of step 3: each thread and each sweep
   finding, with your recommended fix.
5. Fix with child commits, so the reviewer sees what changed since the last
   review. Run the gates on the new tree, and push each changed pull request
   one time for the round (step 4). Write the reply to each human thread as
   a draft for the user, with its fix commit (`reply` refuses a human
   thread): the user posts it.
6. When the project keeps review standards, add each new class there as one
   sentence that a reviewer can check.

Done when every human thread of the round has a draft reply, each class was
swept over every open pull request of the story, and each changed pull
request got one push.
