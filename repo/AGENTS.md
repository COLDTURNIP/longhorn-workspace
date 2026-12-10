# Repository Engineering Override

This file applies to all work under `repo/` and to every worktree set member under `worktree/<key>/`, and adds only Longhorn repository-specific constraints to the workspace rules.

## Engineering constraints

- Treat each repository's local `Makefile` and related configuration as the authoritative build, test, validation, and packaging interface. Host `go build` or `go test` may aid diagnosis, but they are not final verification.
- Keep changes to upstream-derived CSI sidecars and `livenessprobe` narrowly targeted. Avoid unrelated refactoring, formatting sweeps, or convention changes.
- Before changing shared libraries, API types, dependency versions, or lower-layer components, analyze affected downstream repositories and required module/version updates.

## Repository workflow

- For every `repo/*` or `worktree/*` commit message or commit operation, verify the required DCO signoff; never infer or fabricate signer identity.
- Create Git worktrees and jj workspaces only as worktree set members under `worktree/<key>/` through `skill://worktree-set`; keep `repo/*` free of them. Work in `repo/<name>` when `bash scripts/worktree.sh repos` reports the repository as unsupported (on a new branch or bookmark named after the key), or when the work is already in progress there. Run one ticket at a time in a `repo/<name>` checkout.
- Before starting, select and record the base: the upstream default branch, or an explicitly chosen stacked parent. Fetch upstream before relying on its state. In a shared `repo/<name>` checkout, fetch only the bookmarks the ticket needs: `jj git fetch --remote upstream --branch master`, `jj git fetch --remote origin --branch <key>`. A plain `jj git fetch` also imports the rewritten bookmarks of other tickets and rebases their workspaces.
- Keep history linear, without merge commits. Before the first push, fold the branch into one feature commit (plus its `build(deps): DO NOT MERGE` commits) unless the user says otherwise; after it, fixes are child commits until `skill://copilot-review` folds them.
- Push a feature branch or bookmark only to `origin`, naming the remote: `jj git push --remote origin --bookmark <key>`.
- Before each push, commit the work so `@` is empty, then run `bash scripts/pre-push-check.sh --repo <checkout>` (`--base <rev>` for a stacked parent). Push when every gate passes, or when the user has approved each failing item, such as a named upstream test change.
- Git over SSH can sign with a key that the user must approve at the computer. Give each fetch or push a timeout (`timeout 60`). On `agent refused operation`, `communication with agent failed`, or a timeout, stop and ask the user to approve; do not retry until they answer.
- Pin an unpublished sibling commit for a downstream repository by pushing it to `origin` on the bookmark `<key>-integration`, as `skill://longhorn-build-system` describes. That bookmark is exempt from the fold rule and may carry `DO NOT MERGE` commits; once pushed it only moves forward. `<key>` stays unpushed until its pull request and is folded as above: folding creates new commits and rewrites nothing published. The user has durably authorized pushing `<key>-integration` bookmarks to `origin`. Exception, security fixes (an embargoed advisory, a `GHSA` remote or branch, or a ticket marked as security): do not push; warn that the Go module proxy and checksum database cache a fetched commit publicly and permanently, and ask again.
- After each push to a pull request of ours, run `skill://copilot-review` (the team keeps Copilot review on until Copilot has no open issue).
- A CI job that fails for a transient outside cause (a package mirror, a registry, a network timeout): the user cannot re-run workflows in `longhorn/*`. With the user's yes for that pull request, give the head commit a new committer time without other change (`jj metaedit -r <change> --force-rewrite`), check that the tree is the same, run `scripts/pre-push-check.sh`, and push with `--force-with-lease`.
- Verify local state by read-only inspection, never with a temporary commit, a history reset, or a dry-run push.
- Build an image of a revision without touching the checkout: `bash scripts/build-image-from-rev.sh <checkout> <rev> <repo>/<name>:<tag>`.
- Read code at a revision without touching the checkout: `git -C repo/<name> show <rev>:<path>` and `git -C repo/<name> grep -n <pattern> <rev> -- <dir>`. A `repo/<name>` checkout can be parked on another ticket's commit, and a bookmark belongs to its repository, not to the workspace root. State the repository, the revision, and these two commands in every delegation brief that reads code. For a diagnostic host run on a revision, extract its tree into a new empty directory, not a worktree: `git -C repo/<name> archive <rev> | tar -x -C <dir>`.
- Before writing a new helper, search the Longhorn libraries for existing logic, as "Reuse before writing" in `docs/agents/review-standards.md` describes.
- Implement one ticket at a time with `implement`. `implement-spec` is unsupported until every repository builds from a worktree (longhorn/longhorn#14427).

## Review and pull request text

- Before `skill://code-review`, commit the work so the jj working copy `@` is empty: the skill diffs against `HEAD`, which is `@-` under jj. Its fixed point defaults to the recorded base, and the repository's own `AGENTS.md` is a standards source.
- `skill://code-review` on our changes: the Standards axis also applies `docs/agents/review-standards.md`.
- Reviewing an upstream pull request: use the review workflow and output format in that repository's `AGENTS.md`.
- Reviewing a `longhorn/spdk` change, ours or upstream: also apply `docs/agents/spdk-fork-review.md`.
- Design document (a LEP under `enhancements/` of `longhorn/longhorn`, or its draft): before each push, run `bash scripts/lep-check.sh <draft> <committed copy>` and a `reviewer` design-document review of the diff, including `docs/agents/writing-style.md`. Push when the check passes and every claim about current behavior is verified or the user has accepted it as unverified.
- Pull request body: start from the repository's PR template and write the draft to `ticket/<folder>/drafts/`. From `skill://pr`, take only the before/after evidence, placed in the template's testing section.
