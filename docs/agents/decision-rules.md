# Decision rules: Longhorn

The rules file of the Longhorn decision memory. The adapter
`docs/agents/decision-workflow.md` points to it, and
`skill://decision-packet` gives how to read and change it.

## Review request beyond the requirement

A review request that goes beyond the requirement of the ticket or the
story shape is not done in the same pull request. This applies to a human
reviewer, to a bot reviewer such as Copilot, and to our own reviewer agent.
A request goes beyond the requirement when it adds a mechanism (a function,
a check, a state, a condition, a setting, or a test seam) or handles a
scenario that the shape does not list. The reply cites the requirement and
offers a follow-up ticket for the request. The user decides with a packet,
and the packet has the option "reply only".

## Change of default behavior

When an option changes existing default behavior, the packet also has the
option "keep a compatible default or an opt-out switch".

## Scenario in the story

A scenario is in the story, its shape, and its pull requests when one of
these is true:

- Its severity tier is S1 or S2, and the evidence that it occurs meets the
  evidence minimum of the tier in `skill://decision-packet` (S1: E3, S2:
  E2). This applies also when only a bot or an agent names the scenario.
- It occurs in the default configuration or in a documented configuration,
  with normal operations, and the upstream issue, a user report, or a
  human reviewer names it.

Else, the scenario gets a reply, a known limit in the LEP, or a follow-up
ticket. An S3 or S4 scenario that only a bot or an agent names needs no
evidence work. When the nearest existing Longhorn behavior of the same kind
does not handle the scenario, follow that behavior and write a known limit.
Exception: a fix that only changes the order of existing statements, adds
no function and no check, and changes about 10 lines or less can go into
the pull request.
