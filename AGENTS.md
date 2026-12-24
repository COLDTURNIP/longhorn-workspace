# Longhorn Workspace Router

## Scope and precedence

- This file applies to the entire workspace. Follow the actual harness hierarchy: higher-priority instructions govern lower-priority ones, and the user's task overrides ordinary skill guidance only within higher-priority constraints. A more specific `AGENTS.md` governs its subtree; this file governs otherwise.
- For any engineering, build, dependency, or other `repo/*` or `worktree/*` work, read `repo/AGENTS.md` before acting.
- For `ticket/*`, support-bundle, or failure-analysis work without a runnable reproduction, read `ticket/AGENTS.md` before acting; that work ends in analysis. Use `skill://diagnosing-bugs` only for a bug you can reproduce in `repo/*` or `worktree/*`.
- The hard guardrails below override every skill. Within them, skills decide process and artifact format, and `docs/agents/*.md` adapts the skills to this workspace.
- In local reports and handoffs, refer to files with workspace-relative paths, such as `repo/longhorn-manager/controller/...`.

## Bounded autonomy

Complete authorized work within the task's path and command allowlists, preserving safeguards. A delegation prompt states both allowlists for its worker; materially expanded scope returns to the parent for authorization. If blocked, cite the exact blocking rule and finish all reachable work; do not invent a skill approval.

## Hard guardrails

- Write ASCII only: every file, log, commit message, and pull request title that we create, and every line that a change adds under `repo/*` or `worktree/*`. An upstream line keeps its non-ASCII characters, also when the ticket changes that line; restore a line that a change converted. Use `skill://ascii-scanner` before committing `repo/*` or `worktree/*` changes or finalizing a commit message or pull request title, after generating `ticket/*` analysis reports, and after multi-file refactors. Its checker also rejects invisible and BiDi characters (Trojan Source).
- YAML files changed: before completion, run `bash scripts/yaml-duplicate-key-check.sh <yaml-file> [yaml-file...]` on every changed YAML file (`--base <rev>` reports only duplicates the file lacks at `<rev>`; `--dry-run` only previews checks).
- Go files changed: before completion, every changed Go file under `repo/*` or `worktree/*` that is not generated (`// Code generated ... DO NOT EDIT.`) passes the longhorn-manager import checker, as `skill://go-import-check` runs it. This rule wins over an upstream `AGENTS.md` that says to follow the grouping of the file.
- Put each test into the test file of the source file it tests (`foo_test.go` for `foo.go`), as a new test function or as new rows of an existing table. Modify or delete an existing test case, one that is on the repository's upstream default branch, only when the user explicitly requests that specific test case; a change of an existing row, a shared runner, or a fixture counts. Before completion, run `skill://check-test-diff` with `--upstream` on each changed repository.
- Never force-push without explicit user approval for the exact branch; when approved, use only `--force-with-lease`. Standing approval: the fold of `skill://copilot-pr-review` step 5 into one feature commit (plus its `DO NOT MERGE` commits) with a tree equal to the old head.
- Ask the user before each create or update of a pull request or an issue (body, title, labels, reviewers, draft state), and act only on a yes for that item; a Copilot review request after a push follows `skill://copilot-pr-review` instead. Never merge a pull request: the team merges by hand.
- For GitHub comments, reviews, and review threads, provide draft text for the user to post. Never post, reply, edit, delete, resolve, or otherwise mutate them. Exception: reply to and resolve Copilot review threads with `agent-skills/copilot-pr-review/scripts/pr-copilot.sh`, as `skill://copilot-pr-review` describes.
- Treat published commits as immutable. Create child changes from clean published parents; never amend, squash, rebase, abandon, or otherwise rewrite them without explicit user approval for that exact history rewrite. The `skill://copilot-pr-review` fold above is approved.
- Workspace repository (this checkout, `origin` main): commit a finished change of its tracked files (`AGENTS.md` files, `agent-skills/`, `agents/`, `scripts/`, `docs/agents/`) and push it on your own: `bash scripts/workspace-publish-check.sh --base origin/main @-` must pass first. Keep local context out of tracked files and commit messages: tickets, other `docs/`, `GLOSSARY.md`, personal paths, hosts, and addresses stay local (`.gitignore`).
- Treat `agent-skills/`, `agents/`, and `scripts/` as authoritative project sources. Treat `.claude/skills/`, `.agents/skills/`, and `.pi/agents/` as installed or generated caches; never edit them as the source of a policy, skill, or agent change. Install a changed agent with `cp agents/<name>.md .pi/agents/`.
- In public documentation, issues, pull request text, and design proposals, name repositories as `longhorn/<repository>` and use public GitHub links. Never expose workspace-local paths such as `repo/longhorn-manager/...` in externally consumed content.
- If `skill://<name>` is unavailable and `agent-skills/<name>/SKILL.md` exists, read that project-owned source entrypoint for the current task and report `npx skills add ./agent-skills --skill <name>`. For missing `jj-vcs`, use `~/dev/rfns/agent-skills/skills/jj-vcs/SKILL.md` when present and report `npx skills add ~/dev/rfns/agent-skills --skill jj-vcs --global --agent pi`. Do not substitute an unrelated skill when its required source is unavailable.

## AI tool record

- When the user's own instructions give a procedure to record AI tool use for a story (for example a personal skill), follow it when a session starts work on a story, also before its ticket folder exists. If they give no procedure, do nothing here.
- Commit trailers for AI tools follow `skill://commit-message`.

## Writing

- English prose for human readers: write in ASD-STE100 Simplified Technical English, as `docs/agents/writing-style.md` adapts it. This covers LEPs, commit messages, pull request bodies, `repo/*` and website docs, `ticket/*` reports, and GitHub drafts.

## Conditional skills

- Actual VCS work in a repository using Jujutsu: read `skill://jj-vcs`.

## Agent skills

### Issue tracker

Hybrid: read upstream `longhorn/*` GitHub issues with `gh` (read-only); write specs, tickets, and triage state locally under `ticket/<org>-<id>-<desc>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five roles, recorded as `Status:` lines in local ticket files. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: root `GLOSSARY.md` plus `docs/adr/`, created lazily. See `docs/agents/domain.md`.

### Decision workflow

Adapter of `skill://decision-packet` for this workspace (project tag, Longhorn decision memory, roadmap file): `docs/agents/decision-workflow.md`.
