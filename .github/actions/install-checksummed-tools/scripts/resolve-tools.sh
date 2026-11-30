#!/usr/bin/env bash
# Write the caller's JSON tool list to a file (so later steps can re-read it without
# re-interpolating ${{ }} expressions) and derive a stable cache key from its content, so the
# cache key reflects exactly the requested tool set and versions without the caller having to
# compute a separate hash.
set -euo pipefail

tools_file="${RUNNER_TEMP}/install-checksummed-tools.json"
printf '%s\n' "${TOOLS_JSON}" >"${tools_file}"
jq -e 'type == "array"' "${tools_file}" >/dev/null

cache_key="$(sha256sum "${tools_file}" | cut -d' ' -f1)"

echo "tools-file=${tools_file}" >>"${GITHUB_OUTPUT}"
echo "cache-key=${cache_key}" >>"${GITHUB_OUTPUT}"
