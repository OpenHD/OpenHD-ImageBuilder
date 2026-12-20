#!/usr/bin/env bash
# Sets the version written into the image and the name of its files. Run in the "Prepare" step of each image job.
# Without Igor (IGOR_RUN is not true) the name is IMAGE_RELEASE as it stands, e.g. 3.0-albatros-rc3. For Igor:
#   testing: exactly the version Igor asked for (a stage such as 3.0.0-rc1)
#   release: exactly the final version (3.0.0), rebuilt with the packages of the last release candidate
#   nightly: the version with -dev.<run number>, so dev images never look like a release
set -euo pipefail
: "${IMAGE_RELEASE:?}"
channel="${IGOR_CHANNEL:-nightly}"
if [[ "${IGOR_RUN:-false}" != true ]]; then
  [[ $channel == nightly ]] || { echo "Channel $channel needs a version from Igor" >&2; exit 1; }
  channel=fleetcontrol
fi
case "$channel" in
  fleetcontrol) version="$IMAGE_RELEASE" ;;
  testing|release) version="$IMAGE_RELEASE" ;;
  nightly) version="${IMAGE_RELEASE}-dev.${GITHUB_RUN_NUMBER:-0}" ;;
  *) echo "Unknown channel $channel" >&2; exit 1 ;;
esac
if [[ $channel == @(testing|release) && -z ${IMAGE_COMPONENTS:-} ]]; then
  echo "::warning::$channel build without components: the images get the newest packages, not those of a tested run"
fi
[[ $version =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "Bad version $version" >&2; exit 1; }
# OpenHD reports the release to QOpenHD as a read-only setting of at most 15 characters, and leaves out longer ones
if (( ${#version} > 15 )); then
  echo "::warning::Version $version is longer than 15 characters; QOpenHD will not show it"
fi
printf 'OpenHD-%s\n' "$version" > last.release
{
  echo "IGOR_VERSION=$version"
  echo "DT=${version}-$(date -u +'%Y-%m-%d-%H-%M-%S')"
} >> "${GITHUB_ENV:-/dev/stdout}"
echo "Image version: OpenHD-$version ($channel)"
