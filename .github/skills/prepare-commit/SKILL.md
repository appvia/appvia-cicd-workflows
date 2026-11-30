---
name: prepare-commit
description: "Pre-commit orchestrator for Terraform repos: runs fmt/validate/tflint/security-scan gates, secret sweep, then fires code-reviewer + compliance-reviewer in parallel, then proposes logical commits for approval. Use after finishing changes you intend to commit. Triggers on: prepare commit, ready to commit, wrap up this change, /prepare-commit."
---

# `/prepare-commit`

Pre-commit orchestrator adapted for Terraform/IaC work. Delegates read-heavy steps to subagents; the main agent orchestrates, synthesises, and runs the commits. Mirrors the CI gates from principles 6.1/6.2 locally so nothing reaches a PR that the pipeline would bounce.

## Phase 0 — Scope (main agent)

Run in parallel: `git status --short`, `git diff --stat HEAD`. Default scope is the files touched in this conversation (recall your own Edit/Write calls; print the list so the user can correct it). If the conversation has no edits, scope is all pending changes. If the tree is clean, stop.

## Phase 1 — Gates (one subagent, a fast/lightweight model — mechanical work)

Delegate to a single subagent so tool noise stays out of the main context:

> Run the pre-commit gates for this Terraform repo. Report structured findings only, no code.
>
> 1. `git diff --name-only HEAD` + `git status --porcelain` to enumerate changes; dedupe to the set of affected Terraform roots/modules (nearest directory with `.tf` files).
> 2. Per affected root/module, run whichever of these exist on PATH, with a 120s timeout each: `terraform fmt -check -recursive`, `terraform validate` (run `terraform init -backend=false` first if needed), `tflint`. Skip cleanly if a tool is missing — report `not installed`, don't fail.
> 3. Security scan the affected paths with whichever is installed: `checkov -d <dir> --quiet --compact` and/or `trivy config <dir>`. Report `not installed` if neither.
> 4. Secret/dangerous-file sweep of changed + untracked files: `.env*` (allow `.env.example`), `*.tfvars` containing anything secret-shaped (connection strings, keys, passwords — grep values, not just names), `*.pem`, `*.key`, `*.pfx`, `*.p12`, `id_rsa*`, `*.kubeconfig`, `terraform.tfstate*`, `.terraform/` contents, files >1MB. State files or lock-dir contents staged for commit are always a flag.
> 5. Report exactly:
>    FMT: pass | fail (files) | VALIDATE: pass | fail (errors, cap 10) | TFLINT: pass | fail (cap 10) | not installed
>    SECURITY SCAN: clean | flagged (finding + rule ID, cap 15) | not installed
>    SECRET SWEEP: clean | flagged (path — reason)
>    CHANGED FILES: full list
>    Under 300 words unless errors force more.

**Gate:** any `fail` or `flagged` halts. Surface findings verbatim; ask fix-first or override. `SECRET SWEEP: flagged` for state files or live secrets has **no override** — those never get committed. If gate tools are `not installed`, say so prominently — locally unverified is not the same as passing (6.1 makes these merge gates in CI anyway).

## Phase 2 — Review sweep (parallel, powerful models)

Fire `code-reviewer` and `compliance-reviewer` (both pinned to a powerful model in their definitions) in a single message. Skip `compliance-reviewer` only for changes with no conceivable security surface (pure docs/comment edits) and say so. Each agent fetches the diff itself (`git diff HEAD`); remind them the report returns to a busy main context — severity-tagged findings only.

Synthesise:

```
Gates:       ✓ | ✗ <detail> | partial (<tools missing>)
Code review: <verdict> — N blocker, M major
Compliance:  <verdict> — N blocker, M major | skipped (<reason>)
```

Any BLOCKER: list verbatim and halt for fix-first/override. MAJORs: list and proceed.

## Phase 3 — Commit plan and execution (main agent)

Group changes into logical commits (state-boundary-aligned: don't mix platform-layer and workload-layer changes in one commit; don't mix policy changes with resource changes). For each group:

1. `git add <specific paths>` — never `git add -A` or `git add .`.
2. Print the proposed message, then run the commit — the permission prompt is the approval step; don't double-ask.
3. Conventional Commits format, subject <50 chars, body explaining the *why* and any principle-relevant reasoning (e.g. "moved block added to avoid VNet replacement").
4. Never `--no-verify`. Hook failures halt and surface.
5. If the user denies the commit prompt: offer edit / skip (unstage) / abort (unstage, keep prior commits).

Do **not** push — pushing is a separate explicit user action (principle 4.1's audit trail starts at the PR, not at local commits).
