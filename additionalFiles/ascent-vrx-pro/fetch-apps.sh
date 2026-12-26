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
fetch o/op/openhd 3.0-rc4-202612261842-2616b56f 63cf5be3baf376540be949ef1eeffde0425be2697e8f3afe9ddbd9cf31fdf627
fetch q/qo/qopenhd-native-rk3566 3.0-rc3-202612261703-81ede7f0 847a621a92910109d1c65c81cdc3901d0e20fc9539b446f3fb4b536b218a43b8
