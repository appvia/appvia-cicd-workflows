#!/usr/bin/env bash
# Install every tool named in TOOLS_FILE the same way: download, checksum-verify, extract (if
# archived) and place on a shared, cacheable PATH directory. Nothing here knows a specific tool's
# name - only the shape of the entry (archive type, checksum source) - so adding a new tool never
# needs a code change, only a new JSON entry at the call site.
set -euo pipefail

INSTALL_DIR="${HOME}/.local/checksummed-tools"
mkdir -p "${INSTALL_DIR}"

# Tracks which tool is currently being installed so the ERR trap below can report it.
CURRENT_TOOL="unknown"

on_error() {
  local exit_code=$?
  echo "::error::Failed installing '${CURRENT_TOOL}' (exit code ${exit_code}) at line ${BASH_LINENO[0]}: ${BASH_COMMAND}" >&2
  exit "${exit_code}"
}
trap on_error ERR

count="$(jq 'length' "${TOOLS_FILE}")"

for ((i = 0; i < count; i++)); do
  name="$(jq -r ".[$i].name" "${TOOLS_FILE}")"
  version="$(jq -r ".[$i].version" "${TOOLS_FILE}")"
  url="$(jq -r ".[$i].url" "${TOOLS_FILE}")"
  archive="$(jq -r ".[$i].archive // \"none\"" "${TOOLS_FILE}")"
  binary="$(jq -r ".[$i].binary // .[$i].name" "${TOOLS_FILE}")"
  archive_member="$(jq -r ".[$i][\"archive-member\"] // .[$i].binary // .[$i].name" "${TOOLS_FILE}")"
  checksum_url="$(jq -r ".[$i][\"checksum-url\"] // \"\"" "${TOOLS_FILE}")"
  checksum_order_url="$(jq -r ".[$i][\"checksum-order-url\"] // \"\"" "${TOOLS_FILE}")"
  checksum_algorithm="$(jq -r ".[$i][\"checksum-algorithm\"] // \"\"" "${TOOLS_FILE}")"
  checksum="$(jq -r ".[$i].checksum // \"\"" "${TOOLS_FILE}")"
  uses_ordered_checksum_manifest=false

  CURRENT_TOOL="${name} ${version}"
  echo "==> Installing ${CURRENT_TOOL}"

  if [[ -z "${checksum_url}" && -z "${checksum}" ]]; then
    echo "::error::${CURRENT_TOOL}: neither checksum-url nor checksum was supplied - refusing to install an unverified download" >&2
    exit 1
  fi
  if [[ -n "${checksum}" && ( -n "${checksum_url}" || -n "${checksum_order_url}" || -n "${checksum_algorithm}" ) ]]; then
    echo "::error::${CURRENT_TOOL}: checksum cannot be combined with checksum-url, checksum-order-url or checksum-algorithm" >&2
    exit 1
  fi
  if [[ -n "${checksum_order_url}" || -n "${checksum_algorithm}" ]]; then
    uses_ordered_checksum_manifest=true
    if [[ -z "${checksum_url}" || -z "${checksum_order_url}" || -z "${checksum_algorithm}" ]]; then
      echo "::error::${CURRENT_TOOL}: checksum-url, checksum-order-url and checksum-algorithm must be supplied together" >&2
      exit 1
    fi
    if [[ ${checksum_algorithm} != "SHA-256" ]]; then
      echo "::error::${CURRENT_TOOL}: unsupported checksum-algorithm '${checksum_algorithm}' (expected SHA-256)" >&2
      exit 1
    fi
  fi

  download_name="$(basename "${url}")"
  download_path="${RUNNER_TEMP}/${download_name}"
  echo "    downloading ${url}"
  curl --fail --silent --show-error --location "${url}" --output "${download_path}"

  if [[ -n "${checksum_url}" ]]; then
    checksums_path="${RUNNER_TEMP}/${download_name}.checksums"
    curl --fail --silent --show-error --location "${checksum_url}" --output "${checksums_path}"
    if [[ ${uses_ordered_checksum_manifest} == true ]]; then
      checksum_order_path="${RUNNER_TEMP}/${download_name}.checksums-order"
      curl --fail --silent --show-error --location "${checksum_order_url}" --output "${checksum_order_path}"
      checksum_algorithm_line="$(grep -n -m 1 -x "${checksum_algorithm}" "${checksum_order_path}" | cut -d: -f1 || true)"
      if [[ -z "${checksum_algorithm_line}" ]]; then
        echo "::error::${CURRENT_TOOL}: '${checksum_algorithm}' is not declared by the checksum order file" >&2
        exit 1
      fi
      checksum_column=$((checksum_algorithm_line + 1))
      checksum="$(awk -v filename="${download_name}" -v column="${checksum_column}" '$1 == filename { print $column; exit }' "${checksums_path}")"
      if ! [[ ${checksum} =~ ^[A-Fa-f0-9]{64}$ ]]; then
        echo "::error::${CURRENT_TOOL}: unable to resolve a valid SHA-256 checksum for '${download_name}'" >&2
        exit 1
      fi
      echo "${checksum}  ${download_path}" | sha256sum -c -
    else
      # Checksum files list one or more "<hash>  <filename>" lines; grepping for the exact
      # filename we downloaded keeps this correct against a multi-asset checksums.txt as well as a
      # single-entry per-asset "<archive>.sha256" file.
      (cd "${RUNNER_TEMP}" && grep -F "${download_name}" "${checksums_path}" | sha256sum -c -)
    fi
  else
    echo "${checksum}  ${download_path}" | sha256sum -c -
  fi

  case "${archive}" in
  zip)
    unzip -q -o "${download_path}" -d "${INSTALL_DIR}" "${archive_member}"
    if [[ "${archive_member}" != "${binary}" ]]; then
      mv "${INSTALL_DIR}/${archive_member}" "${INSTALL_DIR}/${binary}"
    fi
    chmod +x "${INSTALL_DIR}/${binary}"
    ;;
  tar.gz)
    tar -xz -C "${INSTALL_DIR}" -f "${download_path}" "${archive_member}"
    if [[ "${archive_member}" != "${binary}" ]]; then
      mv "${INSTALL_DIR}/${archive_member}" "${INSTALL_DIR}/${binary}"
    fi
    chmod +x "${INSTALL_DIR}/${binary}"
    ;;
  none)
    install -m 0755 "${download_path}" "${INSTALL_DIR}/${binary}"
    ;;
  deb)
    # System-wide package install, not a self-contained binary - nothing is placed under
    # INSTALL_DIR and there is no PATH entry to add; dpkg itself decides where files land. The
    # caller owns caching for this entry (e.g. around whichever directory the package installs
    # into), since there is no single INSTALL_DIR to cache here.
    sudo dpkg -i "${download_path}"
    ;;
  *)
    echo "::error::${CURRENT_TOOL}: unsupported archive type '${archive}' (expected zip, tar.gz, none or deb)" >&2
    exit 1
    ;;
  esac
done

echo "Installed $(jq -r 'map(.name) | join(", ")' "${TOOLS_FILE}") into ${INSTALL_DIR}"
