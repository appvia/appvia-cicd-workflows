---
name: plan-review
description: "Review a Terraform plan (JSON or text output) before apply: destroy/replace triage, blast-radius assessment, policy and NIST 800-53 impact, drift signals. Use when asked to review a plan, check what an apply will do, or before approving a pipeline apply. Triggers on: review plan, check this plan, terraform plan review, /plan-review."
---

# `/plan-review [path to plan output | plan JSON]`

Reviews a Terraform plan the way principle 4.2 demands: the plan is the last chance to catch a destroy or replace before it happens. The output is a go/no-go recommendation with evidence — the human still makes the call.

## Input

Accept any of:
- A saved plan output file (text or `terraform show -json` output) — preferred: JSON gives exact before/after values.
- A path to a Terraform root: run `terraform plan -out=tfplan -lock=false && terraform show -json tfplan > plan.json` yourself **only if** the user confirms credentials/backend are safe to use from this machine (principle 4.1 — no local applies; a local plan is acceptable read-only but say what you're doing).
- Pasted plan text.

If the plan is large (>200 resource changes), summarise counts first and triage by severity rather than walking every resource.

## Analysis, in priority order

1. **Deletes and replaces first.** For every `delete` or `replace` (`delete,create` / `create,delete`): name the resource, the attribute forcing it, and the blast radius. Distinguish:
   - *Intended* — matches the stated purpose of the change.
   - *Incidental* — caused by a rename without a `moved` block, a changed `for_each` key, a provider default shift. These are the ones that destroy a hub VNet at 4pm on a Friday.
   Stateful resources (databases, storage accounts, key vaults, anything holding data) being replaced is a **BLOCKER** unless the user has explicitly said data loss is acceptable.
2. **Cross-layer reach.** Changes touching resources outside this layer's expected scope (principles 1.1, 2.5, 3.1) — a workload plan modifying platform/connectivity resources means wrong provider aliasing or wrong state.
3. **Security-relevant updates** (map to NIST 800-53): network rules opening ingress (AC-4, SC-7), `public_network_access` enabling, TLS/encryption settings weakening (SC-8, SC-28), diagnostic settings or retention dropping (AU-2, AU-11), role assignments appearing or widening (AC-6), policy assignments changing enforcement (CM-6).
4. **Drift signals.** Updates the code didn't ask for (values reverting portal changes) — flag per principle 4.3: unexpected diffs are incidents, not noise.
5. **Unknown/computed values** on high-risk attributes ("known after apply" on something that forces replacement) — call out that the plan cannot prove safety here.

For a plan with many changes, delegate the mechanical extraction to a subagent (a fast/lightweight model is fine for parsing/counting; keep judgment in the main agent or one using a powerful model).

## Output

```
PLAN REVIEW: <root/layer> — <env>
Changes: +N create ~N update -N destroy ±N replace

BLOCKERS / REPLACES & DESTROYS
  <resource address> — <forcing attribute> — intended|incidental — <blast radius one-liner>

SECURITY-RELEVANT CHANGES
  <resource address> — <what changes> [NIST XX-N]

DRIFT / UNEXPECTED
  <resource address> — <what and why unexpected>

RECOMMENDATION: apply | do-not-apply | apply-with-conditions (<conditions>)
```

If recommending `do-not-apply`, state the smallest change that would make the plan safe (e.g. "add `moved` block for X", "split the rename into its own PR"). Keep it under a page for normal plans.
