#!/usr/bin/env bash
# Sets the version written into the image and the name of its files. Run in the "Prepare" step of each image job.
#   testing: exactly the version Igor asked for (a stage such as 3.0.0-rc1)
#   release: exactly the final version (3.0.0), rebuilt with the packages of the last release candidate
#   nightly: the version with -dev.<run number>, so dev images never look like a release
set -euo pipefail
: "${IMAGE_RELEASE:?}"
channel="${IGOR_CHANNEL:-nightly}"
case "$channel" in
  testing|release) version="$IMAGE_RELEASE" ;;
  nightly) version="${IMAGE_RELEASE}-dev.${GITHUB_RUN_NUMBER:-0}" ;;
  *) echo "Unknown channel $channel" >&2; exit 1 ;;
esac
if [[ $channel != nightly && -z ${IMAGE_COMPONENTS:-} ]]; then
  echo "::warning::$channel build without components: the images get the newest packages, not those of a tested run"
fi
[[ $version =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "Bad version $version" >&2; exit 1; }
# OpenHD reports the release to QOpenHD as a read-only setting of at most 15 characters
if (( ${#version} > 15 )); then
  echo "::warning::Version $version is longer than 15 characters; OpenHD shows it cut to ${version:0:15}"
fi
printf 'OpenHD-%s\n' "$version" > last.release
{
  echo "IGOR_VERSION=$version"
  echo "DT=${version}-$(date -u +'%Y-%m-%d-%H-%M-%S')"
} >> "${GITHUB_ENV:-/dev/stdout}"
echo "Image version: OpenHD-$version ($channel)"
