#!/usr/bin/env bash
set -euo pipefail

firmware="${1:?X21 USB firmware ZIP is required}"
release="${2:?release identifier is required}"
[[ "$release" =~ ^[0-9]+\.[0-9]+-albatros-rc[0-9]+$ ]]
[[ "${firmware##*/}" == "firmware-x21b-$release-"*.zip ]]
unzip -tq "$firmware"
entries=$(unzip -Z1 "$firmware")
for file in MiniLoaderAll.bin parameter.txt boot.img rootfs.img ohd.img; do
  grep -Fx "output/firmware/$file" <<< "$entries" >/dev/null
done

endpoint=https://fra1.digitaloceanspaces.com
key="DevImages/$release/X21/firmware-x21b-$release.zip"
aws --endpoint-url "$endpoint" s3 cp --only-show-errors --acl public-read \
  --content-type application/zip --cache-control no-cache "$firmware" "s3://openhd-images/$key"
url="$endpoint/openhd-images/$key"
curl --fail --silent --show-error --retry 5 --retry-all-errors "$url" |
  cmp "$firmware" -
printf 'Verified X21 USB firmware %s SHA-256 %s\n' "$url" "$(sha256sum "$firmware" | cut -d ' ' -f 1)"

# Publish the catalog pointer only after the firmware download has been verified.
catalog=$(mktemp)
trap 'rm -f -- "$catalog"' EXIT
jq -n --arg release "$release" --arg url "$url" \
  --argjson size "$(stat -c '%s' "$firmware")" \
  '{release: $release, url: $url, size_in_bytes: $size}' > "$catalog"
catalog_key=DevImages/X21/catalog.json
aws --endpoint-url "$endpoint" s3 cp --only-show-errors --acl public-read \
  --content-type application/json --cache-control no-cache "$catalog" "s3://openhd-images/$catalog_key"
curl --fail --silent --show-error --retry 5 --retry-all-errors "$endpoint/openhd-images/$catalog_key" |
  cmp "$catalog" -
