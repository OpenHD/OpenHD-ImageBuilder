#!/bin/bash
set -euo pipefail
out=${1:?input directory}
mkdir -p "$out"
cd "$out"
base=https://dl.cloudsmith.io/public/openhd/dev-release/deb/debian/pool/bullseye/main
fetch() {
    local file=$1 version=$2 sha=$3 pkg=${1##*/}
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 4 --connect-timeout 15 --max-time 180 \
        "$base/${file}_$version/${pkg}_${version}_arm64.deb" -o "$pkg.deb.tmp"
    echo "$sha  $pkg.deb.tmp" | sha256sum -c -
    mv "$pkg.deb.tmp" "$pkg.deb"
}
fetch o/op/openhd 3.0-rc4-202612261116-b78b903e 846e77d2a3ef02215c2acda259f0e9d83e89e14725c2460eac2776f34c0ef83b
fetch q/qo/qopenhd-native-rk3566 3.0-rc3-202612261111-dfd9b1a5 5282e308987b91b3c4456e8a544a3e320ba8f85c8aa8972439200bc49bdbbc01
