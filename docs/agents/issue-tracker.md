# Issue tracker: Hybrid (upstream read-only, local write)

Longhorn issues and pull requests live upstream on GitHub, mainly in
`longhorn/longhorn` (issues) and `longhorn/<repository>` (code and PRs). Agents
READ them with `gh` but never mutate GitHub; see the workspace `AGENTS.md` hard
guardrails. Everything an agent produces (specs, implementation tickets, triage
state, comments) is written locally under `ticket/`.

## Reading upstream (read-only)

- **Read an issue**: `gh issue view <number> -R longhorn/longhorn --json number,title,body,labels,comments`.
- **List / search issues**: `gh issue list -R longhorn/longhorn --state open --search "..." --json number,title,labels`.
- **Read a PR**: `gh pr view <number> -R longhorn/<repository>`, `gh pr view <number> -R longhorn/<repository> --comments`, `gh pr diff <number> -R longhorn/<repository>`.
- **Blockers / sub-issues**: `gh issue view <number> -R longhorn/longhorn --json blockedBy,subIssues` (read-only).
- **What changed since**: `bash scripts/gh-activity.sh --status ticket/<folder>/STATUS.md` prints the comments, reviews, and state changes on the ticket's tracked issues and PRs since its last upstream check (`--since <time> <org>/<repo>#<n>...` without a STATUS.md). Run it when resuming a ticket and before building images or triggering Jenkins for it, then update the `Last upstream check:` line.

Always pass `-R longhorn/<repository>` explicitly. The workspace `origin` is
`COLDTURNIP/longhorn-workspace`, which is NOT the issue tracker.

Never run `gh issue create|comment|edit|close|reopen`,
`gh pr create|comment|edit|review|close|merge`, `gh label create|edit`, or any
mutating `gh api` call (`--method POST|PATCH|PUT|DELETE`). The exceptions
are the Copilot writes of `skill://copilot-pr-review` on our pull requests,
made through `agent-skills/copilot-pr-review/scripts/pr-copilot.sh`:
`request` after each push (it runs `gh pr edit <n> -R longhorn/<repository>
--add-reviewer @copilot`), and `reply` to and resolve a Copilot thread (see
`repo/AGENTS.md`). A create of a pull request, or an update of its title or
body, goes through `scripts/pr-sync.sh --apply` after the user's yes for that
pull request (`repo/AGENTS.md`).

## Local layout

Each upstream issue maps to one ticket folder,
`ticket/<org>-<id>-<description>/`, named per `skill://ticket-sanitizer`
(for example `ticket/lh-10105-dr_volume_faulted/`). `ticket/AGENTS.md` owns the
folder layout. The skills use these parts of it:

- **Current state**: `STATUS.md` in the ticket folder; `ticket/AGENTS.md` gives its format.
- **Spec**: `spec.md` in the ticket folder. When the design of the story
  lives in a LEP, the LEP is its single source: `spec.md` points to the LEP
  and holds only what the LEP lacks (testing decisions, the delta from the
  existing code, sequencing). `spec.md` starts with `## Shape`, which
  `skill://story-shape` writes before the design starts; the LEP and the
  tickets stay inside it.
- **Implementation issues**: one file per ticket at `issues/<NN>-<slug>.md`,
  numbered from `01`, never a single combined tickets file. A ticket that
  changes code has a `Shape:` line under `What to build`: the repositories
  and files that it changes, the number of new files (usually 0) and of new
  exported names (usually 0), and about how many lines of code and of tests
  change. The writer of the ticket sets it from the simplest change that
  gives the behavior; "Change shape" in `repo/AGENTS.md` gives how the
  implementation uses it.
- **Triage state**: a `Status:` line near the top of `description.md` (for the
  upstream issue itself) and of each `issues/<NN>-*.md` file. Values come from
  `triage-labels.md`. A file with `Status: needs-decision` also has a
  `Packet:` line for each packet that waits and one `Previous status:` line
  (`triage-labels.md`).
- **Background packets**: one file per packet, and each S1 notice, in
  `packets/` in the ticket folder, written by `skill://decision-packet`
  (`decision-workflow.md`).
- **Comments**: append to the bottom of the file under a `## Comments` heading.
- **Text meant for GitHub** (issue comments, review replies, new issue bodies):
  write it to `drafts/<NN>-<slug>.md` in the ticket folder and tell the user.
  The user posts it.
- **AI disclosure** (`longhorn/longhorn` CONTRIBUTING.md, "AI-Assisted
  Contributions"): a new issue body and a pull request body end with one
  line `AI assistance: <AI tool names> was used to <what it did>. I have
  reviewed, understood, and tested all of the changes.` For an issue, write
  `... I have reviewed and understood all of the content.` Name each AI
  tool that was used, as CONTRIBUTING.md requires
  (https://github.com/longhorn/longhorn/blob/master/CONTRIBUTING.md#ai-assisted-contributions),
  unless the user's own instructions set a different name. A comment or review
  reply draft needs no disclosure line, but the user must be able to
  explain it, so keep it short and give the evidence for each claim.

Work with no upstream issue (POC, internal effort): still use a
`ticket/<org>-<id>-<description>/` folder; ask the user for the org and id when
they are not obvious.

`ticket/*` is gitignored, so all of this stays local to the workspace.

## When a skill says "publish to the issue tracker"

Create the file in the matching ticket folder (create and normalize the folder
with `skill://ticket-sanitizer` if needed). Do not create a GitHub issue. If
the user wants it filed upstream, write the issue body to `drafts/` for them to
file.

## When a skill says "close" or "resolve" a ticket

Set `Status: done` in the ticket file. Nothing is closed on GitHub, and no pull
request is opened: the user creates and merges pull requests.

For `wontfix`, set `Status: wontfix` and record the reason in the ticket
folder's `description.md`. Keep no `.out-of-scope/` knowledge base: rejections
are decided on the upstream issue.

## Implementing tickets

Work one ticket at a time with `/implement`, on the branch `<key>` described in
`repo/AGENTS.md`. `/implement-spec` is unsupported here; `repo/AGENTS.md` gives
the reason.

## When a skill says "fetch the relevant ticket"

- `#<number>`, `longhorn/longhorn#<number>`, or a GitHub URL: read it upstream
  as in **Reading upstream**, then also read the local `ticket/*-<number>-*/`
  folder if one exists.
- A path: read the file at that path.

A bare `#<number>` means a `longhorn/longhorn` issue unless the user names
another repository.

## Pull requests as a triage surface

**PRs as a request surface: no.** _(Set to `yes` if this repo treats external PRs as feature requests; `/triage` reads this flag.)_

Even when `yes`, PR triage output is local: state goes in the ticket folder and
any PR comment goes to `drafts/`.

## Wayfinding operations

Used by `/wayfinder`. The **map** is a file with one **child** file per ticket,
inside a ticket folder.

- **Map**: `ticket/<folder>/map.md` (the Notes / Decisions-so-far / Fog body).
- **Child ticket**: `ticket/<folder>/issues/<NN>-<slug>.md`, numbered from `01`,
  with the question in the body. A `Type:` line records the ticket type
  (`research`/`prototype`/`grilling`/`task`); a `Status:` line records
  `claimed`/`resolved`.
- **Blocking**: a `Blocked by: NN, NN` line near the top. A ticket is unblocked
  when every file it lists is `resolved`.
- **Frontier**: scan `ticket/<folder>/issues/` for files that are open,
  unblocked, and unclaimed; first by number wins.
- **Claim**: set `Status: claimed` and save before any work.
- **Resolve**: append the answer under an `## Answer` heading, set
  `Status: resolved`, then append a context pointer (gist + link) to the map's
  Decisions-so-far in `map.md`.
- **Research**: write the findings to `ticket/<folder>/research/<name>.md` and
  point to that file from the ticket. Create no `research/<name>` branch and
  push nothing.
