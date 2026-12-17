#!/bin/bash
set -euo pipefail

root=${1:-/}
root=${root%/}

# OpenHD has already installed its account. The Raspberry Pi OS wizard can
# otherwise try to rename UID 1000 to that existing account on every boot.
grep -q '^openhd:' "$root/etc/passwd"
systemctl --root="${root:-/}" mask userconfig.service

for boot in "$root/boot" "$root/boot/firmware"; do
    rm -f "$boot/userconf.txt" "$boot/userconf"
    if [[ -f "$boot/cmdline.txt" ]]; then
        # ImageWriter provisions the disk layout on a full-image write.
        sed -Ei 's@(^|[[:space:]])init=/usr/lib/raspberrypi-sys-mods/firstboot([[:space:]]|$)@\1@' "$boot/cmdline.txt"
    fi
done
