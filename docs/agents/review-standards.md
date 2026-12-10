# Review standards

The Standards axis of `skill://code-review` applies these rules to every
change under `repo/*` and `worktree/*`, in addition to the repository's own
documents. They are judgement calls, not lint rules.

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

## Reviewer intent

When a reviewer points at existing code, read the request as "use that
code", not only "move this code". Check the fix against this before the
reply: the diff must remove the duplicate, not relocate it.
