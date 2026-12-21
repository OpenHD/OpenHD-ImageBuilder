#!/usr/bin/env bash
set -euo pipefail

firmware="${1:?X21 USB firmware ZIP is required}"
release="${2:?release identifier is required}"
[[ "$release" =~ ^[0-9]+\.[0-9]+-albatros-rc[0-9]+([.][0-9]+)?$ ]]
[[ "${firmware##*/}" == "firmware-x21b-$release-"*.zip ]]
unzip -tq "$firmware"
entries=$(unzip -Z1 "$firmware")
for file in MiniLoaderAll.bin parameter.txt boot.img rootfs.img ohd.img; do
  grep -Fx "output/firmware/$file" <<< "$entries" >/dev/null
done

endpoint=https://fra1.digitaloceanspaces.com
key="DevImages/$release/X21/firmware-x21b-$release.zip"
object="s3://openhd-images/$key"
aws --endpoint-url "$endpoint" s3 cp --only-show-errors --acl private \
  --content-type application/zip --cache-control no-cache "$firmware" "$object"
aws --endpoint-url "$endpoint" s3 cp --only-show-errors "$object" - |
  cmp "$firmware" -
status=$(curl --silent --show-error --head -H 'Cache-Control: no-cache' -o /dev/null \
  -w '%{http_code}' "$endpoint/openhd-images/$key")
[[ "$status" == 403 || "$status" == 404 ]]
printf 'Verified private X21 USB firmware %s SHA-256 %s\n' "$object" "$(sha256sum "$firmware" | cut -d ' ' -f 1)"
