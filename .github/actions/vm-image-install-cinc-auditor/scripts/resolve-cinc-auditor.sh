#!/usr/bin/env bash
# Resolve cinc-auditor's download URL and checksum for the pinned version from the omnitruck
# metadata API - these aren't predictable from the version alone the way a HashiCorp/GitHub
# release asset URL is, so they can't be templated by the caller like install-checksummed-tools'
# other entries.
set -euo pipefail

meta="$(curl --fail --silent --show-error --location \
  "https://omnitruck.cinc.sh/cinc-auditor/metadata?v=${CINC_AUDITOR_VERSION}&p=ubuntu&pv=22.04&m=x86_64")"

url="$(awk '/^url/{print $2}' <<<"${meta}")"
sha256="$(awk '/^sha256/{print $2}' <<<"${meta}")"

if [[ -z "${url}" || -z "${sha256}" ]]; then
  echo "::error::Could not resolve a download URL/checksum for cinc-auditor ${CINC_AUDITOR_VERSION} from omnitruck" >&2
  exit 1
fi

tools="$(jq -nc \
  --arg name "cinc-auditor" \
  --arg version "${CINC_AUDITOR_VERSION}" \
  --arg url "${url}" \
  --arg checksum "${sha256}" \
  '[{name: $name, version: $version, url: $url, checksum: $checksum, archive: "deb"}]')"
echo "tools=${tools}" >>"${GITHUB_OUTPUT}"
