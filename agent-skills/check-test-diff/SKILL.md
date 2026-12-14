---
name: check-test-diff
description: >
  Use before completing or reviewing work under repo/* or worktree/* that touched test files,
  to list every upstream test file with changed or removed lines; also guards against deleted
  or heavily cut *_test.go files in the current diff.
metadata:
  version: "0.5"
  impact: High
  tags: ["tests", "diff", "guard", "qa"]
---

# Skill: check-test-diff

Two checks on test files. Neither runs tests.

## Upstream check: was an existing test case touched?

The workspace rule puts each test into the test file of the source file it tests, as a new
test function or as new rows of an existing table, and requires the user's explicit approval
to modify or delete an existing test case. An existing test case is one that is on the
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

A Go test file is compared declaration by declaration (`scripts/lib/test_case_diff.go`, needs
Go): a new declaration, a new or moved import, and a new row of a table literal are additions;
a line changed, removed, or added inside an existing declaration (a row, a runner, a helper, a
fixture), a removed declaration, and a removed or renamed import are changes, and the output
names each changed declaration. Comments are not compared. Other test files, and a Go file
whose declaration check did not run (the output says so), are judged by line counts.

- **Exit code 1**: an upstream test file has a change, or was deleted. Each listed file needs
  the user's explicit approval for the test cases it touches. Stop and ask; do not treat an
  earlier approval for another case as covering it.
- **Exit code 0**: no upstream test case changed. Files with only additions are listed for
  information. A new test function and a new row of a table are new cases, and they belong in
  these files. For a file judged by line counts, read the added hunks: lines added inside an
  existing row, a shared runner, or a fixture still need approval.
- **Exit code 2**: no upstream ref or merge base was found; pass `--base <ref>`.

## Diff check: was a test file deleted or cut?

```
bash agent-skills/check-test-diff/check_test_diff.sh [--repo repo/<repo-name>]
```

It reads the uncommitted diff against `HEAD` and exits 1 if a `*_test.go` file is deleted or has
more than 100 removed lines. Work that is already committed is not seen; use the upstream check
for that.
