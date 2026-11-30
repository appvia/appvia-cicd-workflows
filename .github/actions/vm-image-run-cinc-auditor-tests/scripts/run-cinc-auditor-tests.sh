#!/usr/bin/env bash
set -euo pipefail

if ! jq -e 'type == "array" and length > 0' <<<"$CINC_TESTS_JSON" >/dev/null 2>&1; then
  echo "::error::cinc_tests must be a non-empty JSON array"
  exit 1
fi

mkdir -p "$RESULTS_DIRECTORY"
profile_temp_dirs=()
cleanup() {
  for directory in "${profile_temp_dirs[@]}"; do
    rm -rf -- "$directory"
  done
}
trap cleanup EXIT

target_flags=()
if [[ "$OS_FAMILY" == "windows" ]]; then
  target="winrm://${ADMIN_USERNAME}@${HOST}"
  target_flags+=(--password "$ADMIN_PASSWORD" --winrm-transport negotiate --ssl --self-signed)
else
  target="ssh://${ADMIN_USERNAME}@${HOST}"
  target_flags+=(--key_files "$HOME/.ssh/id_rsa" --sudo)
fi

overall_result=pass
test_count="$(jq -r 'length' <<<"$CINC_TESTS_JSON")"
for ((index = 0; index < test_count; index++)); do
  test_json="$(jq -c ".[$index]" <<<"$CINC_TESTS_JSON")"
  local_profile_path="$(jq -r '.profile.local_profile_path // empty' <<<"$test_json")"
  remote_profile_key="$(jq -r '.profile.remote_profile_key // empty' <<<"$test_json")"
  inputs_file="$(jq -r '.inputs_file // empty' <<<"$test_json")"
  waiver_file="$(jq -r '.waiver_file // empty' <<<"$test_json")"
  result_file="$RESULTS_DIRECTORY/cinc-auditor-$(printf '%02d' "$((index + 1))").json"

  if [[ -n "$local_profile_path" && -n "$remote_profile_key" ]] || [[ -z "$local_profile_path" && -z "$remote_profile_key" ]]; then
    echo "::error::Cinc test $((index + 1)) must specify exactly one local_profile_path or remote_profile_key"
    exit 1
  fi

  if [[ -n "$local_profile_path" ]]; then
    if ! [[ "$local_profile_path" =~ ^cinc-auditor/profiles/[^/]+$ ]] || [[ ! -d "$local_profile_path" ]]; then
      echo "::error::Cinc Auditor local profile path is invalid or missing: $local_profile_path"
      exit 1
    fi
    profile_symlinks="$(find "$local_profile_path" -type l -print -quit)"
    if [[ -L cinc-auditor || -L cinc-auditor/profiles || -n "$profile_symlinks" ]]; then
      echo "::error::Cinc Auditor local profiles must not contain or traverse symlinks: $local_profile_path"
      exit 1
    fi
    profile="$local_profile_path"
    label="$local_profile_path"
  else
    if ! [[ "$remote_profile_key" =~ ^[A-Za-z0-9._/-]+$ ]] || [[ ! -f "$PROFILE_SOURCES_FILE" ]]; then
      echo "::error::Cinc Auditor remote profile key or profile source registry is invalid"
      exit 1
    fi

    profile_source="$(PROFILE_KEY="$remote_profile_key" yq -r '.profiles[strenv(PROFILE_KEY)].source // ""' "$PROFILE_SOURCES_FILE")"
    profile_ref="$(PROFILE_KEY="$remote_profile_key" yq -r '.profiles[strenv(PROFILE_KEY)].ref // ""' "$PROFILE_SOURCES_FILE")"
    if [[ -z "$profile_source" || ! "$profile_ref" =~ ^[0-9a-f]{40}$ ]]; then
      echo "::error::Cinc Auditor remote profile is missing or not pinned to a commit SHA: $remote_profile_key"
      exit 1
    fi

    profile="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/cinc-profile.XXXXXX")"
    profile_temp_dirs+=("$profile")
    git clone --quiet "$profile_source" "$profile"
    git -C "$profile" checkout --quiet "$profile_ref"
    label="$remote_profile_key"
  fi

  profile_input_flags=()
  if [[ -n "$inputs_file" ]]; then
    if ! [[ "$inputs_file" =~ ^cinc-auditor/inputs/[^/]+\.ya?ml$ ]] || [[ ! -f "$inputs_file" ]]; then
      echo "::error::Cinc Auditor inputs file is invalid or missing: $inputs_file"
      exit 1
    fi
    profile_input_flags+=(--input-file "$inputs_file")
  fi

  waiver_flags=()
  if [[ -n "$waiver_file" ]]; then
    if ! [[ "$waiver_file" =~ ^cinc-auditor/waivers/[^/]+\.ya?ml$ ]] || [[ ! -f "$waiver_file" ]]; then
      echo "::error::Cinc Auditor waiver file is invalid or missing: $waiver_file"
      exit 1
    fi
    waiver_flags+=(--waiver-file "$waiver_file")
  fi

  echo "Running Cinc Auditor test $((index + 1))/$test_count: $label"
  set +e
  cinc-auditor exec "$profile" -t "$target" "${target_flags[@]}" "${waiver_flags[@]}" "${profile_input_flags[@]}" --reporter cli "json:${result_file}"
  cinc_exit=$?
  set -e

  if [[ $cinc_exit -eq 100 ]]; then
    overall_result=fail
  elif [[ $cinc_exit -ne 0 && $cinc_exit -ne 101 ]]; then
    echo "::error::Cinc Auditor could not execute profile '$label' (exit ${cinc_exit})"
    overall_result=fail
  fi
done

echo "result=${overall_result}" >>"$GITHUB_OUTPUT"
if [[ "$overall_result" == "fail" ]]; then
  echo "::error::One or more Cinc Auditor tests failed"
  exit 1
fi
