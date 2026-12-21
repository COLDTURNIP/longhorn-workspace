# Commits for the review loop

`<checkout>` is the top directory of the pull request checkout, `<branch>`
its branch (jj: bookmark), `<remote>` the remote that holds it, and `<base>`
the commit below the first feature commit: the upstream base, or the last
commit that must stay separate (for example a dependency pin that the project
keeps apart).

Use Jujutsu when `jj root`, run in the checkout, prints `<checkout>` itself.
`jj root` also finds a jj repository in a parent directory: when it prints
another directory or fails, use git.

Fixes during review are child commits: the reviewer sees what changed since
the last review, and no force-push is needed. Only the fold rewrites the
branch. Run the project's gates before each push, the fold push included.

## Jujutsu

- Child commit for a fix:
  `jj new <branch>`, edit, `jj describe -m "<message>"`,
  `jj bookmark move <branch> --to @`, then `jj new` to keep `@` empty.
- Push: `jj git push --remote <remote> --bookmark <branch>`.
- Fold into one commit with the same tree:
  1. `jj new <base>`, `jj restore --from <branch>`,
     `jj describe -m "<message for the whole change>"`.
  2. `jj diff --from <branch> --to @ --stat` must print no change.
  3. `jj bookmark move <branch> --to @ --allow-backwards`, then `jj new`, so
     that `@` is empty and git `HEAD` is the folded commit.
  4. Run the gates, then push as above. `jj git push` refuses when the remote
     moved since the last fetch, as `--force-with-lease` does.

## git

- Child commit for a fix: `git switch <branch>`, edit, stage the changed
  source and test files by name (`git add <files>`), check
  `git diff --cached --stat`, then `git commit`. Do not use `--amend`.
- Push: `git push <remote> <branch>`.
- Fold into one commit with the same tree:
  1. `git switch <branch>`. `git status --porcelain` must print nothing, and
     `git rev-parse HEAD` must equal the head that Copilot reviewed
     (`gh pr view <number> -R <owner/name> --json headRefOid`).
  2. `old=$(git rev-parse HEAD)`, `git reset --soft <base>`,
     `git commit -m "<message for the whole change>"`.
  3. `git rev-parse "$old^{tree}" "HEAD^{tree}"` must print the same id twice.
  4. Run the gates, then
     `git push --force-with-lease=<branch>:"$old" <remote> <branch>`.

## Rebase or fold onto a new base: compare the feature diffs

A rebase, or a fold that also moves the base, cannot keep the tree. Check
that the feature change stays the same instead. `<old-base>..<old-head>` and
`<new-base>..<new-head>` are the feature commits before and after; leave out
the paths that may change on purpose (for example a dependency pin):

```sh
x=(-- . ':!vendor' ':!go.mod' ':!go.sum')
diff <(git diff <old-base> <old-head> "${x[@]}" | grep -Ev '^(index|@@)') \
     <(git diff <new-base> <new-head> "${x[@]}" | grep -Ev '^(index|@@)')
```

No output means the same change. Every remaining hunk is a planned fix or a
conflict resolution: name each one in the report. For the excluded paths,
show `git diff <old-head> <new-head> -- <path>` and explain it.
