# Ticket Subtree Router

This file is authoritative for ticket layout and archive extraction under
`ticket/*`. Apply these invariants to every ticket directory.

## Ticket layout

Every ticket contains `description.md`: the problem description and
requirements.

Analysis tickets add:

- `logs/`: source archives and diagnostic material.
- `logs/extracted/`: extracted archive contents.
- `analysis_report.md`: the evidence-based analysis.
- `repro/`: reproduction resources.

The engineering skills add these when they need them, as described in
`docs/agents/issue-tracker.md`:

- `spec.md`: the spec.
- `issues/<NN>-<slug>.md`: one implementation or decision ticket per file.
- `map.md`: the wayfinder map.
- `research/<name>.md`: research notes.
- `drafts/<NN>-<slug>.md`: text for the user to post on GitHub.
- `packets/<packet ID>.md` (`<packet ID>-Q<n>.md` for a question of a
  grilling round): a background packet or an S1 notice of
  `skill://decision-packet`. A ticket file with a waiting packet has
  `Status: needs-decision` and the `Packet:` and `Previous status:` lines
  of `docs/agents/triage-labels.md`.

A ticket with work in progress keeps `STATUS.md`, the first file a resuming
agent reads:

```markdown
# Status: <ticket folder>

Updated: <UTC time>
Last upstream check: <UTC time>
Tracked: longhorn/longhorn#<issue> longhorn/<repository>#<pr> ...

## Language (first rule)
## Code locations
## Current state
## Next steps
## Live documents
```

- **Language (first rule)**: the reply language for the user in this story,
  and that `hc` reports, subagent results, and English tool output do not
  change it; files, tickets, commit messages, and agent prompts stay in
  English. The session that creates `STATUS.md` asks the user for the
  language when no file of the story records it.
- **Code locations**: one line per repository the ticket changes: its
  checkout path (`repo/<name>` or `worktree/<key>/<name>`), bookmark or
  branch, base, and remote. List every repository, also one outside the
  ticket's worktree set.
- **Current state**: one line per open pull request or work item: head,
  review and Copilot state, what blocks it. Not the history of how it got
  there.
- **Next steps**: what is waiting, and on whom.
- **Live documents**: `path: purpose` for each file that is still current;
  older files stay in place as history.

`STATUS.md` holds the current state only, because a resuming agent acts on
what it reads there. Two files beside it hold the rest:

- `decisions.md`: each user decision that still applies, one entry each:
  date, the decision, its scope (files, objects, or cases it covers), and
  where the user gave it. A resuming agent reads it after `STATUS.md`. When
  a decision or a design is superseded, move its entry to `decision-log.md`
  in the same edit.
- `history.md`: append-only record of finished work, newest last: each
  accepted ticket (heads, what was checked, what was not verified), each
  review round, each merge. When you accept a ticket, append its record here
  and keep only the changed code location and next step in `STATUS.md`.

Update `STATUS.md` at each milestone: a push, a verification result, a user
decision, an upstream change. `scripts/gh-activity.sh --status` reads its
`Tracked:` and `Last upstream check:` lines.

`STATUS.md` has one writer at a time. While a delegated session works on a
ticket of the folder (`skill://ticket-handoff`), it owns `STATUS.md`; the
delegating session writes only to the ticket file's `## Comments` and edits
`STATUS.md` again after the delegated session has reported back. Exception:
when the delegated session reports a background packet, the answer procedure
of `skill://decision-packet` also writes the packet file and the status lines
of the ticket file (`skill://ticket-handoff`, section 3).

Research that cites code names the commit it read, and reads at the
freshly fetched upstream default branch: a checkout parked on another
ticket's bookmark is not a source.

Every archive in `logs/` MUST have its own extraction directory at
`logs/extracted/<archive-name>/`. Here, `<archive-name>` is the archive
filename without its extension. Keep each archive's contents in its own
directory: bundles MUST NOT be merged, and extracted content MUST NOT be
placed directly in `logs/` or `logs/extracted/`.

## Description and analysis

A problem description is mandatory. Under `ticket/*`, use `description.md`
when it is present; ask for a description only when that file is absent or
insufficient.

`analysis_report.md` records, at minimum, **Finding**, **Evidence**,
**Correlation**, **Conclusion**, **Risks**, and **Next Steps**. Every evidence
citation MUST use a workspace-relative path. Analysis may propose changes or
describe intended fixes, but it MUST NOT implement code.

## Route specialized work

Use `skill://ticket-sanitizer` for ticket-folder naming and normalization
mechanics; keep those rules out of this router.

Use `skill://support-bundle-analysis` for support-bundle diagnosis mechanics.
Under `ticket/*`, it MUST follow this file's
`logs/extracted/<archive-name>/` location. Outside `ticket/*`, an explicit
destination or an already extracted location is sufficient; ask only when
neither is available.

For architecture and code alignment, use `skill://repo-navigator` when locating
code across repositories. Use `skill://interaction-mapper` for CRD, proto, or
controller relationships, or for Manager-to-Instance-Manager flows. Use both
only when both trigger sets apply; otherwise use only the skill matching its
trigger.
