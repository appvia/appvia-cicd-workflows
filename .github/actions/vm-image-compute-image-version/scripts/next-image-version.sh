#!/usr/bin/env bash
# Computes the next Shared Image Gallery version for one image:
#   <major>.<minor>.<YYYYMMDD><NN>
# major/minor are manually controlled (each build's version.major/
# minor in build_manifests/) — this script only ever generates the patch. NN is a daily
# sequence (01-99) so multiple builds of the same image on the same day
# still get distinct, sortable versions; it resets to 01 whenever the date
# or the major/minor line changes. Requires: az cli.
#
# Usage: next-image-version.sh <gallery-resource-group> <gallery-name> <image-definition> <major> <minor>
set -euo pipefail

GALLERY_RG="$1"
GALLERY_NAME="$2"
IMAGE_DEFINITION="$3"
MAJOR="$4"
MINOR="$5"

TODAY="$(date -u +%Y%m%d)"
PREFIX="${MAJOR}.${MINOR}.${TODAY}"

existing_today="$(az sig image-version list \
  --resource-group "$GALLERY_RG" --gallery-name "$GALLERY_NAME" \
  --gallery-image-definition "$IMAGE_DEFINITION" \
  --query "[?starts_with(name, '${PREFIX}')].name" -o tsv 2>/dev/null || true)"

max_seq=0
while IFS= read -r name; do
  [[ -z "$name" ]] && continue
  seq="${name#"$PREFIX"}" # the trailing NN after <major>.<minor>.<YYYYMMDD>
  seq=$((10#$seq))        # force base-10 — bash treats a leading zero as octal otherwise
  ((seq > max_seq)) && max_seq=$seq
done <<<"$existing_today"

next_seq=$((max_seq + 1))
if ((next_seq > 99)); then
  echo "::error::More than 99 builds of ${IMAGE_DEFINITION} today (${TODAY}) — daily patch sequence exhausted." >&2
  exit 1
fi

version="${PREFIX}$(printf '%02d' "$next_seq")"
echo "$version"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "version=${version}" >>"$GITHUB_OUTPUT"
fi
