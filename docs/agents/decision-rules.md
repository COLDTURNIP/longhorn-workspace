# Decision rules: Longhorn

The rules file of the Longhorn decision memory. The adapter
`docs/agents/decision-workflow.md` points to it, and
`skill://decision-packet` gives how to read and change it.

## Review request beyond the requirement

A reviewer request that goes beyond the requirement of the ticket is not done
in the same pull request. The reply draft cites the requirement and offers a
follow-up ticket for the request. The user decides with a packet.

## Change of default behavior

When an option changes existing default behavior, the packet also has the
option "keep a compatible default or an opt-out switch".
