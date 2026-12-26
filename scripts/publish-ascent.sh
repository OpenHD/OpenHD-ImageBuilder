#!/usr/bin/env bash
# Only run in the publishing job with the pinned Igor client checked out.
set -euo pipefail
artifact=${1:?expected image}
case "${artifact##*/}" in
  Ascent_H_Sky_18_21_10.img)
    family=air
    board="Ascent Lite+ 472"
    format=update
    title="$board USB"
    summary="Air unit only. Internal flash, H_Sky 18.21.10. Keep powered and cooled."
    ;;
  OpenHD-Ascent-VRX-Pro-5.10.198-ArtLink-caddx.img.xz|OpenHD-Ascent-VRX-Pro-5.10.198-ArtLink-x21.img.xz)
    profile=${artifact%.img.xz}
    profile=${profile##*-}
    family=sd-$profile
    # Keep the immutable Igor base separate from the rolling SD image.
    cp "$artifact" "OpenHD-Ascent-VRX-Pro-5.10.198-ArtLink-RC4-$profile.img.xz"
    artifact="OpenHD-Ascent-VRX-Pro-5.10.198-ArtLink-RC4-$profile.img.xz"
    board="Ascent VRX Pro SD"
    format=image
    title="Ascent VRX Pro microSD ($profile)"
    summary="RK3568 receiver, Linux 5.10.198, OpenHD and QOpenHD. Generic $profile radio profile. Pair after boot."
    ;;
  *) exit 2 ;;
esac
expected=$(sha256sum <"$artifact" | cut -d' ' -f1)
# Igor requires filenames to be unique across releases. A new build of
# this same nightly replaces the previous file only after validation.
# The pinned client leaves Igor's publish response in $answer.
source igor/ci/igor-publish.sh --channel nightly --version "3.0.0-rc4.ascent-$family.1" \
  --category "$board" --kind "$format" --init-format none --name "OpenHD RC4 · $title" --description "$summary" "$artifact"
file_id=$(jq -er --arg hash "$expected" --arg filename "${artifact##*/}" '
  select(.channel == "NIGHTLY" and .status == "PUBLISHED") | .files[] |
  select(.filename == $filename and .sha256 == $hash and .trashed != true) | .id' <<<"$answer")
[[ $file_id =~ ^[0-9a-f-]{36}$ ]]
# Follow the same redirect the tester sees, without passing publisher credentials.
actual=$(curl --proto '=https' --proto-redir '=https' --retry 3 --retry-all-errors --max-time 600 -fsSL \
  "$IGOR_URL/download/file/$file_id/${artifact##*/}" -o "$RUNNER_TEMP/igor-readback" &&
  sha256sum <"$RUNNER_TEMP/igor-readback" | cut -d' ' -f1)
test "$actual" = "$expected"
echo "::notice title=Verified Igor file::$file_id ${artifact##*/} $expected"
printf 'Verified Igor nightly download for %s (%s)\n' "$title" "$expected" >>"$GITHUB_STEP_SUMMARY"
