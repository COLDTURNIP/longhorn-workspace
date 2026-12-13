---
name: ascii-scanner
description: >
  Use before committing changes in repo/, before finalizing a commit message or
  pull request title, after generating analysis reports in ticket/, and after
  multi-file refactoring, to catch non-ASCII text and invisible, BiDi, or
  control characters (Trojan Source) in the text that we write.
metadata:
  version: "2.1"
  impact: High (Policy Enforcement)
  tags: ["compliance", "validation", "lint", "ascii", "trojan-source"]
---

# ASCII scanner

`ascii-checker.sh` in this folder is a copy of longhorn/longhorn
`scripts/development/ascii-checker.sh` (longhorn/longhorn#14406) with one
change: relaxed-path rules are read per git repository, so it works on files in
any `repo/*` checkout from the workspace root. It needs bash and Python 3.7+.

The workspace policy is ASCII-only for the text that we write: our own files,
and the lines that a change adds to a repository. An upstream line keeps its
bytes. Run the checker in its default strict mode. Each finding prints
`file:line:col`, the Unicode name, and an ASCII replacement for common
characters. Run `bash agent-skills/ascii-scanner/ascii-checker.sh --help` for
all options.

## Run

From the workspace root, set the checker path once:

```bash
C=$PWD/agent-skills/ascii-scanner/ascii-checker.sh
```

1. A change in a repository: the lines it adds since the base, committed,
   uncommitted, and untracked alike, without vendored code. Use the branch the
   change targets in place of `upstream/master`:

   ```bash
   bash agent-skills/ascii-scanner/ascii-added-lines.sh --repo repo/<name> \
     --base "$(git -C repo/<name> merge-base upstream/master HEAD)"
   ```

   The wrapper does not report a line that the change leaves as it is. In an
   added line that rewrites a removed line of the same hunk, it does not
   report a character that the removed line has. It skips the relaxed list
   below, so a relaxed file is checked strictly.
   `scripts/pre-push-check.sh` runs it as the `ascii` gate, and its
   `upstream text` gate fails a change that only replaces the non-ASCII
   characters of an existing line.

2. Specific files, or every file below a directory, such as a `ticket/*` report
   folder or `.tmp/*` evidence:

   ```bash
   bash "$C" ticket/<folder>/analysis_report.md
   bash "$C" ticket/<folder>    # every file below it, .git skipped
   ```

3. A commit message, from a draft file or an existing revision:

   ```bash
   bash "$C" --commit-message <message-file>
   jj log -r <revision> --no-graph -T description | bash "$C" --commit-message -
   git log --format=%B%n upstream/master..HEAD | bash "$C" --commit-message -
   ```

4. A pull request title:

   ```bash
   printf '%s\n' '<title>' | bash "$C" --label "PR title" -
   ```

## Read the results

Exit status: 0 clean, 1 findings, 2 usage or I/O error.

- A finding marked "Trojan Source risk" is an invisible, BiDi, or control
  character. Delete it, and report where the text came from when it was copied
  from an issue, web page, or tool output.
- Fix every finding in a line that you added. Leave an upstream line as it is,
  also in a file that you touch; a line that you must change for the ticket
  keeps its non-ASCII characters.
- Files matching a repository's relaxed list (`.ascii-checker-relaxed-paths` or
  `scripts/development/ascii-checker-relaxed-paths.txt` at its root, such as
  `CHANGELOG/**` in repo/longhorn) accept non-ASCII text but still reject
  Trojan Source characters.
- `--commit-message` accepts non-ASCII contributor names in `Signed-off-by` and
  similar identity trailers.
- Binary files and symbolic links are skipped with a warning.

Done when every command exits 0, or each remaining finding is in an upstream
line and reported.

`ascii_scanner.sh` keeps the former `--execute <path>` interface for older
commands and delegates to `ascii-checker.sh`.
