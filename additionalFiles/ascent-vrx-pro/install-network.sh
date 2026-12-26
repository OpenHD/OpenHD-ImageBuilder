#!/bin/bash
set -euo pipefail
root=$1
tmp=$2/net
inputs=$3
v=$(dirname "$0")
mkdir -p "$tmp" "$root/etc/dropbear"
while read -r sha path; do
    deb="$inputs/${path##*/}"
    echo "$sha  $deb" | sha256sum -c -
    dpkg-deb -x "$deb" "$tmp"
done <"$v/network-packages"
echo "80fcb62724d243f6dc89d2ef812865e3c769d234b3d055e0fdb84a0d54b15609  $inputs/RTL8189FU.ko" | sha256sum -c -
install -m644 "$inputs/RTL8189FU.ko" "$root/usr/local/lib/vrx/"
cp -a "$tmp/usr/lib/aarch64-linux-gnu/." "$root/usr/lib/aarch64-linux-gnu/"
cp -a "$tmp/usr/share/doc/." "$root/usr/share/doc/"
for tool in sbin/hostapd sbin/hostapd_cli sbin/dnsmasq sbin/dropbear bin/dropbearkey; do
    install -m755 "$tmp/usr/$tool" "$root/usr/$tool"
    qemu-aarch64-static -L "$root" -E LD_TRACE_LOADED_OBJECTS=1 "$root/usr/$tool" >"$tmp/deps" 2>&1
    grep -q libc.so "$tmp/deps"
    if grep 'not found' "$tmp/deps"; then exit 1; fi
done
install -m755 "$v/vrx-wifi" "$root/usr/local/sbin/"
install -m755 "$v/openhd-pico-hotspot" "$root/usr/sbin/"
if ! grep -q '^openhd:' "$root/etc/passwd"; then
    useradd --prefix "$root" --user-group --create-home --shell /bin/bash openhd
fi
printf 'openhd:%s\n' "$(printf '%s\n' openhd | openssl passwd -6 -stdin)" | chpasswd --root "$root" -e
awk -F: '$1=="openhd" && $3>0 {ok=1} END{exit !ok}' "$root/etc/passwd"
test ! -e "$root/etc/dropbear/vrx_ed25519"
# The Debian sudo package ships a password-required %sudo rule.
install -m4755 "$tmp/usr/bin/sudo" "$root/usr/bin/"
install -m755 "$tmp/usr/sbin/visudo" "$root/usr/sbin/"
cp -a "$tmp/usr/lib/sudo" "$root/usr/lib/"
install -m644 "$tmp/etc/pam.d/sudo" "$root/etc/pam.d/"
install -m644 "$tmp/etc/sudo.conf" "$root/etc/"
install -m440 "$tmp/etc/sudoers" "$root/etc/"
install -d -m755 "$root/etc/sudoers.d"
usermod --prefix "$root" --append --groups sudo openhd
grep -Eq '^sudo:[^:]*:[0-9]+:([^,]+,)*openhd(,|$)' "$root/etc/group"
grep -Eq '^%sudo[[:space:]]+ALL=\(ALL:ALL\)[[:space:]]+ALL' "$root/etc/sudoers"
test -u "$root/usr/bin/sudo"
