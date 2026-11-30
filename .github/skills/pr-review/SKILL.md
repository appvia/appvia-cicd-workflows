---
name: pr-review
description: "Review a GitHub pull request with parallel principal-level reviewers (code + NIST 800-53 compliance), synthesise into a local report for the user to read FIRST, and only post to GitHub after explicit approval. Use when asked to review a PR, look at a pull request, or provide PR feedback. Triggers on: review PR, pull request review, /pr-review."
---

# `/pr-review <PR number | PR URL> [repo]`

Reviews a GitHub PR and produces a **local review report first**. Nothing is ever posted to GitHub — no review, no comment, no reaction — until the user has read the local report and explicitly approved posting. This is a hard rule with no exceptions: the user is a principal consultant and the posted review is client-facing.

## Phase 0 — Resolve the PR (main agent)

1. Determine the repo: from a full PR URL, from an explicit second argument (`owner/repo`), or from the current directory's git remote. If none resolves, ask the user which repo.
2. Fetch metadata (cheap, main agent):
   ```
   gh pr view <n> -R <owner/repo> --json number,title,body,author,baseRefName,headRefName,isCrossRepository,files,additions,deletions,url,commits
   ```
3. Note in the report header if `isCrossRepository` is true (fork PR — heightened supply-chain scrutiny per principle 3.4) and print a one-line summary: title, author, N files, +A/−D.
4. If the PR is very large (>40 files or >3000 changed lines), tell the user and ask whether to review in full or focus on named paths — a shallow sweep of a huge PR is worse than an honest scope statement.

## Phase 1 — Parallel review sweep

Launch **both** reviewer agents in a single message so they run concurrently. Use powerful models — these are the judgment-heavy steps (`.github/agents/*.agent.md` frontmatter already pins a powerful model; do not downgrade them).

- **`code-reviewer`** — correctness, destroy/replace risk, state/secret safety, module design, conformance to `docs/principles/iac.md`.
- **`compliance-reviewer`** — NIST SP 800-53 mapped security/compliance review.

Brief each agent to fetch the diff itself with `gh pr diff <n> -R <owner/repo>` and to check out or read full files via `gh api` / `gh pr checkout` when a hunk needs context. Pass the PR title/body so they understand intent. Remind them: severity-tagged findings with `file:line`, principle/NIST references, concrete failure scenarios, capped length.

For a trivial PR (docs-only, single version bump), you may skip `compliance-reviewer` — state the triage decision in one line so the user can challenge it.

## Phase 2 — Verify before you publish findings

Findings from a single pass can be plausible-but-wrong. Before writing the report, the main agent spot-checks every BLOCKER (and any MAJOR that looks inferential) against the actual PR contents — read the file at the flagged line via `gh api repos/<owner>/<repo>/contents/<path>?ref=<headRef>` or a local checkout. Drop or downgrade anything that doesn't survive. A consultant's review with one wrong blocker loses the client's trust in all the right ones.

Deduplicate across the two reviewers (same file:line, same issue → keep the better-evidenced one, merge the principle + NIST references).

## Phase 3 — Local report (the deliverable)

Write the report to `reviews/pr-<number>-<owner>-<repo>.md` (create `reviews/` if needed; it is gitignored — never commit client review drafts). Structure:

```markdown
# PR #<n>: <title>
<url> — <author>, <base> ← <head>, N files, +A/−D
Reviewed: <date> | Verdict: APPROVE | REQUEST CHANGES | COMMENT

## Summary
<3–5 sentences: what the PR does, overall quality, the one thing that matters most>

## Findings

### Blockers
1. **<file>:<line>** — <finding> [principle N.N | NIST XX-N]
   <failure scenario / exposure>
   > Draft comment: <the exact text proposed for GitHub, written to the PR author — constructive, specific, no AI tells>

### Majors
...same shape...

### Minors & nits
- <file>:<line> — <one-liner> (draft comment: ...)

## Positive observations
<1–3 genuinely good things — a review that only criticises reads as a tool, not a colleague>

## Proposed GitHub review
- Action: `gh pr review` APPROVE / REQUEST_CHANGES / COMMENT
- Review body: <draft top-level summary comment>
- Inline comments: <count> (drafted above)
```

Draft comments are written in the voice of a principal consultant addressing the PR author: lead with the problem and its consequence, suggest the fix, cite the principle. No "As an AI", no hedging filler, no emoji unless the repo culture uses them.

Present the report path and a compact summary in chat (verdict + blockers/majors verbatim, counts for the rest). Then **stop and wait**.

## Phase 3.5 — Docs upkeep (background, never blocks the review)

Immediately after presenting the report, launch **`docs-maintainer`** as a background agent. Brief it with the report path and a one-paragraph note of anything from this review that the local docs don't yet capture (triage decisions, principle citations that felt shaky, command syntax that differed from what a SKILL.md claims). It sweeps `docs/`, `AGENTS.md`, and the `.github/skills`/`.github/agents` definitions for drift, applies mechanical fixes itself, and returns proposed diffs for anything substantive (principle wording, new decisions).

When it reports back, relay its APPLIED/PROPOSED summary to the user alongside whatever else is happening — proposed doc changes need the same explicit approval as posting a review; never apply them yourself on its behalf. This phase has no bearing on Phase 4: do not delay, gate, or mix docs upkeep into the posting decision.

## Phase 4 — Post to GitHub (only after explicit approval)

Do not enter this phase unless the user explicitly says to post (e.g. "post it", "send the review"). "Looks good" about the report is **not** approval to post — confirm once: "Post this to GitHub as REQUEST_CHANGES with N inline comments?"

The user may edit the report file first — re-read it before posting; the file is the source of truth, not your draft in context.

1. Post inline comments and the review as a single atomic review so the author gets one notification:
   ```
   gh api repos/<owner>/<repo>/pulls/<n>/reviews -f event=<APPROVE|REQUEST_CHANGES|COMMENT> \
     -f body='<review body>' \
     -f 'comments[][path]=<file>' -F 'comments[][line]=<line>' -f 'comments[][side]=RIGHT' -f 'comments[][body]=<comment>' ...
   ```
   If any inline comment fails position validation (line not in diff), fall back to quoting `file:line` inside the review body rather than dropping the finding.
2. Confirm with the posted review URL.

## Notes

- Reviewer agent definitions in `.github/agents/` are authoritative — don't duplicate their checklists here.
- If `gh` is not authenticated (`gh auth status` fails), stop and ask the user to run `gh auth login` themselves.
- Never approve a PR on the user's behalf without the report having been read and posting explicitly requested — even for trivial PRs.
