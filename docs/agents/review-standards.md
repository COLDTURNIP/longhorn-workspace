# Review standards

The Standards axis of `skill://code-review` applies these rules to every
change under `repo/*` and `worktree/*`, together with the repository's own
`AGENTS.md` when it has one. Read that file at the upstream default branch
(`git -C repo/<name> show upstream/<default branch>:AGENTS.md`): a bookmark
can stand on a base that is older than the file. The rules here are
judgement calls; `scripts/pre-push-check.sh` holds the mechanical checks.

Apply each section to every hunk of the feature commits (`<base>..<head>`,
without the `build(deps): DO NOT MERGE` commits and `vendor/`). Report one
finding per line, with no word limit. For each section, say what you
checked, so that an empty result is a statement and not a skip.

## Reuse before writing

A new helper that repeats logic which already exists in a Longhorn library is
a finding. For each new function that selects, parses, or validates network
addresses, IP families, paths, devices, settings, or retries, search the
libraries that the repository already imports (`go.mod`), first
`longhorn/go-common-libs` and `longhorn/types`, then the sibling repository
that owns the domain:

```sh
git -C repo/go-common-libs grep -n -i '<key word>' upstream/main -- '*.go' ':!*_test.go' ':!vendor'
```

Report the existing function (exported or not) and what differs. The fix
calls the existing code. If the existing code is not exported, the fix
exports or extracts it in the library (a separate pull request) and calls
it; a moved or adapted copy is not reuse. A real difference in behavior is
stated in the finding, so the user decides whether the shared code changes
or the difference stays.

The same holds inside one repository: a new type that copies the fields of
an existing type, and a new function that an existing function of the
package or of an imported library already is, are findings.

New logic goes where the repository already puts logic of the same kind,
and a new retry uses the retry pattern that the repository already uses.
Structured data (JSON, YAML, a command output with a defined format) is read
with a parser; string operations that parse structured data are a finding.
A new line uses the form that upstream already uses for the same thing when
both give the same result (a listen address `:<port>`, a `string` setting
value); a conversion to another type and back is a finding.

## Smallest diff

The diff holds only what the ticket needs. Compare each changed upstream
line with its base version (`git -C repo/<name> show <base>:<path>`). A line
that differs only in characters (a dash, an arrow, a multiplication sign),
spacing, blank lines, alignment, lock or error-handling style, or the
wording of a comment is a finding, and the fix restores the upstream bytes.
A struct or a literal that gets a new field keeps its blank lines and its
field groups. Every changed Go file that is not generated passes the
longhorn-manager import checker (hard guardrail in the root `AGENTS.md`);
this may move existing imports in that file, and it wins over a repository `AGENTS.md` that says to
follow the grouping of the file (`skill://go-import-check`).
A new statement goes next to the code that it relates to: it does not
split an existing read from its use (for example a lock, a client read, and
the call that uses them). A new parameter or struct field goes next to the
existing parameters or fields with the same role, not between unrelated
ones.

## Introduced or upstream

Before a finding says that the change causes a behavior, compare with the
base revision (`git -C repo/<name> show <base>:<path>`). Label the finding
`introduced`, `upstream behavior that the change exposes`, or `upstream
behavior, not related`. A P0 is only for the first two labels.

## Earned surface

For each added hunk, answer: what fails in production when it is deleted?
Name one of: a production caller (`git grep`), a reachable state of
"Runtime cases", or the sentence of the ticket, the spec, or the LEP that
asks for this code (a LEP failure-mode row that it lists as a documented
limit asks for no code). A test that goes red is not an answer: a test
proves code, it does not earn it. A hunk with no answer is a finding, and
the fix deletes it, with its tests. Upstream lines follow "Smallest diff".
The cases below are the usual ones.

Each new exported function, constructor variant, parameter, struct field,
option type, check, and test hook has a user. Find the user with `git grep`
in the repository and in the sibling repositories that vendor it.

- Nothing reads it, or only a test reads it: finding, remove it.
- A degree of freedom that no input uses: a parameter that every caller
  gives the same value. Finding, remove it. Count the callers with
  `git grep` in the repository and in the sibling repositories that vendor
  it.
- `FooWithX` next to `Foo`: when no other repository calls `Foo`, the
  finding is "add the parameter to `Foo`". When another repository calls
  `Foo`, `Foo` stays as a wrapper and gets a `Deprecated:` paragraph.
- A function with one caller that only passes its arguments on: finding,
  fold it into the caller. A helper with one caller that holds real logic
  and names one concept stays.
- The same logic in two or more places: finding, extract it into one
  function.
- New code uses the direct form: less nesting, and cases of the same kind
  in one group, in one form. A helper for one case of a switch whose other
  cases are inline is a finding. Upstream lines stay as "Smallest diff"
  says. A finding that proposes a shorter form states the inputs for which
  the two forms give the same result.
- A check for a state that another check already prevents: finding; name
  that check.
- A value that one path computes two times: finding, compute it one time
  and pass it down.
- An existing exported function keeps its results and its errors. A change
  of either is a finding unless the ticket asks for it; new behavior goes
  into a new function.

## Trust boundary

A trust boundary is where a value enters from outside the code of the
change: a user, the API server through a webhook, a setting, a file, a
remote process, another repository. Validate a value one time, at its
boundary.

- A value that only this code writes, and reads back unchanged (an
  argument that the manager writes into a pod spec, a status field that
  one controller sets), is trusted. A parser, a check, or an error path for
  a malformed form of it is a finding: name the writer and the code that
  keeps the value unchanged.
- A state that an invariant prevents (an immutable field, an input that a
  validator rejects, a single writer) is unreachable. A guard, a log, or a
  test for it is a finding: name the invariant.
- A rule has one owner, the package that validates or computes it. The
  tests of the rule are in that package. Callers in other packages trust
  the result and do not test the rule again.
- When an upstream helper or field already gives the value (`git grep` in
  the repository), new code uses it; a second reader of the same value is a
  finding.
- An input is normalized (trimmed, lower-cased) one time, at its entry,
  for example in the webhook mutator. A reader that normalizes it again is
  a finding.

## Tests

For each function whose behavior changes, the diff adds new rows to its
test table for the new behavior. An existing row changes only as the hard
guardrail in the root `AGENTS.md` allows.

For each new test, write the claim that it proves: "when <production
function> does <wrong thing>, this test fails". A test with no such claim
is a finding. Then check:

- File: a test of `foo.go` is in `foo_test.go`, as a new function or as new
  rows of an existing table. A test file with the name of a feature is a
  finding.
- Style: the framework and the helpers of the surrounding test file
  (`testing` or the `check.v1` suite).
- Name: `Test<FunctionUnderTest>`. A suffix names one aspect of that
  function.
- Table: the cases of one function are rows of one table with `name`, the
  inputs, and `want...` / `wantErr` fields. Each row states its input and
  its expected result. Loops that generate the cases are a finding. Each
  row is a degree of freedom of the table: it takes a branch, or a side of
  a boundary (a version check, a limit), that no other row takes. At a
  boundary, keep one row for each choice of a user-facing value (each value
  of a setting) on each side, to show that each choice passes it. Away
  from a boundary, a row that only swaps an input on which the code does
  not branch is a finding. Two cases with the same setup are one case that
  checks all the results.
- Setup: each value of the setup changes the result of a row. A value
  whose removal leaves every row with the same result (a constant that the
  code only compares with another empty value) is a finding.
- Seam: the test calls the production function that passes the value on. A
  test that replaces that function with test code, or that calls a
  constructor when a server method or a command wires the value, is a
  finding.
- One owner: a case that checks the behavior of another package (its
  parser, its validator) belongs to that package. A case that another test
  already proves is a finding: search the tests of the package at the base
  for the function under test (`git grep -n '<function>' <base> --
  '*_test.go'`). A new test of a function that the change only calls, and
  does not change, is a finding.
- A test of a constant, of a version number, of a type conversion, or of a
  field that only tests read is a finding.

## Words

- Doc comment: one or two plain sentences on what the function does for its
  caller; "Foo is Bar with X" when it extends Bar. A comment that tells the
  history of the change ("keeps", "preserves", "unchanged", "existing
  callers") or defends the design is a finding.
- A comment that says who uses a thing names the real users.
- Error text names what failed and the input. Two different failures have
  two different texts.
- A decision that an operator must find in a support bundle (which address,
  which mode, which fallback) is logged one time, where the code makes it.
  A log field that repeats what the pod arguments or a status field already
  show is a finding.
- A guard that skips a destructive action (a delete, a cleanup, a
  remove) logs one warning where it skips, with the object and the reason,
  when no caller logs the result. A guard on a path that runs in each
  monitor cycle, such as a list filter, gets no log.
- The log level fits the event: compare it with the level that the
  repository uses for an event of the same kind. The log fields identify the
  object (for example the name of the volume and of the node).
- A condition that is not obvious, and a known limit, get a one-line comment
  that says why.
- A new name is clearly different from the nearest existing name, and
  each of its words is true of the code: the source that it names
  (`FromSetting`) is the source that the function reads, the kind of value
  (`DataEngineIP`) is the kind that it returns, and the object
  (`DataEngine`) covers each object that uses it. A function that does
  work that its name does not say is a finding: split it. A setting name
  says what the user selects; a word that hides a strict behavior
  ("preferred") is a finding. When the change renames a user-facing name,
  each identifier that the change adds uses the new word:
  `git diff <base>..<head> -- . ':!vendor' | grep '^+' | grep -i '<old word>'`.
- A sentence in the commit message or in the pull request body that says
  what the code does is a claim. Check each claim against the diff; a false
  claim is a finding.
- Posted text (a commit message, a pull request title or body, a reply
  draft) has no tool references (`skill://`), no workspace paths (`repo/`,
  `worktree/`, `ticket/`), and no draft headers.
- Each commit carries the AI attribution trailers (`Co-authored-by` or
  `Assisted-by`, one for each AI tool) directly before `Signed-off-by`,
  and the pull request body ends with the
  `AI assistance: <AI tool names> was used to ...` line (`longhorn/longhorn`
  CONTRIBUTING.md, "AI-Assisted Contributions"). A test result in the
  body comes from a run that was recorded; the claim of an agent that the
  change works is not a test result.

## Error paths

- Each error is returned, logged, or handled. An error that is lost,
  overwritten before its check, or shadowed so that a check reads another
  error is a finding.
- A wrap adds context to the inner error. A wrap that only repeats the
  inner error is a finding.
- Return an error or use a fallback. An assert or a panic where one of the
  two is possible is a finding.
- A value that can be nil, empty, or absent on this path (a pointer, a map
  entry, a list, an optional field) has a guard before each use that cannot
  handle that value. Name the input that brings that value. A guard for a
  value that cannot reach this path is a finding ("Trust boundary").
- An error of one sub-step stops only that sub-step. An error that stops a
  whole sync (for example a refresh that also updates the size and the
  rebuild status) for one sub-step is a finding.

## Runtime cases

- For each new path, list the states that it can meet: an unknown state, a
  failure after a partial update, a concurrent operation, and a zero match.
  Each state is handled, or a named precondition prevents it ("Trust
  boundary": a state that an invariant prevents gets no code). Cite the code
  that enforces the precondition on this path; a precondition that this
  path does not enforce is a finding.
- A finding about a race (a writer that runs between two steps of the
  change) names the window as a class: the two steps, and every object and
  every point in time that a writer can reach in it, for example each file
  of a chain, before the open, during the open, and before the baseline.
  Report the whole class in one finding, so that the fix closes all of it
  in one round. A finding that names one object of a wider window is
  incomplete.

## User-facing documentation

Apply this section to each changed text that a user reads (a doc page, a
chart README, a setting description, a release note) and to each change of
user-facing behavior.

- Say what the user sees, the prerequisites, each disruptive step (for
  example a detach, a restart, or a downtime), and the scope of the change.
- A change of user-facing behavior gets an important note in the user
  documentation.
- A setting description gives the main points: what it selects, the
  values, and the disruptive steps. The details go to the documentation.

## Companion updates

For each changed setting, chart value, CRD, or doc page, list each
companion and check it: the other versions of the doc page, the chart and
its README, the settings reference, the examples, and the sibling
repository that has a copy or a user of the change. A companion that needs
the change and does not get it is a finding.

## Design scope

The Spec axis and a design-document review apply this section.

- Each new mechanism in the diff (an API or CRD field, a flag, a setting, a
  validation, a state, a compatibility path) points to the sentence of the
  LEP, the spec, or the ticket that asks for it. A mechanism without that
  sentence is a finding "beyond the design", also when it works.
- For each mechanism in a design document, name the simplest alternative
  and the existing Longhorn behavior of the same kind (for example, how
  another setting of the same category takes effect). A mechanism with no
  stated reason to differ from them is a finding.
- For each new mechanism in the diff, also name the simplest alternative:
  for example an existing data source, a simple ignore, a reversal at
  teardown, or another pull request.
- The text of an accepted design document stays. A change after the
  acceptance goes into a new dated update section.

## Subtraction

The Subtraction axis of `skill://code-review` runs as a third `reviewer`
agent, beside the Standards axis and the Spec axis. It answers one
question: what can go, with no change of behavior? It reads the whole diff
of the pull request (`<base>..<head>`), not only the last change, and
applies "Earned surface", "Trust boundary", and the "One owner" rule of
"Tests" to each hunk. A rule that a maintainer review teaches goes into the
section of this file that it belongs to, with the pull request as its
source in the commit message.

Its report has a section `Removal candidates`, one line each: the hunk or
the test, what replaces it (an upstream helper, a field, one test of the
owner package, nothing), and the proof that behavior stays:

- for code: the production caller or the invariant that makes it
  unnecessary;
- for a test: the test that proves the same claim (its name and row), or
  the invariant that makes the claim unreachable.

An empty section says what the axis checked.

### Two phases

- **Ticket phase** (each review of a ticket): the removal candidates of
  tests are notes. They do not stop a push. A test that `skill://tdd` wrote
  as a scaffold for a step can stay until the consolidation.
- **Consolidation** (one time for each pull request, before the first
  request for a human review): every removal candidate is a finding. Apply
  them in one child commit: remove the duplicate tests, merge the cases of
  one function into one table, and remove the code that has no production
  answer. Then make each removed test's production lines wrong one at a
  time, for a sample of at least one line per removed test, and record that
  a remaining test goes red. Record the result in the ticket `## Comments`,
  with the line counts in the form of the Trim line ("Change shape" in
  `repo/AGENTS.md`): `Consolidation <repository> tree <first 8 digits of the
  tree id>: <before> -> <after> changed lines, <result>`. Also check that
  each ticket of the pull request has its Trim line.
- **Under human review**: before each push to a pull request that a human
  reviews, also a push that only applies suggestions, run the Subtraction
  axis on the full diff (`<base>..<head>`). Its removal candidates are
  findings, as in the consolidation. A pull request that was in human
  review before its consolidation gets the consolidation at the next push.
