#!/usr/bin/env bash
# Workspace entry point of agent-skills/copilot-pr-review/scripts/pr-review-status.sh.
# A target without an owner (<repository>#<number>) means longhorn/ here,
# because the workspace root is another repository. Set PR_REVIEW_OWNER to
# change it. Usage: as the skill script.
export PR_REVIEW_OWNER=${PR_REVIEW_OWNER:-longhorn}
exec bash "$(dirname -- "${BASH_SOURCE[0]}")/../agent-skills/copilot-pr-review/scripts/pr-review-status.sh" "$@"
