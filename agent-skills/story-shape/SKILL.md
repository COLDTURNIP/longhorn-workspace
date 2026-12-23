---
name: story-shape
description: Use before the design of a story starts, before you write its LEP, its spec, or its first implementation ticket, and when the user asks to start the design of an upstream issue. Finds the parts of the user's shape that are missing, vague, or a blind spot, and gets a simple shape that the user accepts.
---

# Story shape

A story shape is the smallest form of the change that the user accepts,
written before the design. An upstream issue often states only a goal
("support X"). Without a shape, the agent chooses the scope, and the goal
becomes a design with many mechanisms that reviewers then remove. The
design (LEP, spec) and the tickets stay inside the shape.

## Fields

| Field | Content |
| --- | --- |
| Outcome | One sentence: what a user can do after the change that the user cannot do now. |
| Smallest version | The least change that gives the outcome, and what it leaves out. |
| Non-goals | The behaviors that the story does not add or change. |
| Scenarios | Each case that the story handles, with its source (the issue, a user report, a human reviewer, a bot, or the agent), its severity tier, and its likelihood (`skill://decision-packet` terms). Each case that the story does not handle, and what the user sees then. "Scenario in the story" in `docs/agents/decision-rules.md` decides which cases the story handles. |
| Existing behavior | The nearest Longhorn behavior of the same kind (for example another setting of the same category), and whether the story follows it. |
| Surface | Each new setting, flag, field, state, condition, and compatibility path, and their total. |
| Upgrade | What an existing installation sees: the default, old values, and running pods. |
| Repositories | The repositories, the number of pull requests, and their order. |
| Done | How the user checks the outcome: the test or the manual step. |

## Steps

1. Read the input: the upstream issue with its comments and the issues that
   it links, and the words of the user. Read the existing behavior in the
   code at the upstream default branch.
   Done: for each field, you can state it from the input, or you know that
   the input does not give it.
2. Mark each field: `given` (the input states it), `vague` (two or more
   designs fit the words), `missing`, or `blind spot`. A blind spot is a
   fact that changes the design and that the input does not mention. Look
   for these: the upgrade of an existing installation; the V1 and V2 data
   engines; the other components that use the same value (for example BIM,
   BIDS, the share manager); the existing behavior of the same kind; a
   scenario that only a bot or the agent names.
   Done: each field has a mark, and each blind spot has its evidence
   (`path:line` or the issue text).
3. Draft the simple shape: for each field that is not `given`, write the
   value of the smallest version. Where a larger value is possible, name it
   as an alternative with its cost: the added surface, repositories, and
   lines.
4. Ask the user in one grilling round of `skill://decision-packet`: show
   the `given` fields as a summary, and make one question for each other
   field, with your proposed value as the recommendation. A field that adds
   surface gets the full form.
   Done: the user accepted a value for each field.
5. Write the shape as `## Shape` at the top of `spec.md`
   (`docs/agents/issue-tracker.md`), and each accepted value into
   `decisions.md`. A LEP takes Outcome, Non-goals, and Scenarios into its
   motivation and non-goals sections.
   Done: `spec.md` has each field with its accepted value.

Write the LEP, the rest of the spec, and the tickets after step 5.

## After the shape

- A mechanism, a scenario, or a repository that is not in the shape: stop
  and ask the user with a packet that has the option "stay in the shape".
  This applies also to a request of a reviewer, of Copilot, or of the
  `reviewer` agent (`docs/agents/decision-rules.md`).
- When a decision changes the shape, update `## Shape` and name the field
  that changed.
