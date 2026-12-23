# Triage Labels

The skills speak in terms of five canonical triage roles. This file maps those
roles to the strings used in this workspace's tracker. Because the write side
is local (see `issue-tracker.md`), these strings are recorded as `Status:` lines
in ticket files, not applied as GitHub labels.

| Label in mattpocock/skills | Label in our tracker | Meaning                                  |
| -------------------------- | -------------------- | ---------------------------------------- |
| `needs-triage`             | `needs-triage`       | Maintainer needs to evaluate this issue  |
| `needs-info`               | `needs-info`         | Waiting on reporter for more information |
| `ready-for-agent`          | `ready-for-agent`    | Fully specified, ready for an AFK agent  |
| `ready-for-human`          | `ready-for-human`    | Requires human implementation            |
| `wontfix`                  | `wontfix`            | Will not be actioned                     |
| -                          | `needs-decision`     | Waiting on a decision of the user        |

When a skill mentions a role (e.g. "apply the AFK-ready triage label"), write
the corresponding string from this table as the file's `Status:` value.

`needs-decision` is not a role of the skills. `skill://decision-packet` sets
it when it writes a background packet, with more lines after the `Status:`
line, in plain form with no Markdown emphasis:

```text
Status: needs-decision
Packet: <marker ID>
Previous status: <the Status value before needs-decision>
```

- One `Packet:` line for each packet that waits. The marker ID is the packet
  ID, with `#Qn` for a question of a grilling round. The packet file is in
  `packets/` in the ticket folder.
- The skill gives the procedure that writes and restores these lines;
  `docs/agents/decision-workflow.md` gives the Longhorn values.
