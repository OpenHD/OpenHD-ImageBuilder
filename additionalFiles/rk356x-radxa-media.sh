#!/usr/bin/env bash
set -euo pipefail
ready=/run/openhd-rk356x-radxa-ready
if [[ ${1:-} == --check ]]; then
    [[ -s $ready && $(<"$ready") == "${2:?sensor required}" ]] &&
        systemctl is-active --quiet rkaiq_3A
    exit $?
fi

rm -f "$ready"
for media in /dev/media[0-9]*; do
    [[ -c $media ]] || continue
    topology=$(media-ctl -d "$media" -p) || continue
    [[ $topology == *rkisp_mainpath* ]] || continue
    entity=$(sed -nE 's/^[- ]*entity [0-9]+: (m00_b_(imx577|ar0234) [^ ]+) \(.*$/\1/p' <<<"$topology")
    [[ -n $entity && $entity != *$'\n'* ]] || continue
    # VBLANK = round(pixel_rate / (line_length * fps)) - active_height.
    case $entity in
        m00_b_imx577*)
            sensor=imx577
            input=SRGGB10_1X10/2028x1080
            left=54
            vblank=1730  # 840 MHz, HTS 9964, 30 fps
            iq=imx577_RADXA-CAMERA-12M_default.json
            ;;
        m00_b_ar0234*)
            sensor=ar0234
            input=SGRBG10_1X10/1920x1080
            left=0
            vblank=145   # 180 MHz, HTS 2448, 60 fps
            iq=ar0234_default_default.json
            ;;
    esac
    test -s "/etc/iqfiles/$iq"
    subdev=$(media-ctl -d "$media" -e "$entity")
    capture=$(media-ctl -d "$media" -e rkisp_mainpath)
    media-ctl -d "$media" -V "\"$entity\":0 [fmt:$input]"
    [[ $(media-ctl -d "$media" --get-v4l2 "\"$entity\":0") == *"$input"* ]]
    v4l2-ctl -d "$subdev" --set-ctrl="vertical_blanking=$vblank"
    media-ctl -d "$media" -V "\"rkisp-isp-subdev\":0 [fmt:$input crop:($left,0)/1920x1080]"
    media-ctl -d "$media" -V '"rkisp-isp-subdev":2 [fmt:YUYV8_2X8/1920x1080 crop:(0,0)/1920x1080]'
    v4l2-ctl -d "$capture" --set-fmt-video=width=1920,height=1080,pixelformat=NV12 \
        --set-selection=target=crop,left=0,top=0,width=1920,height=1080
    printf '%s\n' "$sensor" > "$ready"
    exit 0
done
