'use strict';

module.exports = async function run({ github, context, core }) {
  const fs = require('fs');
  const path = require('path');
  // Keep the hidden comment marker stable across pushes and equivalent root paths.
  const workingDirectory = process.env.WORKING_DIRECTORY
    .replace(/^\.\//, '')
    .replace(/\/+$/, '');
  const environment = process.env.TARGET_ENVIRONMENT;
  const markerScope = `${workingDirectory}:${environment}`
    .replace(/[^A-Za-z0-9._/-]/g, '-');
  const marker = `<!-- terraform-validation-summary:${markerScope} -->`;
  const directory = path.resolve(process.env.GITHUB_WORKSPACE, process.env.ARTIFACTS_DIR);
  // Artifact IDs provide direct download links; names match the downloaded subdirectories.
  const artifacts = await github.paginate(github.rest.actions.listWorkflowRunArtifacts, {
    owner: context.repo.owner,
    repo: context.repo.repo,
    run_id: context.runId,
    per_page: 100,
  });
  const runUrl = `${context.serverUrl}/${context.repo.owner}/${context.repo.repo}/actions/runs/${context.runId}`;
  // Keep each outcome paired with its own evidence directory to avoid mixing matrix logs.
  const outcomes = fs.readdirSync(directory, { withFileTypes: true })
    .filter((entry) => entry.isDirectory())
    .flatMap((entry) => {
      const artifactDirectory = path.join(directory, entry.name);
      return fs.readdirSync(artifactDirectory)
        .filter((file) => file.startsWith('outcomes_') && file.endsWith('.json'))
        .map((file) => ({
          ...JSON.parse(fs.readFileSync(path.join(artifactDirectory, file), 'utf8')),
          artifactDirectory,
          artifact: artifacts.find((artifact) => artifact.name === entry.name),
        }));
    })
    .sort((left, right) => left.var_file.localeCompare(right.var_file));
  if (outcomes.length === 0) {
    throw new Error('No validation outcomes were downloaded; cannot publish review evidence.');
  }
  const icon = (outcome) => outcome === 'success' ? '✅' : outcome === 'skipped' ? '⏭️' : '❌';
  // Every matrix entry carries the same repository-wide check outcomes.
  const checks = outcomes[0];
  let body = [
    marker,
    `## Terraform validation summary: \`${workingDirectory}\` (${environment})`,
    '',
    `| Repository check | Result |`,
    `|---|---|`,
    `| Commitlint (Repository checks job) | ${icon(checks.commitlint)} ${checks.commitlint} |`,
    `| Terraform format (Repository checks job) | ${icon(checks.fmt_check)} ${checks.fmt_check} |`,
    `| Pre-commit (Repository checks job) | ${icon(checks.pre_commit)} ${checks.pre_commit} |`,
    '',
    '| Var-file | Environment | Init | Plan | TFLint | Checkov | OPA | Infracost |',
    '|---|---|---|---|---|---|---|---|',
    ...outcomes.map((outcome) => {
      // The plan step can succeed while reporting a Terraform error through its outputs.
      const plan = outcome.plan === 'success' && !['0', '2'].includes(outcome.plan_exit)
        ? 'failure'
        : outcome.plan;
      return `| \`${outcome.var_file}\` | ${outcome.environment} | ${icon(outcome.init)} ${outcome.init} | ${icon(plan)} ${plan} | ${icon(outcome.tflint)} ${outcome.tflint} | ${icon(outcome.checkov)} ${outcome.checkov} | ${icon(outcome.opa_local)} ${outcome.opa_local} | ${icon(outcome.infracost)} ${outcome.infracost} |`;
    }),
    ...[...new Set(outcomes.map((outcome) => outcome.plan_skip_reason).filter(Boolean))].map((reason) => `\n> ⏭️ ${reason}.`),
  ].join('\n');
  // Missing evidence is reported below; multiple matches indicate an unsafe association.
  const readEvidence = (outcome, prefix, extension) => {
    const files = fs.readdirSync(outcome.artifactDirectory)
      .filter((file) => file.startsWith(prefix) && file.endsWith(extension));
    if (files.length > 1) {
      throw new Error(`Ambiguous ${prefix} evidence for ${outcome.var_file}.`);
    }
    return files.length === 1
      ? fs.readFileSync(path.join(outcome.artifactDirectory, files[0]), 'utf8')
      : '';
  };
  const sections = outcomes.map((outcome) => {
    if (!outcome.artifact) {
      throw new Error(`Cannot locate report artifact for ${outcome.var_file} (${outcome.environment}).`);
    }
    const artifactUrl = `${runUrl}/artifacts/${outcome.artifact.id}`;
    // Retain change counts, leaving the full resource table in the downloadable report.
    const summary = readEvidence(outcome, 'plan_summary_', '.md').split('<details>')[0].trim();
    const rawPlan = readEvidence(outcome, 'plan_output_', '.txt');
    // Remove terminal colours and refresh/read chatter without removing the proposed diff.
    const plan = rawPlan.replace(/\x1b\[[0-9;]*m/g, '')
      .split('\n')
      .filter((line) => !/^\S.*: (?:Refreshing state\.\.\.|Still refreshing state\.\.\.|Reading\.\.\.|Read complete after .*?)(?: \[.*\])?$/.test(line))
      .join('\n').replace(/\n{3,}/g, '\n\n');
    const unavailable = outcome.plan === 'skipped'
      ? outcome.plan_skip_reason || 'Plan was skipped.'
      : 'Resource-change summary unavailable; inspect the plan output and run logs.';
    if (!summary && outcome.plan !== 'skipped') {
      core.warning(`Resource-change summary unavailable for ${outcome.var_file} (${outcome.environment}).`);
    }
    return {
      header: `\n\n### \`${outcome.var_file}\` — ${outcome.environment}\n\n${summary || unavailable}\n\n[Download full reports and logs](${artifactUrl}) · [Workflow run](${runUrl})\n`,
      plan: plan || unavailable,
    };
  });
  // Reserve space for every heading, summary and link before sharing the remaining
  // comment budget equally between plans. One large plan must not crowd out the others.
  const maxCommentLength = 60000;
  const wrappers = '\n<details><summary>Terraform plan output</summary>\n\n````text\n\n````\n\n</details>\n';
  const truncationNotice = '\n\nOutput truncated; download the full reports and logs using the link above.';
  const fixedLength = body.length + sections.reduce(
    (total, section) => total + section.header.length + wrappers.length + truncationNotice.length, 0);
  if (fixedLength > maxCommentLength) {
    throw new Error('Validation summary exceeds the PR comment budget; review the workflow artifacts.');
  }
  const planBudget = Math.min(8000, Math.floor((maxCommentLength - fixedLength) / sections.length));
  for (const section of sections) {
    // Prevent plan text from closing the Markdown code fence.
    const clean = section.plan.replace(/`/g, "'");
    const truncated = clean.length > planBudget;
    body += section.header
      + '\n<details><summary>Terraform plan output</summary>\n\n````text\n'
      + clean.slice(0, planBudget)
      + (truncated ? truncationNotice : '')
      + '\n````\n\n</details>\n';
  }
  // Update the existing scoped comment rather than adding another on every push.
  const { data: comments } = await github.rest.issues.listComments({
    owner: context.repo.owner,
    repo: context.repo.repo,
    issue_number: context.issue.number,
    per_page: 100,
  });
  // A scoped marker prevents independent Terraform roots from
  // overwriting each other's results.
  const existing = comments.find((comment) => comment.body?.includes(marker));
  if (existing) {
    await github.rest.issues.updateComment({ owner: context.repo.owner, repo: context.repo.repo, comment_id: existing.id, body });
  } else {
    await github.rest.issues.createComment({ owner: context.repo.owner, repo: context.repo.repo, issue_number: context.issue.number, body });
  }
};
