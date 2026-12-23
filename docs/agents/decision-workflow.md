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

## Background packets and inbox

- Work item: a ticket of `ticket/AGENTS.md`, with its file
  `ticket/<folder>/issues/<NN>-<slug>.md`, or `ticket/<folder>/description.md`
  for the ticket folder itself.
- Status file: that file. Its `Status:`, `Packet:`, and `Previous status:`
  lines are in `docs/agents/triage-labels.md`.
- Packet path: `ticket/<folder>/packets/`. An S1 notice of the ticket goes
  into the same folder.
- Inbox scan paths, from the workspace root:
  `'ticket/*/description.md' 'ticket/*/issues/*.md' 'ticket/*/packets/'`.
- Report: a child that `skill://ticket-handoff` started sends the
  "needs decision" line with the `hc send` command of its brief.
- Packet files are workspace local: `.gitignore` keeps `ticket/*` out of
  the workspace repository.
- `skill://ticket-cleanup` keeps a ticket folder with decision work that
  waits: a status file with `needs-decision`, a packet file with no
  `## Decision` section, or an S1 notice.

## Evidence gate

Longhorn values for the evidence items of the skill.

| Tier | Label | Longhorn examples |
| --- | --- | --- |
| S1 | `severity/1` | Data corruption or data loss of a volume, a backup, or a snapshot; a failed upgrade, or an upgrade that cannot be recovered; a security problem. |
| S2 | `severity/2` | A volume that stays stuck (for example in attaching or detaching) with no workaround; a controller that sets a wrong state. |
| S3 | `severity/3` | The S2 problem, with a workaround, for example a documented manual step. |
| S4 | `severity/4` | Log text, UI text, or document wording. |

- When the description of a severity label in `longhorn/longhorn` and the
  tier of the skill disagree, use the higher tier.

| Likelihood | Label |
| --- | --- |
| always | `reproduce/always` |
| often | `reproduce/often` |
| rare | `reproduce/rare` |
| unknown | `reproduce/none` when an attempt did not reproduce the problem; else no label |

- E3 environment: the local test cluster (`skill://incus-test-cluster`), or
  a CI e2e job (`skill://jenkins-ops`).
- Pre-approved evidence actions, in addition to those of the skill: the
  operations of the local test cluster that `skill://incus-test-cluster`
  permits with no user consent, and the read-only wrappers of
  `skill://jenkins-ops`.
- Not pre-approved. An evidence cost request asks for them:
  - each operation that `skill://incus-test-cluster` gates on the user
    consent, for example a teardown, a new cluster, or a change of the
    cluster configuration file;
  - each Jenkins or other CI operation that `skill://jenkins-ops` gates on
    an explicit request of the user. A trigger, the monitoring, and the
    download of the results are separate requests, as that skill says;
  - a shared or paid resource, for example a shared cluster, a cloud
    machine, or a push to a shared registry.
- Time budget: the default of the skill (60 minutes of agent wall time).
- Cost numbers: the setup of the local test cluster takes about 7 minutes
  for a new cluster and about 2 minutes for an existing one
  (`skill://incus-test-cluster`). Add the time of the experiment to this.
  For a Jenkins job, give the estimate of the job in the request.

## Verification

- Local test cluster: one experiment child for each cluster uses
  `skill://incus-test-cluster`. The one-mutator rule of the skill applies.
- CI e2e job: no experiment child. Do each gated Jenkins operation with
  `skill://jenkins-ops`, only after the request of the user for that
  operation. Cite a result with the job alias, the build number, and a
  short summary of the result. Do not give private paths, addresses, or
  raw contents in the report.
- Report gate: the report uses the citation kinds of
  `skill://research-delegation`: a `code` citation for each fact about
  code, and an `inference` citation for each conclusion. The report passes
  the gate of that skill before a fact goes into a packet.
- The gate of that skill does not check a result of a run. Before you use a
  result of a run, compare it with the output or the log that the executor
  kept: the child, you, or, for a CI job, the private result of the
  wrapper.
