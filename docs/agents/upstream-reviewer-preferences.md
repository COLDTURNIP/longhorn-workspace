# Upstream reviewer preferences

What Longhorn maintainers ask for in review, learned from their review
rounds. The Subtraction axis (`docs/agents/review-standards.md`) reads this
file. Add a line when a maintainer review shows a new pattern; give the
pull request as the source.

Source: longhorn/longhorn-manager#5184, review round of derekbit and
c3y1huang, 2026-12-22/23 (126 threads; the fix removed about 40 percent of
the changed lines).

## Code

- Reuse the helper that the package already has (`getContainerArgValue`
  for a container argument), and the status field that a controller already
  sets (`InstanceManager.status.ipFamily`), before a new reader of the same
  value.
- Trust a value that the manager itself writes. A parser that rejects
  malformed forms of it, a duplicate check, or a wrapper that validates
  again is removed.
- Keep the type that the callers already use (a `string` setting value)
  when a conversion to another type and back adds nothing.
- A helper with one caller is inlined; a function that only passes its
  arguments on goes.
- Keep the upstream form when the new form gives the same result (a
  listen address `:<port>` gives one dual-stack socket).
- An early check that duplicates the check of the request builder goes,
  when its only gain is to skip one ignored cleanup call.
- An error that stops a whole sync for one sub-step (a refresh that also
  updates size and rebuild status) is a finding.
- Normalize an input one time at its entry (the setting mutator), not in
  each reader.

## Tests

- One rule, one test, in the package that owns the rule. The same padded
  value or the same broken argument in several test files is removed.
- A test of a cast, of a constant, or of a helper that the manifest tests
  already cover goes.
- Cases that share a setup merge into one case that checks all results.
- A test name says what it covers (`TestValidateDataPlaneIPFamilyChange`,
  not a name of the whole function when it covers one setting).

## Text

- A setting description keeps the main points and leaves the details to
  the documentation.
- A log line does not repeat what the pod arguments or the status already
  show.
- A name says what the user selects ("data plane IP family"), not a word
  such as "preferred" that hides the strict behavior.
