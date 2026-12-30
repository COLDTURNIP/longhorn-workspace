# Copilot review in this workspace

`skill://copilot-pr-review` runs the general loop. This file adds the rules of
this workspace; where they differ, this file wins.

## Scope

The loop runs on each pull request of ours, with these exceptions:

- `longhorn/website`: no Copilot review. This repository holds only
  documentation.
- `longhorn/longhorn`: Copilot review only when the pull request changes a
  Helm chart, a manifest, or a script: a file under `chart/`, `deploy/`,
  `uninstall/`, or `scripts/`. A pull request that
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

- Write each target with its owner: `longhorn/<repository>#<number>`. The
  workspace root is a different repository, so a target without an owner
  resolves to the wrong one.
- Run the scripts from the workspace root:
  `bash agent-skills/copilot-pr-review/scripts/<script> ...`.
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
- A finding whose fix adds a mechanism or handles a scenario that the
  story shape does not list is class C, also when the claim is valid. Its
  packet follows "Review request beyond the requirement" in
  `docs/agents/decision-rules.md`.
- A Copilot finding that asks for new code and that meets the class B
  rules goes to the challenge below before anyone writes the fix. Step 4
  of the challenge gives its final class.

## Challenge of add findings

An add finding asks for new code: a guard, a check, a state, a
mechanism, a test, or a log. Before anyone writes the fix of an add
finding, a challenger on another model family judges it. The text names
roles, not models: the `## Model roles` section of the user's personal
instructions file gives the model of each role.
When that section is missing, or when the model of a role is not
available, ask the user. Do not use a different model.

The roles:

- `review-finder`: the model of the `reviewer` agents of the review
  (`skill://code-review`, the check of a Copilot round).
- `review-challenger`: the model that judges the add findings of the
  `review-finder`.
- `second-finder` (optional): a finder of another family, only for the
  question "what is wrong or risky".

Rule with no exception: the finder and the challenger of one finding are
of different model families. Copilot and the `second-finder` have the
family of their model: their findings go to the challenger that the
`## Model roles` section names for that family.

Steps:

1. Collect the add findings of the review: of the `reviewer` agents, of
   Copilot (the candidates for class B), and of the `second-finder` when
   it runs. Give each finding to exactly one challenger, of another family
   than its source: the findings of the `review-finder` go to the
   `review-challenger`, the findings of Copilot and of the `second-finder`
   go to the challenger for their family. Write one file for each
   challenger, one finding per line, with no author and no confidence:
   `F<n> | <path>:<line at head> | <class> | <what> | <requested change> | <evidence>`.
   Keep the list of the source of each `F<n>` outside these files.
2. Start one `reviewer` agent for each file, with the `model` field of
   the `subagent` task. Its brief names its findings file, the head and
   the base of the change, the read commands
   (`git -C <repo> show <head>:<path>`, the diff without `vendor/`), and
   the issue and pull request text. It reads no GitHub, no web, and no
   other review notes. It gives one verdict for each finding of its file:
   - `confirm`: the claim holds in the code.
   - `refute`: the code shows that the claim is wrong.
   - `no-trigger`: the state cannot occur (name the precondition and the
     code that enforces it), the wrong result has no visible effect, or
     the pull request does not touch the behavior.
   - `smaller-fix`: the claim holds, and a smaller change solves it.
   - `downgrade`: the claim holds, but it is not worth a review comment.

   A `refute` or a `no-trigger` needs evidence from the code (a
   `path:line` or a quoted line); without it, the verdict is `confirm`. A
   realistic runtime state that the challenger cannot disprove (a node
   down, an instance manager restart, an upgrade in progress, informer
   lag, a replica that fails during an operation) is not a `no-trigger`.
   The challenger can add a new finding only when it is a blocking
   defect with a trigger and a wrong result.
3. Decide each finding yourself before you act on it. Read the code again
   for each verdict that is not `confirm`. Use your own reason from the
   code (a line, a guard, an invariant, a sentence of the issue). "The
   challenger disagreed" is not a reason. When the challenger is wrong and
   you can show why, keep the finding. Check a new finding of the
   challenger in the code before you accept it.
4. Act on your decision:
   - `confirm`: when the fix meets each class B rule of
     `skill://copilot-pr-review` step 2 and the story-shape rule above,
     it is class B: fix it. If not, it is class C.
   - `smaller-fix`: as `confirm`, with the smaller change.
   - `refute`, `no-trigger`: no code; a reply with the evidence (class A).
   - `downgrade`: no code; one line in the ticket, and for a Copilot
     thread a class A reply with the reason. A downgrade never drops a
     finding of the classes name or text: such a finding keeps its class.
5. A finding that removes or simplifies code does not go to the
   challenger. When the author disagrees with one, it goes to the user.
6. Write one line into the ticket `## Comments`, with the tree of the head
   that the challengers read
   (`git -C <repo> rev-parse <reviewed head>^{tree}`, first 8 digits):
   `Challenge <repository> tree <id>: <n> add findings, <c> confirm, <s> smaller-fix, <r> refute, <t> no-trigger, <d> downgrade`.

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
- Read each reviewer request as "Reviewer intent" below describes.
- The sweep covers the feature commits of each pull request
  (`<base>..<head>`, without the `DO NOT MERGE` commits).
- Write each draft reply to `ticket/<folder>/drafts/`; the user posts it.
- Add each new class to `docs/agents/review-standards.md` as one sentence,
  and commit the workspace.

### Reviewer intent

- When a reviewer points at existing code, read the request as "use that
  code", not only "move this code". The fix removes the duplicate; it does
  not relocate it.
- In a suggestion block, the request is the stated reason and the lines
  that the block changes. The lines that the block keeps unchanged are not
  a decision of the reviewer.
- Before you propose a change or a reply that disagrees on a pull request
  under human review, list the earlier threads of each reviewer on the
  same code, with their ids and their direction. A proposal against one of
  them names that thread and the new fact that changes it.
