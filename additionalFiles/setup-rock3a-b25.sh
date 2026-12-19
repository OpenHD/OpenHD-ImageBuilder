#!/usr/bin/env bash
# Apply only to the full ROCK 3A image, inside its chroot.
set -euo pipefail
kernel=5.10.160-radxa-rk356x
packages=/opt/rock3a-rk356x
apt-get -y --no-install-recommends -o Acquire::Retries=5 install \
    "$packages"/*.deb cmake build-essential pkg-config network-manager
rm -f "$packages"/*.deb
rmdir "$packages"
depmod -a "$kernel"
if [[ ! -s /boot/initrd.img-$kernel ]]; then
    update-initramfs -c -k "$kernel"
fi
u-boot-update
test -s "/usr/lib/linux-image-$kernel/rockchip/rk3568-rock-3a.dtb"
test "$(awk '/^label l0$/{active=1; next} /^label /{active=0} active && $1=="linux"{print $2}' /boot/extlinux/extlinux.conf)" = "/boot/vmlinuz-$kernel"
grep -Fq '/boot/vmlinuz-5.10.160-12-rk356x' /boot/extlinux/extlinux.conf
systemctl enable NetworkManager.service
# The board mounts its FAT configuration volume at /config.
if [[ ! -e /Config && ! -L /Config ]]; then
    ln -s /config /Config
fi

# Build the same MPP revision as Zero 3W without installing its camera overlays.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
download() {
    curl -fsSL --retry 4 "$1" -o "$2"
    printf '%s  %s\n' "$3" "$2" | sha256sum -c -
}
mpp_ref=20959ec3dabb313b8c33ca0b7b09c06ffd2a9caa
download "https://codeload.github.com/HermanChen/mpp/tar.gz/$mpp_ref" mpp.tar.gz \
    345148b74b8a5e5dd329d58163113756581102685fe9d3d657621960d04172f4
tar -xf mpp.tar.gz
cmake -S "mpp-$mpp_ref" -B mpp-build \
    -DCMAKE_C_FLAGS=-mno-outline-atomics -DCMAKE_CXX_FLAGS=-mno-outline-atomics \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TEST=OFF -DBUILD_SHARED_LIBS=ON
cmake --build mpp-build --parallel "${OPENHD_BUILD_JOBS:-4}"
DESTDIR="$work/mpp-install" cmake --install mpp-build

# Use the MPP revision pinned by the X21B production manifest.
install -d /usr/local/lib/openhd-mpp /usr/local/share/doc/openhd-mpp
cp -a mpp-install/usr/local/lib/librockchip_{mpp,vpu}.so.* /usr/local/lib/openhd-mpp/
install -m 0644 "mpp-$mpp_ref/LICENSES/"{Apache-2.0,MIT} /usr/local/share/doc/openhd-mpp/
printf '%s\n' "$mpp_ref" >/usr/local/share/doc/openhd-mpp/source-revision
printf '%s\n' /usr/local/lib/openhd-mpp >/etc/ld.so.conf.d/00-openhd-mpp.conf
ldconfig
