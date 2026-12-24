#!/usr/bin/env bash
# Hands a built file to Igor: publish_igor.sh DEVICE image|update FILE
# Images are compressed first. Without IGOR_TOKEN a dev build is not sent, so forks and older setups keep working; a release stage fails.
set -euo pipefail
device="${1:?device slug, see https://igor.openhdfpv.org/api/devices}"
kind="${2:?image or update}"
file="${3:?file}"
if [[ -z "${IGOR_TOKEN:-}" ]]; then
  if [[ "${IGOR_CHANNEL:-nightly}" != nightly ]]; then
    echo "::error title=Not in Igor::IGOR_TOKEN is not set: ${file##*/} belongs to a release stage and cannot be sent to Igor"
    exit 1
  fi
  echo "::notice::IGOR_TOKEN is not set, ${file##*/} is not sent to Igor"
  exit 0
fi
# The jobs carry on when this fails, so the run has to say it
trap 'status=$?; [[ $status == 0 ]] || echo "::error title=Not in Igor::${file##*/} was built but not published to Igor (exit $status)"' EXIT
export IGOR_URL="${IGOR_URL:-https://igor.openhdfpv.org}"
test -s "$file"
if [[ $kind == image && $file == *.img ]]; then
  # build.sh runs as root; xz needs to replace the file
  # Group as well: xz keeps it, and warns with exit code 2 where it may not
  [[ -O "$file" && -G "$file" ]] || sudo chown "$(id -u):$(id -g)" "$file"
  [[ -O "$(dirname "$file")" ]] || [[ -w "$(dirname "$file")" ]] || sudo chown "$(id -u)" "$(dirname "$file")"
  xz -T0 -6 -f "$file"
  file="$file.xz"
fi
bash "$(dirname "$0")/igor-publish.sh" --channel "${IGOR_CHANNEL:-nightly}" --version "${IGOR_VERSION:?run prepare_release.sh first}" \
  --device "$device" --kind "$kind" --name "OpenHD ${IGOR_VERSION}" -- "$file"
