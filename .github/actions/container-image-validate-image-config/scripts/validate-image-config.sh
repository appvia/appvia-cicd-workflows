#!/usr/bin/env bash
set -euo pipefail
status=0

for f in build_manifests/*.yml; do
  echo "Validating $f"
  if ! pipx run "check-jsonschema==${CHECK_JSONSCHEMA_VERSION}" --schemafile build_manifests/schema.json "$f"; then
    status=1
  fi
done

seen_dirs="$(mktemp)"

for manifest in build_manifests/*.yml; do
  id="$(basename "$manifest" .yml)"
  dockerfile_dir="$(yq -r '.dockerfile_dir' "$manifest")"
  dockerfile="${dockerfile_dir}/Dockerfile"
  echo "$dockerfile_dir" >> "$seen_dirs"

  if [ ! -f "$dockerfile" ]; then
    echo "::error::${id} declares dockerfile_dir $dockerfile_dir in $manifest but $dockerfile doesn't exist"
    status=1
  else
    echo "Linting $dockerfile"
    cfg="$(yq -r '.scan.hadolint_waiver_file // ""' "$manifest")"
    if [ -n "$cfg" ]; then
      if ! hadolint --config "$cfg" "$dockerfile"; then
        status=1
      fi
    else
      if ! hadolint "$dockerfile"; then
        status=1
      fi
    fi
  fi

  while IFS= read -r t; do
    f="tests/$t"
    if [ ! -f "$f" ]; then
      echo "::error::${id} references tests/$t in $manifest but that file doesn't exist"
      status=1
    fi
  done < <(yq -r '.tests[]' "$manifest")

  trivy_waiver="$(yq -r '.scan.trivy_waiver_file // ""' "$manifest")"
  if [ -n "$trivy_waiver" ]; then
    if [ ! -f "$trivy_waiver" ]; then
      echo "::error::${id} references scan.trivy_waiver_file $trivy_waiver in $manifest but that file doesn't exist"
      status=1
    else
      while IFS= read -r line; do
        trimmed="$(echo "$line" | sed -e 's/^[[:space:]]*//')"
        [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
        if ! [[ "$trimmed" =~ exp:([0-9]{4}-[0-9]{2}-[0-9]{2}) ]]; then
          echo "::error::${trivy_waiver} has a waiver entry with no exp: date: ${line}"
          status=1
          continue
        fi
        exp_date="${BASH_REMATCH[1]}"
        # The regex above only checks shape (digit groups in the right places) — an
        # impossible date (2024-02-30) or a long-past date would both match it. `date -d`
        # rejects the former; comparing against today's date catches the latter, so an
        # expired or malformed waiver no longer silently keeps suppressing findings forever.
        if ! date -u -d "$exp_date" >/dev/null 2>&1; then
          echo "::error::${trivy_waiver} has a waiver entry with an invalid exp: date: ${line}"
          status=1
        elif [[ "$exp_date" < "$(date -u +%Y-%m-%d)" ]]; then
          echo "::error::${trivy_waiver} has a waiver entry that expired on ${exp_date}: ${line}"
          status=1
        fi
      done < "$trivy_waiver"
    fi
  fi

  hadolint_waiver="$(yq -r '.scan.hadolint_waiver_file // ""' "$manifest")"
  if [ -n "$hadolint_waiver" ] && [ ! -f "$hadolint_waiver" ]; then
    echo "::error::${id} references scan.hadolint_waiver_file $hadolint_waiver in $manifest but that file doesn't exist"
    status=1
  fi
done

duplicates="$(sort "$seen_dirs" | uniq -d)"
if [ -n "$duplicates" ]; then
  while IFS= read -r d; do
    echo "::error::dockerfile_dir '$d' is declared by more than one manifest"
    status=1
  done <<< "$duplicates"
fi

for d in docker/*/; do
  dir="${d%/}"
  if ! grep -qxF "$dir" "$seen_dirs"; then
    echo "::error::$dir exists under docker/ but isn't any manifest's dockerfile_dir"
    status=1
  fi
done

rm -f "$seen_dirs"

exit "$status"
