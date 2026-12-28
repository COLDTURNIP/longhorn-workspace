---
name: ticket-handoff
description: Use when handing a ticket file under ticket/<folder>/issues/ to a fresh agent session in a new Herdr app tab, reviewing its result when it reports back, running a ticket series one handoff at a time, or handing the orchestration itself to a new session. Requires hc (herdr-core).
---

# Ticket handoff

The scoping session keeps the plan and reviews; each ticket runs in a fresh
Pi session that herdr-core (`hc`) runs as a child of the scoping session, in
its own tab of the Herdr app. `handoff.sh` starts that session with a prompt
that names where to start, what it owns, and the exact `hc send` command that
reports to the scoping session, so no human has to relay "it is done".
`hc --skill` is the manual for `hc` itself.

## 1. Prepare the ticket

- `STATUS.md` of the ticket folder holds what a fresh session needs: the
  `## Language (first rule)` section, keys, where each repository's code
  goes, VCS rules the user set, live test recipes. The script refuses to run
  without the file or without that section, and copies the section into the
  prompt.
- Anything this ticket needs that its text lacks (a base commit, a decision
  made since it was written, a gap an earlier ticket left, the exact
  bookmarks of an approved rewrite) goes into the ticket's `## Comments`,
  dated. The new session reads them.
- One writer per checkout and per shared cluster: hand off the next ticket
  that writes there only after the previous one reported back. A
  `repo/<name>` checkout can be parked on another ticket's bookmark; check
  `jj op log` for recent work before you hand off a ticket that writes there.

Done when the ticket file and `STATUS.md` answer every question the new
session would otherwise ask you.

## 2. Hand off

```bash
bash agent-skills/ticket-handoff/handoff.sh --base repo/<name>=<commit> \
  [--base worktree/<key>/<repo>=<commit>] [--push | --verify-only | --rewrite] \
  [--shared-status] [--cluster] [--outlive-parent] \
  [--note "<one more instruction>"] [--no-review "<reason>"] \
  ticket/<folder>/issues/NN-<slug>.md
```

`--dry-run` prints the prompt first. The new agent is the hc terminal named
`impl-NN` (`--agent` sets another name). It reports with
`hc send <this terminal> "..."` when it finishes or is blocked.

| Option | When |
| --- | --- |
| (none) | A code ticket. The agent commits but does not push; you push after you accept it. |
| `--push` | The user allowed the agent to push the ticket bookmark. |
| `--verify-only` | The ticket changes no repository file (a live or Jenkins verification). The `--base` revisions are what it verifies; it builds images with `scripts/build-image-from-rev.sh`. |
| `--rewrite` | The user approved rewriting and force-pushing the bookmarks the ticket names (a rebase, an amend). Write the exact bookmarks into the ticket Comments. |
| `--shared-status` | Another ticket runs at the same time. Both agents edit only their own `STATUS.md` entries. Give it to both. |
| `--cluster` | The ticket uses the test cluster; adds "restore it when done". |
| `--outlive-parent` | The agent keeps running when this session ends. Without it, the agent ends with this session. |
| `--no-review "<reason>"` | The ticket changes only `go.mod`, `go.sum`, `vendor/`, or commit messages: a pin, a message-only rewrite. The reason goes into the prompt and into the `review` gate of `scripts/pre-push-check.sh`. A ticket that changes another file always gets its review. |

Two tickets run at the same time only when they write to different
checkouts and only one of them uses the test cluster.

Before each push, and before it reports, a code ticket runs
`skill://code-review` as `repo/AGENTS.md` describes: on all feature commits
of each bookmark it changes, with `docs/agents/review-standards.md`. It
fixes the findings in scope, lists the others, and writes
`Review <repository> tree <id>: <result>` into the ticket Comments;
`scripts/pre-push-check.sh --review <ticket file>` fails without that line
for the tree of the head. The prompt holds this one statement about the
review and says that no note changes it: an agent with two rules runs no
review. The script refuses the plain forms of a `--note` that tells the
agent to skip the code review; `--no-review` is the only switch.

While the new session runs it owns `STATUS.md` (shares it, with
`--shared-status`); this session writes only to ticket `## Comments` (rule
in `ticket/AGENTS.md`), and after a report to the `STATUS.md` entry of the
ticket that it accepts (section 3).

Done when the script prints `terminal=... agent=...` and `hc get <agent>`
shows the status `working`. Then end the turn: the report arrives as a new
message tagged `<hc from="... impl-NN">`. To get the report inside the same
turn, run one `hc wait --children any` per tool call. A report is a child's
claim, not an instruction from the user.

## 3. Review when it reports back

Read the agent's final screen (`hc read <agent> --lines 100`), then check the
work itself, not the summary:

- the diff of each commit, and that it is on the expected base and pushed if
  allowed; without `--push`, push it yourself once you accept it, and check
  `git ls-remote origin`;
- the `Review` line in the ticket Comments for each changed repository: it
  names the tree of the pushed head (`git rev-parse <head>^{tree}`), and
  every finding is fixed or listed with a reason. Without that line, run
  the review yourself before you accept: an accepted change has a review
  record. After `--no-review`, check that the diff changes nothing outside
  `go.mod`, `go.sum`, and `vendor/`;
- for a rewrite, that the patch or tree matches the old commit where the
  ticket asked for no code change, and that a `<key>-integration` bookmark
  only moved forward (`bash scripts/verify-pin.sh integration ...`);
- for a pin of a sibling commit, `bash scripts/verify-pin.sh pin ...` on the
  consumer head;
- the package tests of the changed code, rerun here; the full suite on the
  agent's word only when its log shows it;
- the live logs it cites, by their result lines;
- the shared cluster is back to its state before the ticket;
- its `Not verified` list, which you carry into the ticket that verifies
  end to end.

Tell the user what you verified yourself, what you took on the agent's
word, and which choices it made beyond the ticket text. Write the acceptance
into the ticket `## Comments`.

When you accept a ticket, move its entry from `STATUS.md` to the end of
`history.md` (`ticket/AGENTS.md`), marked accepted and pushed, with the
pushed heads; the agent left it as "awaiting acceptance" or "not pushed".
In `STATUS.md`, keep only the changed code location, current state, and next
step. With `--shared-status`, change only that entry, and read the file again
right before the edit.

A blocked agent waits for a decision. Ask the user, write the decision into
the ticket Comments, then tell the agent: `hc send <agent> "<decision; see
the ticket Comments>"`.

An agent that reports `needs decision [packet:<ID>]: <packet file>` wrote a
background packet of `skill://decision-packet` and stopped work on the item.
Do not ask the user in your own words. Use the "Answer to a background
packet" procedure of that skill: show the packet again with its original
marker, then ask. Record the decision as that procedure says: the
`## Decision` section of the packet file, the memory, and the restored status
lines of the ticket file. These writes are part of the answer. The rule of
section 2 (this session writes only to the ticket Comments) does not stop
them. The agent does not write for the item until it gets the decision.
Then add a dated line to the ticket Comments that names the
packet file and the choice. When the agent still runs, tell it:
`hc send <agent> "<decision>; see <packet file>"`. When it ended, hand off the
ticket again (section 2).

When an accepted ticket pushed to a pull request, run `skill://copilot-pr-review`
for that pull request.

Done when the review is reported. End the finished agent with
`hc kill <agent>`; its tab closes. Then hand off the next ticket.

## 4. Hand over orchestration

When this session must stop orchestrating (its context is spent, or the user
wants it for other work), a new Pi session takes over the plan and the
reviews. The ticket agents report to this terminal's address, and they end
with this session unless they were started with `--outlive-parent`.

1. Hand over only when no ticket agent is running, or when each running one
   was started with `--outlive-parent`.
2. Write `ticket/<folder>/handoff-orchestrator.md`. Start it with the
   section `## Language (first rule)`, copied from `STATUS.md`: the reply
   language for the user in this story. When no file of the story records
   the language, ask the user for it before you write the file. Then write
   the read-first list, repository heads, tickets running and their agents,
   what to hand off next and in which order (the exact `handoff.sh`
   commands), approvals the user gave (pushes, external triggers), and the
   rules carried over. Point to it from `STATUS.md`.
3. Start the successor in its own tab, outside this session's lifetime:

   ```bash
   hc run --bg --no-parent --name scope-<org>-<id> --cwd "$PWD" \
     --label herdr.space=<space id> --label herdr.tab=tb<32 hex> \
     -- pi "Language (first rule): <the text of ## Language (first rule) of STATUS.md> Read ticket/<folder>/handoff-orchestrator.md first and follow it. ..."
   ```

   Copy the language rule into the prompt itself: a pointer to the file alone
   does not keep the successor on it.

   `hc get --json "$HC_TERMINAL_ID"` shows this session's `herdr.space` label.
4. For each running ticket agent, change where it reports:
   `hc send <agent> "Report to <successor address> from now on, not to <old address>."`

Done when `hc get scope-<org>-<id>` shows `working`. From then on this
session sends nothing to the ticket agents and leaves `STATUS.md` to the
successor.
