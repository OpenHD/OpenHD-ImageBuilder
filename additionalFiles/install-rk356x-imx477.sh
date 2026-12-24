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

radxa=false
case ${boards[0]} in
    radxa-zero3|rock-3ab) radxa=true ;;
esac

if [[ ${1:-} == --require-camera-profile ]]; then
    manifest=/usr/share/openhd/settings/imagewriter-settings.json
    sysutils=/usr/local/bin/openhd_sys_utils
    [[ -f $sysutils ]] || sysutils=/usr/bin/openhd_sys_utils
    if $radxa; then
        for pair in 116:imx577 117:ar0234; do
            sensor=${pair#*:}
            grep -Fq "\"valueWritten\": \"${pair%:*}\"" "$manifest" || {
                echo "Missing OpenHD $sensor profile" >&2
                exit 1
            }
            grep -aFq "$sensor" "$sysutils" || { echo "Missing SysUtils $sensor support" >&2; exit 1; }
            if [[ ${OPENHD_LITE_IMAGE:-false} != true ]]; then
                grep -aFq "ROCK_3_${sensor^^}" /usr/local/share/qopenhd-rockchip/QOpenHD ||
                    { echo "Missing QOpenHD $sensor profile" >&2; exit 1; }
            fi
        done
    fi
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

iq_ref=a73404cf50061a47f4945c8d449dd0683225cd21
download "https://raw.githubusercontent.com/OpenHD/rockchip-iq-files/$iq_ref/radxa-zero3w/imx477/imx477_rpi-camera-hq_default.json" imx477.json \
    306ad8b6ec18816d13bc633897b615052fd29dfc7c4007777c5adc4958d10cd2
profiles=/usr/share/openhd/iq-profiles/imx477
install -d "$profiles"
for fps in 30 50 60 120; do
    python3 "$assets/zero3w-fixed-fps-iq.py" imx477.json "$profiles/imx477-$fps.json" "$fps" --imx477
done
install -d /etc/iqfiles
ln -sfn "$profiles/imx477-30.json" /etc/iqfiles/imx477_rpi-camera-hq_default.json

if $radxa; then
    # Radxa linux-rk2410 has the two-lane modes missing from the 5.10 BSP.
    ref=5b0e9592f7aad799785e8b59c2efb3f908f99960
    src=https://raw.githubusercontent.com/radxa/kernel/$ref/drivers/media/i2c
    download "$src/imx577.c" openhd_imx577.base \
        daf48f65429f02caedfc69c6280bfe21a4ae82439653021e70b3f4405008de94
    download "$src/ar0234.c" openhd_ar0234.base \
        657f7d2b7c0b5030a2cdfd5ff86c17202133c010b03ae6b094f8fa1373ffcd1f
    # Keep stock drivers available for other overlays.
    sed -i -e 's/sony,imx577/openhd,imx577/g' -e 's/\.name = IMX577_NAME,/.name = "openhd-imx577",/' openhd_imx577.base
    sed -i -e 's/onnn,ar0234cs/openhd,ar0234/g' -e 's/\.name = AR0234_NAME,/.name = "openhd-ar0234",/' openhd_ar0234.base
    echo 'obj-m += openhd_imx577.o openhd_ar0234.o' >> Makefile
    ref=108266f476656021a3610ded910c49956090049a
    download "https://raw.githubusercontent.com/radxa-pkg/rockchip-iqfiles/$ref/rockchip-iqfiles-rk356x/ar0234_default_default.json" ar0234.json \
        7e9e2dfe85d46f8badd661eccdbf0042961c81c18010ca8cd620c5d9e622499b
    python3 "$assets/zero3w-fixed-fps-iq.py" ar0234.json /etc/iqfiles/ar0234_default_default.json 60 --ar0234
    # Provisional ISP21 tuning for the binned readout. Avoid full-frame lens shading.
    python3 "$assets/zero3w-fixed-fps-iq.py" imx477.json /etc/iqfiles/imx577_RADXA-CAMERA-12M_default.json 30 --imx577
    install -D -m 0755 "$assets/rk356x-radxa-media.sh" /usr/local/libexec/openhd-rk356x-radxa-media
    install -d /etc/systemd/system/rkaiq_3A.service.d
    printf '%s\n' '[Service]' 'ExecStartPre=/usr/local/libexec/openhd-rk356x-radxa-media' > /etc/systemd/system/rkaiq_3A.service.d/46-openhd-radxa.conf
fi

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
    if $radxa; then
        for sensor in imx577 ar0234; do
            target="$board-$sensor.dtbo"
            bash "$assets/rk356x-radxa-overlay.sh" "$overlay" "$sensor" "$target"
            for dtb in /usr/lib/linux-image-{5.10,6.1}.*/rockchip/${dtb_patterns[index]}; do
                fdtoverlay -i "$dtb" -o merged.dtb "$target"
            done
            install -m 0644 "$target" "/boot/dtbo/$target.disabled"
        done
    fi
done

install -d /etc/initramfs-tools/hooks
cat >/etc/initramfs-tools/hooks/openhd-rk356x-imx477 <<'EOF'
#!/bin/sh
set -e
[ "${1:-}" != prereqs ] || exit 0
[ -f "/lib/modules/${version:-}/updates/openhd/openhd_imx477.ko" ] || exit 0
. /usr/share/initramfs-tools/hook-functions
force_load openhd_imx477
for sensor in imx577 ar0234; do
    if [ -f "/lib/modules/${version:-}/updates/openhd/openhd_$sensor.ko" ]; then
        force_load "openhd_$sensor"
    fi
done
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
    if $radxa; then
        cp openhd_imx577.base openhd_imx577.c
        cp openhd_ar0234.base openhd_ar0234.c
        if [[ $kernel == 5.10.* ]]; then
            patch -p0 < "$assets/rk356x-radxa-5.10.patch"
        fi
    fi
    cp openhd_imx477.base openhd_imx477.c
    if [[ $kernel == 6.1.* ]]; then
        patch -p0 < "$assets/rk356x-imx477-6.1.patch"
    fi
    make -C "$headers" ARCH=arm64 CROSS_COMPILE= M="$work" clean
    make -C "$headers" ARCH=arm64 CROSS_COMPILE= M="$work" modules
    install -D -m 0644 openhd_imx477.ko "/lib/modules/$kernel/updates/openhd/openhd_imx477.ko"
    if $radxa; then
        install -m 0644 openhd_imx577.ko openhd_ar0234.ko "/lib/modules/$kernel/updates/openhd/"
    fi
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
