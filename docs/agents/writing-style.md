# Writing style: Simplified Technical English

Write English prose for human readers as `skill://technical-english` describes.
This file adds only the Longhorn workspace adaptations. If the skill is not
installed, report
`npx skills add COLDTURNIP/agent-skills --skill technical-english --global`.

## Scope in this workspace

- Applies to: LEPs and design drafts, commit message bodies, pull request
  bodies, `repo/*` docs, `longhorn/website` docs, `ticket/*` reports, and
  `drafts/` text for GitHub.
- Agent instructions (`AGENTS.md`, `agent-skills/`, `agents/`, and
  `docs/agents/*.md`) follow `skill://writing-for-agents`.

## Terms

- Use the terms in the root `GLOSSARY.md`. When a term is missing, use the name
  from the code and the CRD, and propose a glossary entry.
- Longhorn resource names (Volume, Engine, Replica, Instance Manager, Backing
  Image, and the other CRD kinds), setting names, and Kubernetes terms are
  technical names. Write them as the code and the upstream docs write them.
