# Report errors through the workflow UI without printing secret contents.
image_build_secret_error() {
  printf '::error::%s\n' "$1" >&2
  exit 1
}

# Require the expected object shape, valid uppercase names, and no duplicates.
image_build_validate_secret_allowlist() {
  local secret_allowlist_json="$1"

  if ! jq -e '
    def valid_names:
      type == "array" and
      all(.[]; type == "string" and test("^[A-Z_][A-Z0-9_]*$"));

    if type != "object" then false
    else
      (keys - ["required", "optional"] | length == 0)
      and ((if has("required") then .required else [] end) | valid_names)
      and ((if has("optional") then .optional else [] end) | valid_names)
      and (
        ((if has("required") then .required else [] end)
          + (if has("optional") then .optional else [] end)) as $names
        | ($names | unique | length) == ($names | length)
      )
    end
  ' >/dev/null 2>&1 <<<"$secret_allowlist_json"; then
    image_build_secret_error "Invalid secret allowlist: use unique uppercase names in required/optional arrays."
  fi
}

# Prevent secret names from replacing reserved process or runner variables.
image_build_validate_secret_names() {
  local secret_allowlist_json="$1"
  local name

  while IFS= read -r name; do
    case "$name" in
      PATH | HOME | USER | LOGNAME | SHELL | ENV | IFS | CDPATH | TMP | TEMP | TMPDIR | COMSPEC | SYSTEMROOT | PATHEXT | \
      HTTP_PROXY | HTTPS_PROXY | ALL_PROXY | NO_PROXY | \
      GITHUB_* | RUNNER_* | ACTIONS_* | INPUT_* | PACKER_* | PKR_* | ANSIBLE_* | AZURE_* | ARM_* | \
      LD_* | DYLD_* | PYTHON* | BASH* | SHELLOPT* | NODE_* | NPM_* | GIT_* | SSL_* | OPENSSL_* | IMAGE_BUILD_*)
        image_build_secret_error "Reserved secret destination: $name." ;;
    esac

    if declare -p "$name" >/dev/null 2>&1; then
      image_build_secret_error "Reserved secret destination: $name."
    fi
  done < <(jq -br '(.required // [])[], (.optional // [])[]' <<<"$secret_allowlist_json")
}

# Find ANSIBLE_SECRET_<name> regardless of case; fail if multiple keys match, then apply required/optional rules.
image_build_select_one_ansible_secret() {
  local all_github_secrets_json="$1"
  local name="$2"
  local requirement="$3"

  jq -bce --arg name "$name" --arg requirement "$requirement" '
    [
      to_entries[]
      | select((.key | ascii_upcase) == ("ANSIBLE_SECRET_" + $name))
    ] as $matches
    | if ($matches | length) > 1 then
        error("Case-colliding source names")
      elif ($matches | length) == 0 then
        if $requirement == "required" then error("Missing required value")
        else {} end
      elif ($matches[0].value | type) != "string" then
        error("Value must be a string")
      elif ($matches[0].value | contains("\u0000")) then
        error("Value contains NUL")
      elif $matches[0].value == "" then
        if $requirement == "required" then error("Required value is empty")
        else {} end
      else
        {($name): $matches[0].value}
      end
  ' 2>/dev/null <<<"$all_github_secrets_json"
}

# Add approved name/value pairs to the in-memory JSON map; the export function later reads it to set build variables.
image_build_add_selected_ansible_secret() {
  local all_github_secrets_json="$1"
  local name="$2"
  local requirement="$3"
  local secret_fragment

  if ! secret_fragment="$(
    image_build_select_one_ansible_secret \
      "$all_github_secrets_json" "$name" "$requirement"
  )"; then
    image_build_secret_error "Missing or invalid $requirement Ansible secret; check the image secret configuration."
  fi

  # Merge JSON in memory so secret values never travel through argv or a temporary file.
  if ! IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON="$(
    jq -bcs '.[0] * .[1]' 2>/dev/null \
      <<<"$IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON"$'\n'"$secret_fragment"
  )"; then
    image_build_secret_error "Could not combine selected Ansible secrets."
  fi
}

# Validate inputs and collect only values named in the required/optional allowlist.
image_build_prepare_ansible_secrets() {
  local all_github_secrets_json="$1"
  local secret_allowlist_json="$2"
  local requirement
  local name

  if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$all_github_secrets_json"; then
    image_build_secret_error "GitHub secrets input must be a JSON object."
  fi

  image_build_validate_secret_allowlist "$secret_allowlist_json"
  image_build_validate_secret_names "$secret_allowlist_json"
  IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON='{}'

  # Required and optional lists share selection logic but have different missing-value rules.
  for requirement in required optional; do
    while IFS= read -r name; do
      image_build_add_selected_ansible_secret \
        "$all_github_secrets_json" "$name" "$requirement"
    done < <(
      jq -br --arg requirement "$requirement" \
        'if has($requirement) then .[$requirement][] else empty end' \
        <<<"$secret_allowlist_json"
    )
  done
}

# Mask values for Actions logs, then export them for the Packer build process.
image_build_mask_and_export_ansible_secrets() {
  local name
  local value
  local masked_value

  # Read through a NUL terminator instead of a newline, so multiline values and trailing newlines stay intact.
  # NUL cannot be stored in an environment variable, so selection rejects values containing it.
  while IFS= read -r name; do
    IFS= read -r -d '' value < <(
      jq -bj --arg name "$name" '.[$name], "\u0000"' \
        <<<"$IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON"
    )
    masked_value="${value//%/%25}"
    masked_value="${masked_value//$'\r'/%0D}"
    masked_value="${masked_value//$'\n'/%0A}"
    # Escape workflow-command control characters before registering the value for log masking.
    printf '::add-mask::%s\n' "$masked_value"
    printf -v "$name" '%s' "$value"
  done < <(jq -br 'keys[]' <<<"$IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON")

  # Export only after masking, immediately before Packer build is launched.
  while IFS= read -r name; do
    export "$name"
  done < <(jq -br 'keys[]' <<<"$IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON")

  # Drop the temporary JSON and plaintext shell copies once their environment exports are set.
  unset IMAGE_BUILD_SELECTED_ANSIBLE_SECRETS_JSON value masked_value
}
