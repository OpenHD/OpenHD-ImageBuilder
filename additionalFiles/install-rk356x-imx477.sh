#!/usr/bin/env bash
set -euo pipefail

if [[ ${OPENHD_ZERO3W_IMX708:-false} == true ]]; then
    boards=(radxa-zero3)
    templates=(radxa-zero3-arducam-pivariety-imx519)
    dtb_patterns=('rk3566-radxa-zero*3*.dtb')
else
    case "${OS:-}" in
        radxa-debian-rock3a|radxa-debian-rock3b)
            boards=(rock-3ab)
            templates=(rock-3ab-rpi-camera-v2-imx219)
            dtb_patterns=('rk3568-rock-3[ab]*.dtb')
            ;;
        radxa-debian-rock-cm3)
            [[ -z ${OPENHD_OCHIN_CARRIER:-} ]] || exit 0
            boards=(radxa-cm3 radxa-cm3-io)
            templates=(radxa-cm3-rpi-cm4-camera-v2-imx219-cam1 radxa-cm3-io-camera-v2-imx219-cam1)
            dtb_patterns=('rk3566-radxa-cm3-rpi-cm4-io.dtb' 'rk3566-radxa-cm3-io.dtb')
            ;;
        *) exit 0 ;;
    esac
fi

if [[ ${1:-} == --require-camera-profile ]]; then
    manifest=/usr/share/openhd/settings/imagewriter-settings.json
    sysutils=/usr/local/bin/openhd_sys_utils
    [[ -f $sysutils ]] || sysutils=/usr/bin/openhd_sys_utils
    if ! grep -Fq '"valueWritten": "115"' "$manifest" ||
       ! grep -aFq 'radxa-cm3-io-imx477.dtbo' "$sysutils"; then
        echo 'The selected OpenHD and SysUtils packages must include camera profile 115 (IMX477).' >&2
        exit 1
    fi
    if [[ ${OPENHD_LITE_IMAGE:-false} != true ]] &&
       ! grep -aFq 'ROCK_3_IMX477' /usr/local/share/qopenhd-rockchip/QOpenHD; then
        echo 'The selected QOpenHD package must include IMX477 camera selection.' >&2
        exit 1
    fi
fi

apt-get -y --no-install-recommends -o Acquire::Retries=5 install \
    build-essential patch device-tree-compiler v4l-utils

assets=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
shopt -s nullglob

download() {
    curl -fsSL --retry 4 "$1" -o "$2"
    printf '%s  %s\n' "$3" "$2" | sha256sum -c -
}

driver_ref=8f068db888a570307326a0b1916bc60fd3e8157e
download "https://raw.githubusercontent.com/fabrii4/Radxa-zero-3w---IMX477---RAW-Camera/$driver_ref/radxa_setup/bsp_modified_files/linux/drivers/media/i2c/imx477.c" openhd_imx477.c \
    c6c884f4debbf1778f78f706ac62dfbda206a4ccff94d300a2c962d7d1e18615
sed -i 's/\r$//' openhd_imx477.c
patch -p0 < "$assets/rk356x-imx477-5.10.patch"
printf '%s\n' 'obj-m := openhd_imx477.o' > Makefile

iq_ref=268cfd3f4af8d404dcd9e845d8f15cc1ec44beec
download "https://raw.githubusercontent.com/OpenHD/rockchip-iq-files/$iq_ref/radxa-zero3w/imx477/imx477_rpi-camera-hq_default.json" imx477.json \
    fd46eba3e6b9aecb03ab750b23a14574709ace67917abe793375e44ee1bada4d
profiles=/usr/share/openhd/iq-profiles/imx477
install -d "$profiles"
for fps in 30 50 60 120; do
    python3 "$assets/zero3w-fixed-fps-iq.py" imx477.json "$profiles/imx477-$fps.json" "$fps" --imx477
done
install -d /etc/iqfiles
ln -sfn "$profiles/imx477-30.json" /etc/iqfiles/imx477_rpi-camera-hq_default.json

for index in "${!boards[@]}"; do
    board=${boards[index]}
    template=/boot/dtbo/${templates[index]}.dtbo.disabled
    [[ -f $template ]] || template=${template%.disabled}
    dtc -q -I dtb -O dts "$template" > camera.dts
    sed -i -e 's/imx519/imx477/g' -e 's/imx219@10/imx477@1a/g' camera.dts
    if [[ $board == radxa-cm3* ]]; then
        # The inherited fixed regulator uses the legacy "gpio" property.
        sed -i 's/pwdn-gpios/gpio/g' camera.dts
    fi
    overlay="$board-imx477.dtbo"
    dtc -q -I dts -O dtb -o "$overlay" camera.dts
    bus=/fragment@1/__overlay__
    sensor="$bus/imx477@1a"
    if ! fdtget -p "$overlay" "$sensor" >/dev/null 2>&1; then
        sensor="$bus/camera-imx477@1a"
    fi
    fdtput -t s "$overlay" /metadata title 'Enable Sony IMX477'
    fdtput -t s "$overlay" /metadata description 'Enable the two-lane Raspberry Pi HQ Camera.'
    fdtput -t s "$overlay" "$sensor" compatible openhd,rk356x-imx477
    fdtput -t x "$overlay" "$sensor" reg 1a
    fdtput -t s "$overlay" "$sensor" clock-names xvclk
    fdtput -t s "$overlay" "$sensor" rockchip,camera-module-name rpi-camera-hq
    fdtput -t s "$overlay" "$sensor" rockchip,camera-module-lens-name default
    fdtput -t x "$overlay" "$sensor/port/endpoint" link-frequencies 0 1ad27480
    validated=false
    for dtb in /usr/lib/linux-image-{5.10,6.1}.*/rockchip/${dtb_patterns[index]}; do
        fdtoverlay -i "$dtb" -o merged.dtb "$overlay"
        validated=true
    done
    [[ $validated == true ]] || { echo "No matching RK356x device tree for $board" >&2; exit 1; }
    install -m 0644 "$overlay" "/boot/dtbo/$overlay.disabled"
done

install -d /etc/initramfs-tools/hooks
cat >/etc/initramfs-tools/hooks/openhd-rk356x-imx477 <<'EOF'
#!/bin/sh
set -e
[ "${1:-}" != prereqs ] || exit 0
[ -f "/lib/modules/${version:-}/updates/openhd/openhd_imx477.ko" ] || exit 0
. /usr/share/initramfs-tools/hook-functions
force_load openhd_imx477
EOF
chmod 0755 /etc/initramfs-tools/hooks/openhd-rk356x-imx477

built=false
cp openhd_imx477.c openhd_imx477.base
for tree in /usr/lib/linux-image-{5.10,6.1}.*/rockchip; do
    kernel=${tree%/rockchip}
    kernel=${kernel##*/linux-image-}
    [[ -f /boot/config-$kernel && -d /lib/modules/$kernel ]] || continue
    headers="/usr/src/linux-headers-$kernel"
    if [[ ! -f "$headers/Module.symvers" ]]; then
        apt-get -y --no-install-recommends install "linux-headers-$kernel"
    fi
    cp openhd_imx477.base openhd_imx477.c
    if [[ $kernel == 6.1.* ]]; then
        patch -p0 < "$assets/rk356x-imx477-6.1.patch"
    fi
    make -C "$headers" ARCH=arm64 CROSS_COMPILE= M="$work" clean
    make -C "$headers" ARCH=arm64 CROSS_COMPILE= M="$work" modules
    install -D -m 0644 openhd_imx477.ko "/lib/modules/$kernel/updates/openhd/openhd_imx477.ko"
    depmod -a "$kernel"
    update-initramfs -u -k "$kernel"
    built=true
done
[[ $built == true ]] || { echo 'No installed RK356x kernel to package for IMX477' >&2; exit 1; }

install -D -m 0755 "$assets/rk356x-imx477-media.sh" /usr/local/libexec/openhd-rk356x-imx477-media
install -d /etc/systemd/system/{rkaiq_3A.service.d,openhd.service.d}
cat >/etc/systemd/system/rkaiq_3A.service.d/45-openhd-imx477.conf <<'EOF'
[Service]
ExecStartPre=/usr/local/libexec/openhd-rk356x-imx477-media
EOF
cat >/etc/systemd/system/openhd.service.d/45-openhd-imx477.conf <<'EOF'
[Unit]
After=rkaiq_3A.service
EOF
systemctl enable rkaiq_3A.service
