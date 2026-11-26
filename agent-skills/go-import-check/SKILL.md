---
name: go-import-check
description: Use after adding or modifying Go files under repo/* and before declaring Go implementation complete. Checks changed non-vendor files against the workspace Longhorn import convention.
compatibility: Requires Python 3, Git, and repo/longhorn-manager/.github/scripts/check_go_imports.py.
metadata:
  version: "1.0"
---

# Go Import Check

Run the workspace import convention gate after modifying Go source in any `repo/*` repository.

## Usage

From the workspace root:

```sh
python3 agent-skills/go-import-check/scripts/check.py
```

To check selected repositories:

```sh
python3 agent-skills/go-import-check/scripts/check.py repo/longhorn-instance-manager repo/longhorn-manager
```

The script checks the Go files added or modified since the merge base with the upstream default branch: committed, uncommitted, and untracked alike. `--base <ref>` names another base. It excludes vendor, generated, and distribution paths. A checker failure blocks completion.

For each repository named on the command line it prints either the number of files checked or `no changed Go files since <base>`. Read that line: a count of 0 for a repository you changed means the base is wrong, not that the check passed.

`repo/longhorn-manager/.github/scripts/check_go_imports.py` is the executable source of truth. Do not infer ordering from examples when they disagree with the checker.
