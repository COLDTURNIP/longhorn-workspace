---
name: go-import-check
description: Use after adding or modifying Go files or go.mod under repo/* and before declaring Go implementation complete. Checks the imports of changed non-vendor files by the rule of each repository, and measures the weight of changed dependencies.
compatibility: Requires Python 3 and Git.
metadata:
  version: "2.0"
---

# Go Import Check

Run the import gate after modifying Go source in any `repo/*` repository.

## Usage

From the workspace root:

```sh
python3 agent-skills/go-import-check/scripts/check.py
```

To check selected repositories:

```sh
python3 agent-skills/go-import-check/scripts/check.py repo/longhorn-instance-manager repo/longhorn-manager
```

The script checks the Go files added or modified since the merge base with the upstream default branch: committed, uncommitted, and untracked alike. `--base <ref>` names another base. It excludes vendor, generated, and distribution paths. A failure blocks completion; a line that starts with `note:` does not.

For each repository named on the command line it prints either the number of files checked or `no changed Go files since <base>`. Read that line: a count of 0 for a repository you changed means the base is wrong, not that the check passed.

## Which rule applies

- A repository with `.github/scripts/check_go_imports.py` (`longhorn-manager`, `cli`) enforces one import order in CI. Its checker runs on each changed file and is the source of truth: do not infer the order from examples that disagree with it, and fix an existing block that it rejects in the same change.
- Every other repository has no checker; where it has an `AGENTS.md`, that file says to follow the grouping of the file you edit. There the gate fails when an import that the base version of a file has moves or changes its group. Add only the new import lines, each in the group where the file keeps imports of that kind.
- Notes name a new import in a group of imports of another origin and, for a new file, its differences from the `longhorn-manager` order. Judge a note by the repository's `AGENTS.md`, when it has one (`git -C repo/<name> show upstream/<default branch>:AGENTS.md`), and by the files beside the new one.

## Dependency weight

When `go.mod` changed, measure what the change costs before committing it:

```sh
bash scripts/go-dep-weight.sh repo/<name> <upstream base commit>
```

It compares the base with the working copy: linked packages, static stripped
binary size, vendored files and lines, and new direct requirements. Builds
take minutes on a cold cache; `--no-build` skips them for a quick look, but
the commit needs the full run.

Put the table in the body of the commit that changes `go.mod`, with one
sentence on why the change needs that weight. The reviewer judges whether a
lighter way exists, such as a smaller package of the same module or own code.
