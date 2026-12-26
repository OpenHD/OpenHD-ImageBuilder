#!/bin/bash
set -euo pipefail
root=$1
tmp=$2
board=$(dirname "$0")
mkdir -p "$root/Video" "$root/etc/openhd" "$tmp/video"
touch "$root/etc/openhd/ascent-vrx-pro"
for pkg in fdisk libfdisk1; do
    file="$tmp/video/$pkg.deb"
    if [[ -n ${VRX_DEBS:-} ]]; then
        cp "$VRX_DEBS/$pkg.deb" "$file"
    else
        curl -fsSL --retry 3 "https://deb.debian.org/debian/pool/main/u/util-linux/${pkg}_2.36.1-8+deb11u2_arm64.deb" -o "$file"
    fi
done
(
    cd "$tmp/video"
    sha256sum -c <<'HASH'
9665d89ec9ff8d9bd37397d70c776da990e509d6cfd429b01e04e38eee8ef44e  fdisk.deb
53cf2c69710ce315b63616b58146a5aca062bcc18f83568e043a9341e533f871  libfdisk1.deb
HASH
    for pkg in *.deb; do dpkg-deb -x "$pkg" .; done
)
lib="$root/usr/local/lib/vrx"
install -Dm755 "$tmp/video/sbin/sfdisk" "$lib/sfdisk"
install -Dm644 "$tmp/video/usr/lib/aarch64-linux-gnu/libfdisk.so.1" "$lib/libfdisk.so.1"
install -Dm644 "$tmp/video/usr/share/doc/fdisk/copyright" "$root/usr/share/doc/vrx-fdisk/copyright"
sh -n "$board/vrx-video"
install -Dm755 "$board/vrx-video" "$root/usr/local/sbin/vrx-video"
install -Dm644 "$board/vrx-video.service" "$root/etc/systemd/system/vrx-video.service"
systemctl --root="$root" enable vrx-video.service
grep -aq QOPENHD_ZERO3W_OSD_RECORDING "$root/usr/local/share/qopenhd-rockchip/QOpenHD"
grep -qx 'QOPENHD_ZERO3W_OSD_RECORDING=1' "$root/etc/default/qopenhd-rockchip" ||
    echo QOPENHD_ZERO3W_OSD_RECORDING=1 >>"$root/etc/default/qopenhd-rockchip"
