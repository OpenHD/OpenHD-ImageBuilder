#!/usr/bin/env bash
set -euo pipefail

ready=/run/openhd-rk356x-imx477-ready
if [[ ${1:-} == --select ]]; then
    case ${2:-} in
        30|50|60|120) ;;
        *) exit 2 ;;
    esac
    exec 9>"$ready.lock"
    flock 9
    if [[ $(cat "$ready" 2>/dev/null || true) != "$2" ]] ||
       ! systemctl is-active --quiet rkaiq_3A; then
        # The previous worker has released capture. ExecStartPre reads the
        # persisted format, sets the sensor mode and selects the matching IQ.
        systemctl restart rkaiq_3A
    fi
    [[ $(cat "$ready" 2>/dev/null || true) == "$2" ]] &&
        systemctl is-active --quiet rkaiq_3A
    exit $?
fi

rm -f "$ready"
shopt -s nullglob
for compatible in /sys/bus/i2c/devices/*/of_node/compatible; do
    grep -azqx 'openhd,rk356x-imx477' "$compatible" || continue
    modprobe openhd_imx477
    break
done

for media in /dev/media[0-9]*; do
    [[ -c "$media" ]] || continue
    topology=$(media-ctl -d "$media" -p) || continue
    sensor=$(sed -n 's/^[- ]*entity [0-9]*: \(m00_f_imx477 [^ ]*\) (.*$/\1/p' <<<"$topology")
    [[ -n $sensor && $sensor != *$'\n'* && $topology == *rkisp_mainpath* ]] || continue

    mode=$(python3 - <<'PY'
import json
from pathlib import Path

supported = {"1920x1080@30", "1920x1080@50", "1280x720@60", "1280x720@120"}
try:
    camera = Path("/usr/local/share/openhd/video/ROCK_3_IMX477_0.json")
    fmt = json.loads(camera.read_text())["streamed_video_format"]
    mode = f"{fmt['width']}x{fmt['height']}@{fmt['framerate']}"
except (OSError, ValueError, KeyError, TypeError):
    mode = ""
    try:
        settings = json.loads(Path("/usr/local/share/OpenHD/SysUtils/config.json").read_text())
        if settings.get("camera_type") == 115:
            mode = settings.get("camera_resolution_fps") or ""
    except (OSError, ValueError, AttributeError):
        pass
print(mode if isinstance(mode, str) and mode in supported else "1920x1080@30")
PY
)
    fps=${mode##*@}
    output=${mode%@*}
    case "$output" in
        1920x1080)
            input=SRGGB12_1X12/2028x1080
            isp=2020x1064
            crop=left=50,top=0,width=1920,height=1064
            ;;
        1280x720)
            input=SRGGB10_1X10/1332x990
            isp=1324x974
            crop=left=22,top=126,width=1280,height=720
            ;;
    esac
    profile="/usr/share/openhd/iq-profiles/imx477/imx477-$fps.json"
    test -s "$profile"
    subdev=$(media-ctl -d "$media" -e "$sensor")
    capture=$(media-ctl -d "$media" -e rkisp_mainpath)
    media-ctl -d "$media" -V "\"$sensor\":0 [fmt:$input]"
    v4l2-ctl -d "$subdev" --set-subdev-fps "pad=0,fps=$fps"
    # RKAIQ configures the ISP pads at the sensor's active size on stream-on.
    # Crop on the capture node so its buffer layout matches that ISP geometry.
    media-ctl -d "$media" -V "\"rkisp-isp-subdev\":0 [fmt:$input crop:(8,16)/$isp]"
    media-ctl -d "$media" -V "\"rkisp-isp-subdev\":2 [fmt:YUYV8_2X8/$isp crop:(0,0)/$isp]"
    v4l2-ctl -d "$capture" \
        --set-fmt-video="width=${output%x*},height=${output#*x},pixelformat=NV12" \
        --set-selection="target=crop,$crop"
    ln -sfn "$profile" /etc/iqfiles/imx477_rpi-camera-hq_default.json
    printf '%s\n' "$fps" > "$ready"
    exit 0
done
