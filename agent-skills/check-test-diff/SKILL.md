---
name: check-test-diff
description: >
  Use before completing or reviewing work under repo/* or worktree/* that touched test files,
  to list every upstream test file with changed or removed lines; also guards against deleted
  or heavily cut *_test.go files in the current diff.
metadata:
  version: "0.3"
  impact: High
  tags: ["tests", "diff", "guard", "qa"]
---

# Skill: check-test-diff

Two checks on test files. Neither runs tests.

## Upstream check: was an existing test case touched?

The workspace rule allows new test files and new test cases, and requires the user's explicit
approval to modify or delete an existing test case. An existing test case is one that is on the
repository's upstream default branch. Test cases added on the current unpublished branch are
not existing ones.

```
bash agent-skills/check-test-diff/check_test_diff.sh --repo repo/<repo-name> --upstream
```

It compares the working tree, committed and uncommitted work alike, with the merge base of
`HEAD` and the upstream default branch (`--base <ref>` names another base), over `*_test.go`,
`test_*.py`, and `*_test.py` outside `vendor/`. The first output line names the upstream ref,
its commit, and the merge base. A fetch moves the ref, so check that commit against the base
the ticket expects.

- **Exit code 1**: an upstream test file has changed or removed lines, or was deleted. Each
  listed file needs the user's explicit approval for the test cases it touches. Stop and ask;
  do not treat an earlier approval for another case as covering it.
- **Exit code 0**: no upstream test file lost or changed lines. Files that only gained lines are
  listed for information: new cases are fine, but lines added inside an existing case or a
  shared fixture change existing cases too and still need approval. Read those hunks.
- **Exit code 2**: no upstream ref or merge base was found; pass `--base <ref>`.

## Diff check: was a test file deleted or cut?

```
bash agent-skills/check-test-diff/check_test_diff.sh [--repo repo/<repo-name>]
```

It reads the uncommitted diff against `HEAD` and exits 1 if a `*_test.go` file is deleted or has
more than 100 removed lines. Work that is already committed is not seen; use the upstream check
for that.
