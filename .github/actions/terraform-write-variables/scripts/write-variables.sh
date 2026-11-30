#!/usr/bin/env bash
# Pass Terraform input variables from a serialised GitHub context (toJSON(secrets) or toJSON(vars))
# through to Terraform, via two mechanisms:
#
#   1. Every TF_VAR_* entry is mapped onto the job environment. Terraform reads input variables
#      from TF_VAR_<name>, matching <name> case-sensitively against the variable name. GitHub
#      upper-cases secret and variable names, so each entry is exported as supplied and also with
#      a lower-case remainder, reaching conventional snake_case variables. Complex types work
#      too: Terraform parses a JSON-encoded value for list, map and object variables.
#   2. The TERRAFORM_VARIABLES_JSON entry, if present, is materialised as an auto-loaded
#      tfvars.json file named by FILE_NAME. .auto.tfvars.json rather than an explicit -var-file so
#      plan, apply, destroy and drift all pick it up without threading another argument through
#      terraform-exec. Terraform loads auto files before explicit -var-file arguments, so a
#      committed environments/<env>.tfvars still wins. Auto files are loaded in lexical order
#      and the last one wins, hence the numeric prefixes callers use (10-github-variables, then
#      20-github-secrets). Both beat TF_VAR_* environment variables, which have the lowest
#      precedence in Terraform.
#
# MASK_VALUES=true registers every value as a log mask and is meant for secrets. Only variable
# names are ever logged. Outputs: exported (TF_VAR_* names) and file (file name written, if any).
set -euo pipefail

target="${WORKING_DIR}/${FILE_NAME}"

if [[ ${FILE_NAME} != *.auto.tfvars.json || ${FILE_NAME} == */* || ${FILE_NAME} =~ [[:space:]] ]]; then
  echo "::error::file-name must be a plain file name without whitespace, ending in .auto.tfvars.json, got '${FILE_NAME}'."
  exit 1
fi

mask() {
  if [[ ${MASK_VALUES,,} == "true" && -n $1 ]]; then
    echo "::add-mask::$1"
  fi
}

if [[ -z ${CONTEXT_JSON//[[:space:]]/} ]]; then
  echo "No variables context supplied; nothing to export."
  echo "exported=" >>"${GITHUB_OUTPUT}"
  echo "file=" >>"${GITHUB_OUTPUT}"
  exit 0
fi

if ! jq -e 'type == "object"' <<<"${CONTEXT_JSON}" >/dev/null 2>&1; then
  echo "::error::The variables-json input is not a JSON object. Pass \${{ toJSON(secrets) }} or \${{ toJSON(vars) }}."
  exit 1
fi

# GITHUB_TOKEN is always present in the secrets context and is never a Terraform variable. The
# others cannot collide with the TF_VAR_ prefix, but are listed so the intent is explicit.
is_reserved() {
  case "$1" in
  GITHUB_TOKEN | TF_PLAN_ENCRYPTION_KEY | TERRAFORM_VARIABLES_JSON) return 0 ;;
  *) return 1 ;;
  esac
}

# --- 1. Export TF_VAR_* entries onto the job environment -------------------------------------

exported=()

emit() {
  local name="$1" value="$2" delimiter

  # A random delimiter that is verified absent from the value, so a value containing a plausible
  # marker cannot terminate the heredoc early and inject arbitrary environment variables.
  delimiter="EOF_$(openssl rand -hex 16)"
  while [[ ${value} == *"${delimiter}"* ]]; do
    delimiter="EOF_$(openssl rand -hex 16)"
  done

  {
    printf '%s<<%s\n' "${name}" "${delimiter}"
    printf '%s\n' "${value}"
    printf '%s\n' "${delimiter}"
  } >>"${GITHUB_ENV}"

  exported+=("${name}")
}

while IFS= read -r key; do
  [[ ${key} == TF_VAR_* ]] || continue
  if is_reserved "${key}"; then
    continue
  fi

  value="$(jq -r --arg k "${key}" '.[$k]' <<<"${CONTEXT_JSON}")"
  if [[ -z ${value} ]]; then
    echo "::warning::'${key}' is empty and was skipped."
    continue
  fi

  mask "${value}"
  emit "${key}" "${value}"

  # GitHub stores secret and variable names in upper case, so TF_VAR_db_password arrives as
  # TF_VAR_DB_PASSWORD. Terraform matches the remainder case-sensitively, so also export the
  # lower-case form to reach conventional snake_case variables.
  lower_key="TF_VAR_${key#TF_VAR_}"
  lower_key="${lower_key,,}"
  lower_key="TF_VAR_${lower_key#tf_var_}"
  if [[ ${lower_key} != "${key}" ]]; then
    emit "${lower_key}" "${value}"
  fi
done < <(jq -r 'keys_unsorted[]' <<<"${CONTEXT_JSON}")

if [[ ${#exported[@]} -eq 0 ]]; then
  echo "No TF_VAR_* entries found."
else
  echo "Exported ${#exported[@]} Terraform variable(s):"
  printf '  %s\n' "${exported[@]}"
fi
echo "exported=${exported[*]}" >>"${GITHUB_OUTPUT}"

# --- 2. Write TERRAFORM_VARIABLES_JSON to an auto-loaded tfvars file ------------------------

VARIABLES_JSON="$(jq -r '.TERRAFORM_VARIABLES_JSON // empty' <<<"${CONTEXT_JSON}")"

if [[ -z "${VARIABLES_JSON//[[:space:]]/}" ]]; then
  echo "No Terraform variables JSON supplied; skipping tfvars file."
  echo "file=" >>"${GITHUB_OUTPUT}"
else
  # Fail here rather than inside terraform: malformed JSON surfaces as an unhelpful parse error.
  if ! jq -e 'type == "object"' <<<"${VARIABLES_JSON}" >/dev/null 2>&1; then
    echo "::error::TERRAFORM_VARIABLES_JSON is not a valid JSON object."
    exit 1
  fi

  # Mask before anything else touches the values: a mask registered after a value has already been
  # printed does not retroactively redact it. Recurse into nested objects and arrays so a password
  # buried inside a map is covered too. Booleans and numbers are skipped deliberately — masking
  # "true" or "0" would redact unrelated log output.
  while IFS= read -r value; do
    mask "${value}"
  done < <(jq -r '[.. | strings] | unique[]' <<<"${VARIABLES_JSON}")

  # The file may hold secrets in plaintext for the rest of the job, so keep it owner-readable and make
  # sure the workflow deletes it once Terraform has run.
  umask 077
  printf '%s' "${VARIABLES_JSON}" >"${target}"
  echo "Wrote $(jq -r 'keys | join(", ")' "${target}") to ${target}"
  echo "file=${FILE_NAME}" >>"${GITHUB_OUTPUT}"
fi
