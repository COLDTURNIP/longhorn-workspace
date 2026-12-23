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
