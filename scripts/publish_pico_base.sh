#!/usr/bin/env bash
set -euo pipefail

target="${1:?Pico target is required}"
base="${2:?Verified base directory is required}"
needs_upload="${3:-true}"
: "${AWS_ACCESS_KEY_ID:?OpenHD Spaces access key is required}"
: "${AWS_SECRET_ACCESS_KEY:?OpenHD Spaces secret key is required}"

[[ "$target" =~ ^luckfox-pico-[a-z0-9-]+$ ]]
name="openhd-base-${target}"
manifest="$base/$name.json"
readarray -t fields < <(python3 - "$manifest" "$target" <<'PY'
import json
from pathlib import Path
import re
import sys

manifest = json.loads(Path(sys.argv[1]).read_text())
assert manifest['target'] == sys.argv[2]
assert re.fullmatch(r'[0-9a-f]{40}', manifest['sdk_commit'])
print(manifest['sdk_commit'])
for key in ('image', 'rootfs_seed'):
    if filename := manifest.get(key):
        assert Path(filename).name == filename
        print(filename)
PY
)
test "${#fields[@]}" -ge 2
commit="${fields[0]}"
endpoint=https://fra1.digitaloceanspaces.com
bucket="$endpoint/openhd-images/BaseImages/Pico/$target"
object_prefix="BaseImages/Pico/$target/"
prefix="s3://openhd-images/${object_prefix%/}"
upload() {
    aws --endpoint-url "$endpoint" s3 cp --only-show-errors --acl public-read "$1" "$2"
}
if [[ "$needs_upload" == true ]]; then
    for file in "${fields[@]:1}"; do
        upload "$base/$file" "$prefix/$commit/$file"
    done
    if [[ -f "$base/firmware.zip.sha256" ]]; then
        upload "$base/firmware.zip" "$prefix/$commit/$name-firmware.zip"
        upload "$base/firmware.zip.sha256" "$prefix/$commit/$name-firmware.zip.sha256"
    fi
    # Publish the discovery manifest only after the revision's files are present.
    upload "$manifest" "$prefix/$name.json"
fi
curl -fsS --retry 5 --retry-all-errors "$bucket/$name.json" |
    cmp "$manifest" -

# Spaces keeps hidden object versions. Remove those explicitly as well as
# older revisions, once the new manifest is publicly readable.
versions=$(aws --endpoint-url "$endpoint" s3api list-object-versions \
    --bucket openhd-images --prefix "$object_prefix" --output json)
old_versions=$(python3 - "$object_prefix" "$commit" "$name.json" "$versions" <<'PY'
import json
import re
import sys

prefix, current, manifest, data = sys.argv[1:]
inventory = json.loads(data)
for group in ('Versions', 'DeleteMarkers'):
    for item in inventory.get(group, []):
        key = item['Key']
        if not key.startswith(prefix):
            continue
        relative = key[len(prefix):]
        if relative == manifest:
            keep = item['IsLatest'] and group == 'Versions'
        else:
            match = re.fullmatch(r'([0-9a-f]{40})/[^/]+', relative)
            if not match:
                continue
            keep = match[1] == current and item['IsLatest'] and group == 'Versions'
        if not keep:
            print(key, item['VersionId'], sep='\t')
PY
)
if [[ -n "$old_versions" ]]; then
    while IFS=$'\t' read -r key version; do
        aws --endpoint-url "$endpoint" s3api delete-object \
            --bucket openhd-images --key "$key" --version-id "$version" >/dev/null
    done <<< "$old_versions"
fi
printf 'Verified retention for %s at SDK %s\n' "$target" "$commit"
