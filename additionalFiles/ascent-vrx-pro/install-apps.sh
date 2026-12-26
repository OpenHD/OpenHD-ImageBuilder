#!/bin/bash
# Overlay only the app binaries, preserving the board's daemon, MPP, Mali,
# compositor, boot chain, services and radio profile.
set -euo pipefail
root=$1
tmp=$2/apps
inputs=$3
mkdir -p "$tmp"
for name in openhd qopenhd-native-rk3566; do
    deb="$inputs/$name.deb"
    test "$(dpkg-deb -f "$deb" Package)" = "$name"
    test "$(dpkg-deb -f "$deb" Architecture)" = arm64
    dpkg-deb -x "$deb" "$tmp/$name"
done
ohd="$tmp/openhd/usr/local/bin/openhd"
qbase=usr/local/share/qopenhd-rockchip
qdir="$tmp/qopenhd-native-rk3566/$qbase"
grep -aq OHD_ARTOSYN_PROFILE "$ohd"
grep -aq in_voltage5_raw "$ohd"
grep -aq GroundOsdRecorder "$qdir/QOpenHD"
strings -el "$qdir/QOpenHD" >"$tmp/qstrings"
grep -q ascent-vrx-pro "$tmp/qstrings"
for app in "$ohd" "$qdir/QOpenHD"; do
    LC_ALL=C readelf -h "$app" | grep 'Machine:.*AArch64'
    qemu-aarch64-static -L "$root" -E LD_TRACE_LOADED_OBJECTS=1 \
        -E LD_LIBRARY_PATH=/$qbase/mali:/usr/local/lib "$app" >"$tmp/deps" 2>&1
    if grep -F 'not found' "$tmp/deps"; then exit 1; fi
    grep -q libc.so "$tmp/deps"
done
install -m755 "$ohd" "$root/usr/local/bin/openhd"
install -m755 "$qdir/QOpenHD" "$root/$qbase/QOpenHD"
install -m644 "$qdir/build-info.txt" "$root/$qbase/build-info.txt"
