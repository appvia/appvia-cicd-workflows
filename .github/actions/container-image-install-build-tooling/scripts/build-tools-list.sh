#!/usr/bin/env bash
# Build the JSON tool list consumed by install-checksummed-tools for the container image
# build tooling's checksummed-binary tools (yq, hadolint, trivy, container-structure-test, crane,
# notation). notation-azure-kv is installed separately by the caller action via `notation plugin
# install` (its own verified-plugin mechanism, not a plain archive extract). gitleaks is shared
# with the VM domain's tool list.
#
# Each entry is built as JSON via jq -n, safe against any character *_VERSION/*_SHA256 might
# contain.
set -euo pipefail

entries=()

json_entry() {
  jq -n \
    --arg name "$1" --arg version "$2" --arg url "$3" --arg archive "$4" --arg binary "$5" \
    --arg checksum_url "${6:-}" --arg checksum "${7:-}" --arg archive_member "${8:-}" \
    '{name: $name, version: $version, url: $url, archive: $archive, binary: $binary}
     + (if $checksum_url != "" then {"checksum-url": $checksum_url} else {} end)
     + (if $checksum != "" then {checksum: $checksum} else {} end)
     + (if $archive_member != "" then {"archive-member": $archive_member} else {} end)'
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

# hadolint's release assets use a lowercase OS name ("hadolint-linux-x86_64") and no longer ship
# a per-asset checksum file; all platform assets' hashes are combined into one "checksums.sha256"
# file instead, which install-tools.sh's multi-asset checksum grep already handles.
if [[ -n "${HADOLINT_VERSION:-}" ]]; then
  entries+=("$(json_entry hadolint "${HADOLINT_VERSION}" \
    "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/hadolint-linux-x86_64" \
    none hadolint \
    "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/checksums.sha256")")
fi

if [[ -n "${TRIVY_VERSION:-}" ]]; then
  entries+=("$(json_entry trivy "${TRIVY_VERSION}" \
    "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
    tar.gz trivy \
    "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_checksums.txt")")
fi

if [[ -n "${CONTAINER_STRUCTURE_TEST_VERSION:-}" ]]; then
  entries+=("$(json_entry container-structure-test "${CONTAINER_STRUCTURE_TEST_VERSION}" \
    "https://github.com/GoogleContainerTools/container-structure-test/releases/download/v${CONTAINER_STRUCTURE_TEST_VERSION}/container-structure-test-linux-amd64" \
    none container-structure-test \
    "https://github.com/GoogleContainerTools/container-structure-test/releases/download/v${CONTAINER_STRUCTURE_TEST_VERSION}/checksums.txt")")
fi

if [[ -n "${CRANE_VERSION:-}" ]]; then
  entries+=("$(json_entry crane "${CRANE_VERSION}" \
    "https://github.com/google/go-containerregistry/releases/download/v${CRANE_VERSION}/go-containerregistry_Linux_x86_64.tar.gz" \
    tar.gz crane \
    "https://github.com/google/go-containerregistry/releases/download/v${CRANE_VERSION}/checksums.txt")")
fi

if [[ -n "${NOTATION_VERSION:-}" ]]; then
  entries+=("$(json_entry notation "${NOTATION_VERSION}" \
    "https://github.com/notaryproject/notation/releases/download/v${NOTATION_VERSION}/notation_${NOTATION_VERSION}_linux_amd64.tar.gz" \
    tar.gz notation \
    "https://github.com/notaryproject/notation/releases/download/v${NOTATION_VERSION}/notation_${NOTATION_VERSION}_checksums.txt")")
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
