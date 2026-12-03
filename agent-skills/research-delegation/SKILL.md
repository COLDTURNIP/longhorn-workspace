---
name: research-delegation
description: Use when delegating research to a child agent whose findings will be kept or built on, or when accepting such a report. Defines what each claim cites and the gate a report passes before it enters research/
---

# Delegating research

Use this when a child agent researches for you and its findings will be
kept, quoted, or built on. A finding enters the ticket's `research/` folder
only after it passes the gate below. Model choice does not change the gate.

## 1. Choose the citation kind per claim

Each research question is one of these, and so is each claim in the answer.
Name the kinds the brief expects; a mixed report uses several.

| Kind | Claims about | Citation |
| --- | --- | --- |
| `code` | how a repository behaves at a revision | ``[code: <owner>/<repo>@<commit>:<path>:<line>[-<line>] `<identifier>`]`` |
| `web` | documentation, specs, articles, release notes, project pages | `[web: <url> "<verbatim passage>"]` |
| `inference` | a conclusion drawn from other claims: a comparison, a recommendation, a trade-off | `[inference: <what it rests on>]` |

Examples:

```text
The router applies middleware to every route
[code: longhorn/longhorn-manager@175a9858:api/router.go:59 `r.Use`].
huma runs on a router the application already uses
[web: https://huma.rocks/features/bring-your-own-router/ "Bring your own router & middleware"].
huma is the cheaper migration for the /v1 API
[inference: from the router claim and the huma adapter claim above].
```

- `code` claims read at the freshly fetched upstream default branch unless
  the brief names another commit (`ticket/AGENTS.md`).
- `web` passages are copied, not paraphrased, and short enough to find on
  the page. Prefer primary sources: the project's own docs or repository.
- `inference` needs no source, but says what it rests on, so a reader can
  tell a conclusion from a fact. A causal claim ("X is off because Y") is a
  `web` claim only when the passage itself states the cause; otherwise it
  is an `inference`. A survey such as a framework comparison is
  mostly `web` facts and `inference` judgements.
- Keep each citation on one line; the checker reads line by line.
- Background the reader can find in any textbook needs no citation. Cite
  the claims a decision depends on.

Put in the brief: the question, the kinds expected, the scope to cover
(for an enumerable scope such as "every route", the list or how to derive
it), and the output path bound through the `output` parameter. Give that
path as an absolute path: a relative one is routed into the subagent
artifact directory, not the ticket folder.

## 2. Gate the result

1. Mechanical check:

   ```bash
   python3 -I scripts/verify-citations.py <report.md>...
   ```

   It resolves every `code` citation in the local checkout (`repo/<repo>`,
   or `--checkout <owner>/<repo>=<dir>`), confirms the commit, the file, the
   line, and that the identifier is on the cited lines; it lists every
   `web` citation for step 3. Exit 1 lists the failures.
2. Coverage: for an enumerable scope, compare the report's items with the
   list from the brief. A missing item is a failure.
3. Sample audit: `--sample <n>` prints `n` random citations drawn from the
   `code` ones that passed step 1 and the `web` ones. Hand the sampled
   claims, with their citations, to an independent child
   (`evidence-auditor`, launched with `async: true`: a foreground child
   has no `fetch_content`) that verifies each against the source: the code at
   the commit, or the page (`fetch_content` with `findText` on the
   passage). Use 5 claims, or 10% of a large report.

## 3. When the gate fails

- Retry once: the same brief plus the list of failed claims, to a fresh
  child. When the auditor's evidence already gives the correct text for
  each failed claim and the core findings passed, correct those lines
  yourself instead, and record the gate result and the corrected lines at
  the top of the report.
- If the retry fails too, stop and tell the user which claims do not hold
  and the evidence for each: the line that is actually there, the page that
  does not contain the passage, the items missing from the scope. Keep the
  report out of `research/`, or keep it marked as failed with that list.
