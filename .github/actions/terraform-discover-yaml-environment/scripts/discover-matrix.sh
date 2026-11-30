#!/usr/bin/env bash
# Expand every matched YAML input manifest's environments list into Terraform plan matrix entries.
set -euo pipefail

if [[ -z ${STATE_KEY_TEMPLATE:-} ]]; then
  echo "::error::terraform-state-blob-name must be explicitly configured, for example '{request-key}.tfstate'. No environment-only fallback is allowed." >&2
  exit 1
fi

# Resolve supported placeholders after applying the caller-provided default template.
expand_state_key() {
  local state_key="$1"
  local default_template="$2"
  local label="$3"
  local environment="$4"

  state_key="${state_key:-${default_template}}"
  state_key="${state_key//\{request-key\}/${label}}"
  printf '%s' "${state_key//\{environment\}/${environment}}"
}

# Create a single GitHub Actions matrix entry with JSON-safe values.
create_matrix_entry() {
  jq -nc \
    --arg terraform_input_file "$1" \
    --arg environment "$2" \
    --arg runs_on "${RUNNER_INPUT}" \
    --arg label "$3" \
    --arg terraform_state_key "$4" \
    --arg shared_terraform_state_key "$5" \
    '{terraform_input_file: $terraform_input_file, environment: $environment, runs_on: $runs_on, label: $label, terraform_state_key: $terraform_state_key, shared_terraform_state_key: $shared_terraform_state_key}'
}

# Track labels by name so separate manifests cannot create colliding plan jobs.
require_unique_label() {
  local -n known_labels="$1"
  local label="$2"
  local label_type="$3"

  if [[ -v "known_labels[${label}]" ]]; then
    echo "::error::Input manifests produce duplicate ${label_type} label '${label}'." >&2
    exit 1
  fi
  known_labels["${label}"]=true
}

# GitHub Actions requires a non-empty matrix, so use a skip entry when no jobs apply.
serialize_matrix() {
  if [[ $# -eq 0 ]]; then
    printf '%s' '{"include":[{"skip":true}]}'
  else
    printf '%s\n' "$@" | jq -sc '{include: .}'
  fi
}

# Normalise the repository-relative Terraform root so "." and "./" use no prefix.
root="${WORKING_DIR#./}"
root="${root%/}"
[[ ${root} == "." ]] && root=""
root_prefix="${root:+${root}/}"
shared_root="${SHARED_WORKING_DIRECTORY#./}"
shared_root="${shared_root%/}"
[[ ${shared_root} == "." ]] && shared_root=""
shared_root_prefix="${shared_root:+${shared_root}/}"

# Expand the configured path or glob and ignore non-deployable example manifests.
mapfile -t input_files < <(compgen -G "${root_prefix}${INPUT_FILE_PATTERN}" | sort)
deployable_input_files=()
for input_path in "${input_files[@]}"; do
  case "$(basename "${input_path}")" in
    example.yaml | example.yml) ;;
    *) deployable_input_files+=("${input_path}") ;;
  esac
done
input_files=("${deployable_input_files[@]}")

if [[ ${#input_files[@]} -eq 0 ]]; then
  if [[ ${ALLOW_EMPTY_MANIFESTS:-false} != true ]]; then
    echo "::error::No deployable Terraform input files match '${root_prefix}${INPUT_FILE_PATTERN}'." >&2
    exit 1
  fi
  echo "::warning::No deployable Terraform input files match '${root_prefix}${INPUT_FILE_PATTERN}'; plan matrices will be skipped."
fi

# A shared Terraform change affects every workload. Otherwise, a manifest change
# plans only that manifest's environments, including manifests outside the roots.
selected_input_files=("${input_files[@]}")
if [[ ${#input_files[@]} -gt 0 && ${VALIDATE_ALL_MANIFESTS:-false} != true && -n ${BASE_SHA:-} && -n ${HEAD_SHA:-} ]]; then
  repository_root="$(git rev-parse --show-toplevel)"
  repository_root="$(cd "${repository_root}" && pwd -P)"
  changed_paths="$(git diff --name-only "${BASE_SHA}" "${HEAD_SHA}")"
  mapfile -t changed_files <<<"${changed_paths}"
  shared_terraform_changed=false
  for changed_file in "${changed_files[@]}"; do
    case "${changed_file}" in
      "${root_prefix}"*.tf | "${root_prefix}"*.tf.json | "${root_prefix}".terraform.lock.hcl)
        shared_terraform_changed=true
        break
        ;;
    esac
    if [[ -n ${shared_root} ]]; then
      case "${changed_file}" in
        "${shared_root_prefix}"*.tf | "${shared_root_prefix}"*.tf.json | "${shared_root_prefix}".terraform.lock.hcl)
          shared_terraform_changed=true
          break
          ;;
      esac
    fi
  done

  if [[ ${shared_terraform_changed} == false ]]; then
    selected_input_files=()
    for input_path in "${input_files[@]}"; do
      input_file="${input_path#"${root_prefix}"}"
      repository_input_file="$(realpath -m --relative-to="${repository_root}" "${root_prefix}${input_file}")"
      for changed_file in "${changed_files[@]}"; do
        if [[ ${changed_file} == "${repository_input_file}" ]]; then
          selected_input_files+=("${input_path}")
          break
        fi
      done
    done
  fi
fi

# Build normal and optional shared-resource entries independently for their callers.
matrix_entries=()
shared_matrix_entries=()
declare -A labels=()
declare -A shared_labels=()
for input_path in "${selected_input_files[@]}"; do
  input_file="${input_path#"${root_prefix}"}"
  manifest_name="$(basename "${input_file}")"
  manifest_name="${manifest_name%.yaml}"
  manifest_name="${manifest_name%.yml}"

  # Read as JSON first, then reject missing, empty, or unsafe environment names.
  if ! environments_json="$(yq -o=json '.environments' "${input_path}")"; then
    echo "::error::Unable to read environments from '${input_file}'." >&2
    exit 1
  fi
  if ! jq -e 'type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]*$"))' \
    <<<"${environments_json}" >/dev/null; then
    echo "::error::'${input_file}' must define a non-empty environments list containing only letters, numbers, hyphens, and underscores." >&2
    exit 1
  fi

  # Sorting produces stable matrix ordering and selects a deterministic shared environment.
  mapfile -t environments < <(jq -r '.[]' <<<"${environments_json}" | sort -u)
  # Environment plans gate on the shared-resources state for their manifest, when one exists.
  shared_state_key=""
  if [[ -n ${SHARED_WORKING_DIRECTORY:-} ]]; then
    # Shared resources run once per manifest using its first sorted environment.
    environment="${environments[0]}"
    label="${manifest_name}-shared"
    require_unique_label shared_labels "${label}" "shared plan"
    state_key="$(expand_state_key "${SHARED_STATE_KEY:-}" '{request-key}.tfstate' "${label}" "${environment}")"
    shared_state_key="${state_key}"
    shared_input_file="$(realpath -m --relative-to="${shared_root:-.}" "${input_path}")"
    shared_matrix_entries+=("$(create_matrix_entry "${shared_input_file}" "${environment}" "${label}" "${state_key}" "")")
  fi

  # Every declared environment receives an independent Terraform plan entry.
  for environment in "${environments[@]}"; do
    label="${manifest_name}-${environment}"
    require_unique_label labels "${label}" "plan"
    state_key="$(expand_state_key "${STATE_KEY_TEMPLATE}" "" "${label}" "${environment}")"
    matrix_entries+=("$(create_matrix_entry "${input_file}" "${environment}" "${label}" "${state_key}" "${shared_state_key}")")
  done
done

if [[ ${#input_files[@]} -gt 0 && ${ENVIRONMENT_FILTER:-all} != "all" ]]; then
  filtered_entries=()
  for entry in "${matrix_entries[@]}"; do
    if jq -e --arg environment "${ENVIRONMENT_FILTER}" '.environment == $environment' <<<"${entry}" >/dev/null; then
      filtered_entries+=("${entry}")
    fi
  done
  if [[ ${#filtered_entries[@]} -eq 0 ]]; then
    echo "::error::The selected workload environment is not declared in the matched manifests." >&2
    exit 1
  fi
  matrix_entries=("${filtered_entries[@]}")
fi

# Serialize each collection as the GitHub Actions strategy.matrix include shape.
matrix="$(serialize_matrix "${matrix_entries[@]}")"
shared_matrix="$(serialize_matrix "${shared_matrix_entries[@]}")"

# Publish matrices and flags for downstream workflow jobs, then log their resolved values.
{
  echo "matrix=${matrix}"
  echo "has-environments=$([[ ${#matrix_entries[@]} -gt 0 ]] && echo true || echo false)"
  echo "shared-matrix=${shared_matrix}"
  echo "has-shared-resources=$([[ ${#shared_matrix_entries[@]} -gt 0 ]] && echo true || echo false)"
} | tee -a "${GITHUB_OUTPUT}"
echo "Resolved Terraform YAML environment matrix: ${matrix}"
echo "Resolved shared-resources matrix: ${shared_matrix}"
