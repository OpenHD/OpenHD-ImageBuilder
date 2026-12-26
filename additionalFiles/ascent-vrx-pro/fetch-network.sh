#!/bin/bash
set -euo pipefail
out=${1:?inputs}
dir=$(dirname "$0")
mkdir -p "$out"
while read -r sha path; do
    file="$out/${path##*/}"
    repo=deb.debian.org/debian
    if [[ $path == pool/updates/* ]]; then repo=archive.debian.org/debian-security; fi
    curl -fsSL --retry 4 "https://$repo/$path" -o "$file"
    echo "$sha  $file" | sha256sum -c -
done <"$dir/network-packages"
# The 5.10 kernel requires the module from the matching Caddx release.
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
curl -fsSL --retry 4 --max-time 300 'https://drive.usercontent.google.com/download?id=1_IXl5OaJPVny78kg80CSn3FpWzYXQg3U&export=download&confirm=t' -o "$tmp/release.zip"
echo "833dc686a71e8e834096bdd97d8fc1392eee550e04bd219d1d6e04dd435a7997  $tmp/release.zip" | sha256sum -c -
python3 - "$tmp" <<'PY'
from pathlib import Path
import sys, zipfile, hashlib
tmp = Path(sys.argv[1])
with zipfile.ZipFile(tmp/'release.zip') as archive:
    image = archive.read('Ascent_V18.21.10/Ascent_VRX_Pro_18_21_10.img')
if hashlib.sha256(image).hexdigest() != '8e06ee54db882ac8d8c84a96f94bbaf87e245ddb0cc8e59dab460e10cd898389':
    raise SystemExit('Unexpected stock VRX firmware')
(tmp/'root.ubi').write_bytes(image[image.index(b'UBI#'):])
PY
ubireader_extract_files -k -o "$tmp/vendor" "$tmp/root.ubi"
driver=$(find "$tmp/vendor" -type f -path '*/lib/modules/RTL8189FU.ko' -print -quit)
echo "80fcb62724d243f6dc89d2ef812865e3c769d234b3d055e0fdb84a0d54b15609  $driver" | sha256sum -c -
install -m644 "$driver" "$out/"
