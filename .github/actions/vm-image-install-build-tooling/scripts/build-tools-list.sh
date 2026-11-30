#!/usr/bin/env bash
# Build the JSON tool list consumed by install-checksummed-tools for the VM image build
# tooling's checksummed-binary tools (yq, packer, gitleaks). cinc-auditor is resolved/installed
# separately (see vm-image-install-cinc-auditor - its download URL/checksum are dynamic, resolved
# via the omnitruck API, not predictable from version alone). ansible-lint is pip-installed by the
# caller action, which already verifies package integrity itself.
#
# Each entry is built as JSON via jq -n, safe against any character *_VERSION/*_SHA256 might
# contain.
set -euo pipefail

entries=()

json_entry() {
  jq -n \
    --arg name "$1" --arg version "$2" --arg url "$3" --arg archive "$4" --arg binary "$5" \
    --arg checksum_url "${6:-}" --arg checksum "${7:-}" \
    '{name: $name, version: $version, url: $url, archive: $archive, binary: $binary}
     + (if $checksum_url != "" then {"checksum-url": $checksum_url} else {} end)
     + (if $checksum != "" then {checksum: $checksum} else {} end)'
}

# yq's own "checksums" release asset uses a non-standard multi-algorithm format incompatible with
# sha256sum -c, so its hash is supplied directly as a pinned input rather than fetched.
if [[ -n "${YQ_VERSION:-}" ]]; then
  if [[ -z "${YQ_SHA256:-}" ]]; then
    echo "::error::yq-version is set but yq-sha256 is empty - yq requires a pinned checksum." >&2
    exit 1
  fi
  entries+=("$(json_entry yq "${YQ_VERSION}" \
    "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_amd64" \
    none yq "" "${YQ_SHA256}")")
fi

if [[ -n "${PACKER_VERSION:-}" ]]; then
  entries+=("$(json_entry packer "${PACKER_VERSION}" \
    "https://releases.hashicorp.com/packer/${PACKER_VERSION}/packer_${PACKER_VERSION}_linux_amd64.zip" \
    zip packer \
    "https://releases.hashicorp.com/packer/${PACKER_VERSION}/packer_${PACKER_VERSION}_SHA256SUMS")")
fi

if [[ -n "${GITLEAKS_VERSION:-}" ]]; then
  entries+=("$(json_entry gitleaks "${GITLEAKS_VERSION}" \
    "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
    tar.gz gitleaks \
    "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_checksums.txt")")
fi

if [[ ${#entries[@]} -eq 0 ]]; then
  tools_json="[]"
else
  tools_json="$(printf '%s\n' "${entries[@]}" | jq -s '.')"
fi

{
  echo "tools<<TOOLS_EOF"
  echo "${tools_json}"
  echo "TOOLS_EOF"
} >>"${GITHUB_OUTPUT}"
