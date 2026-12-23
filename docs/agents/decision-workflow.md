# Decision workflow adapter

This file adapts the personal skill `skill://decision-packet` to the Longhorn
workspace. It holds mappings and pointers only. The skill gives the
procedure, and this file gives the Longhorn values. Paths are relative to the
workspace root. This applies also when the working directory is a repository
under `repo/` or `worktree/`.

## Project

- Project tag: `lh`.
- Project test of a judgment: "Is the judgment also true in a project that is
  not Longhorn?" Yes: the personal memory. No: the Longhorn memory.

## Longhorn memory

| Item | Path |
| --- | --- |
| Rules file | `docs/agents/decision-rules.md` |
| Index | `docs/decisions/INDEX.md` |
| Precedent folder | `docs/decisions/` |
| Memory repository | `docs/decisions/` |
| Precedent ID prefix | `LH` (`LH-001`, `LH-002`, ...) |

- `docs/decisions/` is a local jj repository with no remote. `.gitignore`
  keeps it out of the workspace repository.
- Form of the evidence link: the ticket decision entry in the
  `decisions.md` file of the ticket folder (`ticket/AGENTS.md`), written as
  `ticket/<folder>/decisions.md (<entry date>: <first words of the entry>)`.
  `skill://ticket-cleanup` keeps a ticket folder that a file in
  `docs/decisions/` names.
- The rules file is tracked and public. Each rule in it is general and
  paraphrased. It has no names, pseudonyms, corpus examples, counts, class
  keys, or other data that identifies a review, a person, or a session. A
  judgment that cannot meet these conditions stays a precedent.
- The rules file is not in the memory repository. For its commit and
  publish, see the workspace repository rule of the root `AGENTS.md`.

## Roadmap file

- Path: `docs/decisions/roadmap.md`, in the Longhorn memory repository.
- Language: English.
- One line for each known future design of the team:
  `- <title> [<area tag>...] <planned|in-progress> <public link> (updated <YYYY-MM-DD>)`.
  The link goes to a public issue or LEP.
