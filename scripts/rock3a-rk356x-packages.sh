#!/usr/bin/env bash
# b25 is the ROCK 3A CLI BSP. Use the same board-independent kernel and
# multimedia packages as the Zero 3W, without copying its bootloader or settings.
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
source "$(dirname "$0")/../images/radxa-zero3w_base"
tmp=$(mktemp -d)
cleanup() {
    if mountpoint -q "$tmp/root"; then umount "$tmp/root" || return 1; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
cd "$tmp"
curl -fLsS --retry 4 "$BASE_IMAGE_URL/$BASE_IMAGE" -o base.img.xz
printf '%s  base.img.xz\n' "$BASE_IMAGE_SHA256" | sha256sum -c -
xz -d base.img.xz
mkdir root
offset=$(parted -ms base.img unit B print | awk -F: '$1=="3" {sub(/B$/, "", $2); print $2}')
[[ "$offset" =~ ^[0-9]+$ ]]
mount -o ro,noload,nodev,nosuid,noexec,loop,offset="$offset" base.img root
kernel=5.10.160-radxa-rk356x
echo "ae9d8661e6ce63f56fd4d15e15822c09fbcb8bde59b60d4267cec2c85abddb9b  root/boot/vmlinuz-$kernel" | sha256sum -c -
for pkg in "linux-image-$kernel" "linux-headers-$kernel" mpp-rk3566 librga2 camera-engine-rkaiq; do
    info="root/var/lib/dpkg/info/$pkg"
    dest="$tmp/$pkg"
    mkdir -p "$dest/DEBIAN"
    dpkg-query --admindir="$tmp/root/var/lib/dpkg" -s "$pkg" |
        sed '/^Status:/d' > "$dest/DEBIAN/control"
    for script in preinst postinst prerm postrm; do
        if [[ -f "$info.$script" ]]; then
            install -m755 "$info.$script" "$dest/DEBIAN/$script"
        fi
    done
    # The image excludes docs. Skip the top-level /lib symlink so dpkg
    # retains the target system's merged-/usr layout.
    sed -e 's,^/,,; /^lib$/d' -e '/^usr\/share\/doc/d' "$info.list" |
        tar -C root -cf - --no-recursion --verbatim-files-from -T - | tar -C "$dest" -xf -
    dpkg-deb -Zgzip -z1 --build "$dest" "$out/$pkg.deb"
done
