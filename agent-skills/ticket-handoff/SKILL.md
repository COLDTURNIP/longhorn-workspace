---
name: ticket-handoff
description: Use when handing a ticket file under ticket/<folder>/issues/ to a fresh agent session in a new Herdr tab, reviewing its result when it reports back, running a ticket series one handoff at a time, or handing the orchestration itself to a new session. Requires HERDR_ENV=1.
---

# Ticket handoff

The scoping session keeps the plan and reviews; each ticket runs in a fresh
Pi session in its own Herdr tab. `handoff.sh` starts that session with a
prompt that names where to start, what it owns, and the exact command that
notifies the scoping session, so no human has to relay "it is done".

## 1. Prepare the ticket

- `STATUS.md` of the ticket folder holds what a fresh session needs: keys,
  where each repository's code goes, VCS rules the user set, live test
  recipes. The script refuses to run without it.
- Anything this ticket needs that its text lacks (a base commit, a decision
  made since it was written, a gap an earlier ticket left) goes into the
  ticket's `## Comments`, dated. The new session reads them.
- One writer per checkout and per shared cluster: hand off the next ticket
  that writes there only after the previous one reported back.

Done when the ticket file and `STATUS.md` answer every question the new
session would otherwise ask you.

## 2. Hand off

```bash
bash agent-skills/ticket-handoff/handoff.sh --base repo/<name>=<commit> \
  [--base worktree/<key>/<repo>=<commit>] [--push | --verify-only | --rewrite] \
  [--shared-status] [--cluster] \
  [--note "<one more instruction>"] ticket/<folder>/issues/NN-<slug>.md
```

`--dry-run` prints the prompt first. The script names this pane (default
`scope-<org>-<id>`) and tells the new agent to run
`herdr agent prompt <that name> "..."` when it finishes or is blocked.

| Option | When |
| --- | --- |
| (none) | A code ticket. The agent commits but does not push; you push after you accept it. |
| `--push` | The user allowed the agent to push the ticket bookmark. |
| `--verify-only` | The ticket changes no repository file (a live or Jenkins verification). The `--base` revisions are what it verifies; it builds images with `scripts/build-image-from-rev.sh`. |
| `--rewrite` | The user approved rewriting and force-pushing the bookmarks the ticket names (a rebase). Write the exact bookmarks into the ticket Comments. |
| `--shared-status` | Another ticket runs at the same time. Both agents edit only their own `STATUS.md` entries. Give it to both. |
| `--cluster` | The ticket uses the test cluster; adds "restore it when done". |

Two tickets run at the same time only when they write to different
checkouts and only one of them uses the test cluster.

While the new session runs it owns `STATUS.md` (shares it, with
`--shared-status`); this session writes only to ticket `## Comments` (rule
in `ticket/AGENTS.md`).

Done when the script prints `tab=... agent=...` and `herdr agent get <agent>`
shows `working`. Then end the turn: the notification wakes this session.

## 3. Review when it reports back

Read the agent's final message (`herdr agent read <agent> --source recent`),
then check the work itself, not the summary:

- the diff of each commit, and that it is on the expected base and pushed if
  allowed; without `--push`, push it yourself once you accept it, and check
  `git ls-remote origin`;
- the package tests of the changed code, rerun here; the full suite on the
  agent's word only when its log shows it;
- the live logs it cites, by their result lines;
- the shared cluster is back to its state before the ticket;
- its `Not verified` list, which you carry into the ticket that verifies
  end to end.

Tell the user what you verified yourself, what you took on the agent's
word, and which choices it made beyond the ticket text.

Done when the review is reported. Close the finished tab with
`herdr tab close <tab-id>` (`herdr tab list --workspace "$HERDR_WORKSPACE_ID"`
finds it), then hand off the next ticket.

## 4. Hand over orchestration

When this session must stop orchestrating (its context is spent, or the user
wants it for other work), a new Pi session takes over the plan and the
reviews under the same Herdr name, so the ticket agents' notifications reach
it.

1. Write `ticket/<folder>/handoff-orchestrator.md`: read-first list,
   repository heads, tickets running and their agents, what to hand off next
   and in which order (the exact `handoff.sh` commands), approvals the user
   gave (pushes, external triggers), and the rules carried over. Point to it
   from `STATUS.md`.
2. Free the name: `herdr agent rename "$HERDR_PANE_ID" <new name>`, for
   example `retro-<org>-<id>`.
3. Start the successor under the old name:

   ```bash
   tab=$(herdr tab create --workspace "$HERDR_WORKSPACE_ID" --cwd "$PWD" \
     --label "<org>-<id> orchestrator" --no-focus)
   # the root pane id is in the output, or: herdr tab list --workspace "$HERDR_WORKSPACE_ID"
   herdr agent start <scope name> --kind pi --pane <pane> --timeout 60000
   herdr agent prompt <scope name> "Read ticket/<folder>/handoff-orchestrator.md first and follow it. ..."
   ```

Done when `herdr agent get <scope name>` shows `working` in the new pane.
From then on this session sends nothing to the ticket agents and leaves
`STATUS.md` to the successor.
