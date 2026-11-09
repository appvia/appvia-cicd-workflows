---
name: github-issue
description: "Analyses a GitHub issue against the codebase and docs/principles/iac.md, then proposes a solution (affected layers/states, blast radius, identity/RBAC implications) without implementing anything. Use when asked to look at, analyse, or scope a GitHub issue. Triggers on: look at issue, analyse issue, scope this issue, github-issue."
---

# GitHub issue analysis

Look at the GitHub issue referenced in the request (`gh issue view <n>` — use `-R owner/repo` if the current directory has no remote, or if the user names a different repo). Analyse it against the codebase and `docs/principles/iac.md`, then propose a solution: affected layers/states, blast radius, identity/RBAC implications, and a sketch of the change.

Analysis and proposal only — do not implement anything.
