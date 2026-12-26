#!/bin/bash
# Keep the vendor boot chain, platform libraries and QOpenHD on the pinned base.
set -euo pipefail
cd "$(dirname "$0")/.."
source images/ascent-vrx-pro
v=additionalFiles/ascent-vrx-pro
inputs=${VRX_INPUTS:-images}
out=${VRX_OUTPUT:-deploy}
radio=${VRX_ARTLINK:-caddx}
usb=${VRX_USB:-device}
case "$radio" in caddx|x21) ;; *) echo "VRX_ARTLINK must be caddx or x21" >&2; exit 2;; esac
case "$usb" in device|host|auto) ;; *) echo "VRX_USB must be device, host or auto" >&2; exit 2;; esac
[[ $EUID == 0 ]] || { echo "Run inside a Linux builder with loop mount privileges" >&2; exit 1; }
for tool in mcopy mtype readelf xz python3 sgdisk e2fsck systemctl mount sha256sum; do command -v "$tool" >/dev/null; done
base="$inputs/$BASE_IMAGE"
binary="$inputs/openhd-artlink"
echo "$BASE_IMAGE_SHA256  $base" | sha256sum -c -
mkdir -p "$out"
tmp=$(mktemp -d)
root="$tmp/root"
mkdir "$root"
cleanup() {
    if mountpoint -q "$root"; then umount "$root" || return 1; fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT
img="$tmp/card.img"
xz -dc "$base" >"$img"
sgdisk -v "$img"
# The pinned SD layout places VRXBOOT at 16 MiB and VRXROOT at 80 MiB.
fat="$img@@16M"
printf '%s\r\n' "$radio" >"$tmp/ARTLINK.TXT"
printf '%s\r\n' "$usb" >"$tmp/USB-MODE.TXT"
if [[ ${VRX_NETWORK:-0} == 1 ]]; then cp "$v/ACCESS.TXT" "$tmp/"; fi
mcopy -o -i "$fat" "$tmp/"*.TXT ::/
for opt in ARTLINK USB-MODE; do
    mtype -i "$fat" "::$opt.TXT" | cmp - "$tmp/$opt.TXT"
done
mount -t ext4 -o loop,offset=83886080,sizelimit=3221225472,nodev,nosuid "$img" "$root"
test "$(cat "$root/etc/hostname")" = vrxpro
system="$root/etc/systemd/system"
bash "$v/install-video.sh" "$root" "$tmp"
for name in vrx-board vrx-profile vrx-hdmi vrx-usb vrx-display; do
    shfile="$v/$name"
    if [[ $name != vrx-profile ]]; then sh -n "$shfile"; fi
    install -m755 "$shfile" "$root/usr/local/sbin/"
done
install -m644 "$v/"*.service "$system/"
if [[ ${VRX_NETWORK:-0} == 1 ]]; then
    bash "$v/install-network.sh" "$root" "$tmp" "$inputs"
else
    rm -f "$system"/vrx-{wifi,ap,dhcp,hostkey,ssh@}.service
fi
install -Dm644 "$v/vrx-display.conf" "$system/qopenhd-rockchip-compositor.service.d/vrx-display.conf"
install -Dm644 "$v/vrx-artosyn.conf" "$system/openhd.service.d/vrx-artosyn.conf"
# SysUtils starts QOpenHD synchronously before publishing its control socket.
rm -f "$system/qopenhd.service.d/vrx.conf"
if [[ ${VRX_IGOR_BASE:-0} == 1 ]]; then
    binary="$tmp/openhd-artlink"
    cp "$root/usr/local/bin/openhd" "$binary"
    echo "$ART_BINARY_SHA256  $binary" | sha256sum -c -
fi
LC_ALL=C readelf -h "$binary" | grep 'Machine:.*AArch64'
grep -aq 'OHD_ARTOSYN_PROFILE' "$binary" || { echo "Need the CX485-aware OpenHD executable" >&2; exit 1; }
install -m755 "$binary" "$root/usr/local/bin/openhd"
if [[ ${VRX_UPDATE_APPS:-0} == 1 ]]; then
    bash "$v/install-apps.sh" "$root" "$tmp" "$inputs"
    binary="$tmp/apps/openhd/usr/local/bin/openhd"
fi
python3 "$v/make-profile.py" "$root/lib/firmware"
for f in usr/local/bin/{openhd,QOpenHD,artosyn_daemon,openhd_sys_utils} usr/local/sbin/vrx-keys usr/local/lib/vrx/artosyn_drv.ko lib/firmware/bb_demo_cx485_2PA.img; do
    test -s "$root/$f" || { echo "Missing $f" >&2; exit 1; }
done
units=(vrx-board vrx-profile vrx-keys vrx-hdmi vrx-usb openhd-sys-utils openhd qopenhd-rockchip-compositor qopenhd)
if [[ ${VRX_NETWORK:-0} == 1 ]]; then
    units+=(vrx-wifi)
    grep -aq vrx-hotspot.interface "$binary"
    grep -aq sent_link_bitrate_bps "$root/usr/local/share/qopenhd-rockchip/QOpenHD"
fi
systemctl --root="$root" enable "${units[@]}"
for unit in "${units[@]}"; do systemctl --root="$root" is-enabled "$unit" >/dev/null; done
cmp "$binary" "$root/usr/local/bin/openhd"
umount "$root"
dd if="$img" bs=1M skip=80 count=3072 status=none conv=sparse of="$tmp/root.img"
e2fsck -fn "$tmp/root.img"
name="OpenHD-Ascent-VRX-Pro-5.10.198-ArtLink-$radio.img.xz"
xz -T4 -1 -c "$img" >"$tmp/$name"
xz -t "$tmp/$name"
mv "$tmp/$name" "$out/$name"
(cd "$out" && sha256sum "$name" | tee "$name.sha256")
