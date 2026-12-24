---
name: go-import-check
description: Use after adding or modifying Go files or go.mod under repo/* and before declaring Go implementation complete. Checks the imports of changed non-vendor, non-generated files with the longhorn-manager import checker, and measures the weight of changed dependencies.
compatibility: Requires Python 3 and Git.
metadata:
  version: "3.2"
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

The script checks the Go files added or modified since the merge base with the upstream default branch: committed, uncommitted, and untracked alike. `--base <ref>` names another base. It skips vendor paths, as the CI workflow does. It also skips generated files: a file with a line that matches `^// Code generated .* DO NOT EDIT\.$` before the package clause (the Go convention, https://go.dev/s/generatedcode), such as `*.pb.go` from protoc. The line `<repo>: skipped N generated Go file(s)` names them. Fix the imports of a generated file in its generator, not in the file. A failure blocks completion.

To check a revision that is not the working copy, such as a commit under review, add `--head <rev>`:

```sh
python3 agent-skills/go-import-check/scripts/check.py --base <base> --head <rev> repo/<name>
```

It checks the files that `<base>..<rev>` adds or modifies, with their content at `<rev>` (read with `git show` into a temporary directory, with the `go.mod` of `<rev>`). It does not read or change the working tree, so the checkout can stay parked on another change. A repository that has its own checker at `<rev>` runs that copy.

For each repository named on the command line it prints either the number of files checked or `no changed Go files since <base>` (`in <base>..<rev>` with `--head`). Read that line: a count of 0 for a repository you changed means the base is wrong, not that the check passed.

## The rule

Every changed Go file that is not generated passes the longhorn-manager import checker (hard guardrail in the root `AGENTS.md`); this may move existing imports in that file, and it wins over a repository `AGENTS.md` that says to follow the grouping of the file.

- The checker is `.github/scripts/check_go_imports.py` of `longhorn/longhorn-manager`, the written form of https://github.com/longhorn/longhorn/wiki/coding-convention#organize-package-imports. It reads the module path from the `go.mod` of the repository.
- A repository that has its own copy (`longhorn-manager`, `cli`) runs that copy, as its CI does. Every other repository runs the copy on `upstream/master`, the default branch of `repo/longhorn-manager`; the line `Checking <repo>: ...` names the revision. The gate does not use `upstream/HEAD`: a stale symref can point at an old checker. When `upstream/master` does not exist, the gate stops with status 2: fetch `upstream` in `repo/longhorn-manager`.
- To fix a failure, move the imports of the file into the order that the checker prints. Each group holds one category, and a blank line separates groups.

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
