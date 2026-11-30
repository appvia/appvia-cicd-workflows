#!/usr/bin/env bash
# Exercise JSON parsing plus standard and ordered-column checksum validation using local fixtures.
set -euo pipefail

script_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
temporary_directory="$(mktemp -d)"

cleanup() {
  rm -rf "${temporary_directory}"
}
trap cleanup EXIT

mkdir -p "${temporary_directory}/bin" "${temporary_directory}/downloads" "${temporary_directory}/runner"
printf 'standard tool\n' >"${temporary_directory}/downloads/standard-tool"
printf 'ordered tool\n' >"${temporary_directory}/downloads/ordered-tool"
standard_checksum="$(sha256sum "${temporary_directory}/downloads/standard-tool" | cut -d' ' -f1)"
ordered_checksum="$(sha256sum "${temporary_directory}/downloads/ordered-tool" | cut -d' ' -f1)"

cat >"${temporary_directory}/bin/curl" <<EOF
#!/usr/bin/env bash
set -euo pipefail
output_path=""
url=""
previous_argument=""
for argument in "\$@"; do
  if [[ "\${previous_argument}" == "--output" ]]; then
    output_path="\${argument}"
  elif [[ "\${argument}" != --* ]]; then
    url="\${argument}"
  fi
  previous_argument="\${argument}"
done

case "\${url}" in
  https://fixtures.example/standard-tool)
    cp "${temporary_directory}/downloads/standard-tool" "\${output_path}"
    ;;
  https://fixtures.example/standard-checksums)
    printf '%s  standard-tool\n' "${standard_checksum}" >"\${output_path}"
    ;;
  https://fixtures.example/ordered-tool)
    cp "${temporary_directory}/downloads/ordered-tool" "\${output_path}"
    ;;
  https://fixtures.example/ordered-checksums)
    printf 'ordered-tool  ignored  %s\n' "${ordered_checksum}" >"\${output_path}"
    ;;
  https://fixtures.example/ordered-checksums-order)
    printf 'SHA-1\nSHA-256\n' >"\${output_path}"
    ;;
  *)
    echo "Unexpected URL: \${url}" >&2
    exit 1
    ;;
esac
EOF
chmod +x "${temporary_directory}/bin/curl"

tools_json="${temporary_directory}/tools.json"
cat >"${tools_json}" <<'EOF'
[
  {
    "name": "standard",
    "version": "1.0.0",
    "url": "https://fixtures.example/standard-tool",
    "archive": "none",
    "binary": "standard-tool",
    "checksum-url": "https://fixtures.example/standard-checksums"
  },
  {
    "name": "ordered",
    "version": "1.0.0",
    "url": "https://fixtures.example/ordered-tool",
    "archive": "none",
    "binary": "ordered-tool",
    "checksum-url": "https://fixtures.example/ordered-checksums",
    "checksum-order-url": "https://fixtures.example/ordered-checksums-order",
    "checksum-algorithm": "SHA-256"
  }
]
EOF

GITHUB_OUTPUT="${temporary_directory}/resolve-output" \
  RUNNER_TEMP="${temporary_directory}/runner" \
  TOOLS_JSON="$(<"${tools_json}")" \
  bash "${script_directory}/resolve-tools.sh"
tools_file="$(sed -n 's/^tools-file=//p' "${temporary_directory}/resolve-output")"

PATH="${temporary_directory}/bin:${PATH}" \
  HOME="${temporary_directory}/home" \
  RUNNER_TEMP="${temporary_directory}/runner" \
  TOOLS_FILE="${tools_file}" \
  bash "${script_directory}/install-tools.sh"

cmp "${temporary_directory}/downloads/standard-tool" "${temporary_directory}/home/.local/checksummed-tools/standard-tool"
cmp "${temporary_directory}/downloads/ordered-tool" "${temporary_directory}/home/.local/checksummed-tools/ordered-tool"
