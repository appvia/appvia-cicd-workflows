#!/usr/bin/env bash
#
# Fails if any third-party action or reusable workflow used by this repository's
# workflows or composite actions is referenced by a tag or branch instead of a
# full commit SHA.
#
# Tags and branches are mutable: a moved tag or a push to a branch changes what
# runs for every caller, without review. Pin with a commit SHA and keep the
# version as a comment, for example:
#
#   uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7
#
# Allowed without a SHA:
#   - local actions (./path)
#   - docker:// images pinned by sha256 digest
#   - this repository's own composite actions
#     (appvia/appvia-cicd-workflows/.github/actions/*). Changes to them already go
#     through a reviewed pull request here, so they are referenced by branch.
#
# Usage: scripts/check_action_pinning.sh [repository root]

set -euo pipefail

root="${1:-.}"

files=()
while IFS= read -r file; do
  files+=("${file}")
done < <(find "${root}/.github/workflows" "${root}/.github/actions" -type f \( -name '*.yml' -o -name '*.yaml' \) | sort)

if [[ ${#files[@]} -eq 0 ]]; then
  echo "No workflow or action files found under ${root}/.github." >&2
  exit 1
fi

# Lines with a uses: key, minus the allowed forms.
violations=$(grep -nE '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[^[:space:]]' "${files[@]}" |
  grep -vE "uses:[[:space:]]*[\"']?\./" |
  grep -vE "uses:[[:space:]]*[\"']?docker://[^[:space:]\"']+@sha256:[0-9a-f]{64}" |
  grep -vE "uses:[[:space:]]*[\"']?appvia/appvia-cicd-workflows/\.github/actions/" |
  grep -vE "uses:[[:space:]]*[\"']?[^[:space:]\"'@]+@[0-9a-f]{40}([\"'[:space:]]|$)" || true)

if [[ -n "${violations}" ]]; then
  echo "ERROR: these third-party actions or reusable workflows are not pinned to a full commit SHA:"
  echo "${violations}"
  exit 1
fi

echo "All ${#files[@]} workflow and action files reference third-party actions by commit SHA."
