#!/usr/bin/env bash
set +xv
set -euo pipefail

# Resolve the helper relative to this script so callers can invoke it from any directory.
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/ansible-secrets.sh"

# Keep the full secrets context only while filtering; remove its exported copies immediately.
all_github_secrets_json="${IMAGE_BUILD_SECRETS_JSON:-\{\}}"
secret_allowlist_json="${IMAGE_BUILD_SECRET_ENV_JSON:-\{\}}"
unset IMAGE_BUILD_SECRETS_JSON IMAGE_BUILD_SECRET_ENV_JSON

# The helper retains selected values privately; preflight runs before they are exported.
image_build_prepare_ansible_secrets \
  "$all_github_secrets_json" "$secret_allowlist_json"
unset all_github_secrets_json secret_allowlist_json

packer init .
packer validate -var-file="$1" .

image_build_mask_and_export_ansible_secrets
exec packer build -on-error="$2" -var-file="$1" .
