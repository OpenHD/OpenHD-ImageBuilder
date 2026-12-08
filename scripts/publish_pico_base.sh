#!/usr/bin/env bash
set -euo pipefail

target="${1:?Pico target is required}"
base="${2:?Verified base directory is required}"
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
for file in "${fields[@]:1}"; do
    upload "$base/$file" "$prefix/$commit/$file"
done
if [[ -f "$base/firmware.zip.sha256" ]]; then
    upload "$base/firmware.zip" "$prefix/$commit/$name-firmware.zip"
    upload "$base/firmware.zip.sha256" "$prefix/$commit/$name-firmware.zip.sha256"
fi
# Publish the discovery manifest only after the revision's files are present.
upload "$manifest" "$prefix/$name.json"
curl -fsS --retry 5 --retry-all-errors "$bucket/$name.json" |
    cmp "$manifest" -

# Only SDK-revision directories inside this target belong to this publisher.
# Keep the stable manifest and unrelated bucket objects outside this cleanup.
revisions=$(aws --endpoint-url "$endpoint" s3api list-objects-v2 \
    --bucket openhd-images --prefix "$object_prefix" --delimiter / \
    --query 'CommonPrefixes[].Prefix' --output json)
old_revisions=$(python3 - "$object_prefix" "$commit" "$revisions" <<'PY'
import json
import re
import sys

prefix, current, data = sys.argv[1:]
for key in json.loads(data) or []:
    if key.startswith(prefix):
        revision = key[len(prefix):].removesuffix('/')
        if re.fullmatch(r'[0-9a-f]{40}', revision) and revision != current:
            print(revision)
PY
)
if [[ -n "$old_revisions" ]]; then
    while IFS= read -r revision; do
        aws --endpoint-url "$endpoint" s3 rm --only-show-errors --recursive "$prefix/$revision/"
    done <<< "$old_revisions"
fi
