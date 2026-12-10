# Copilot review loop

Team rule: every pull request of ours stays under Copilot review until Copilot
has no open issue on the current head. Copilot often lacks the design scope,
so the agent triages each finding before the user sees it, and the user gets
one batched decision per round.

## Steps

1. **Request.** After each push to a pull request, run
   `bash scripts/pr-copilot.sh request <repository>#<number>`. Then start
   `hc run --bg --rm --name copilot-<number> -- bash scripts/pr-copilot.sh wait <repository>#<number>`
   and continue other work; `hc wait copilot-<number>` returns when Copilot
   has reviewed the head. Done when the request prints the pull request URL.
2. **Read.** Run `bash scripts/pr-review-status.sh <repository>#<number>`.
   Done when the latest Copilot review is on the current head.
3. **Triage** every open Copilot thread into one class. Read the code at the
   pull request head for each claim; never classify from the comment text
   alone. Check the settled decisions first: the `STATUS.md` decision lines
   and `decision-log.md` of the ticket, the LEP, and earlier replies on the
   pull request.
   - **A - not valid or outside the agreed scope.** The claim is false for
     the current code, or it repeats a settled decision. Write a short reply
     with the evidence or the decision link, then post it and resolve the
     thread: `bash scripts/pr-copilot.sh reply <repository>#<number> <comment-id> <body-file>`.
   - **B - valid, no design change.** A bug, a missing test, or a leak inside
     the scope of the pull request. Propose the fix: files, behavior, tests,
     and the commits it changes.
   - **C - design question.** The fix changes behavior that a user decision,
     the LEP, or another pull request owns, or the claim is valid only in
     part. Describe the options with a recommendation.
   Done when every open Copilot thread has a class.
4. **Report once.** Send the user one message per round: the class A
   threads already answered (links), then each B and C item with its
   evidence and proposal, numbered so that one reply can decide all of them.
   Do not stop at each thread.
5. **Act.** For approved B and C items, change the code (a ticket when the
   change is not trivial), get the rewrite approval that `AGENTS.md`
   requires, push, reply to the threads with the fix commit, resolve them,
   and go back to step 1. Record each new decision in `STATUS.md`, so that
   the next round classifies a repeated claim as A.

Human reviewer threads never go through `pr-copilot.sh reply` (it refuses
them): write drafts under `ticket/<folder>/drafts/` for the user.

## Fewer wrong findings

Put the design scope where Copilot reads it: the pull request body names the
LEP, the non-goals, and the settled decisions that reviewers asked about
(for example "V2 backing images keep the unspecified family; they are
deprecated"). When a round settles a new decision, propose the matching
change of the pull request body to the user.
