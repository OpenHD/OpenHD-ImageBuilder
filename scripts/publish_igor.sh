#!/usr/bin/env bash
# Hands a built file to Igor: publish_igor.sh DEVICE image|update FILE
# Images are compressed first. Without IGOR_TOKEN nothing happens, so forks and older setups keep working.
set -euo pipefail
device="${1:?device slug, see https://igor.openhdfpv.org/api/devices}"
kind="${2:?image or update}"
file="${3:?file}"
if [[ -z "${IGOR_TOKEN:-}" ]]; then
  echo "::notice::IGOR_TOKEN is not set, ${file##*/} is not sent to Igor"
  exit 0
fi
export IGOR_URL="${IGOR_URL:-https://igor.openhdfpv.org}"
test -s "$file"
if [[ $kind == image && $file == *.img ]]; then
  # build.sh runs as root; xz needs to replace the file
  [[ -O "$file" ]] || sudo chown "$(id -u)" "$file"
  [[ -O "$(dirname "$file")" ]] || [[ -w "$(dirname "$file")" ]] || sudo chown "$(id -u)" "$(dirname "$file")"
  xz -T0 -6 -f "$file"
  file="$file.xz"
fi
bash "$(dirname "$0")/igor-publish.sh" --channel "${IGOR_CHANNEL:-nightly}" --version "${IGOR_VERSION:?run prepare_release.sh first}" \
  --device "$device" --kind "$kind" --name "OpenHD ${IGOR_VERSION}" -- "$file"
