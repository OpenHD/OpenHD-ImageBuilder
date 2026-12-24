#!/usr/bin/env bash
# The board-specific IMX477 overlay already routes both CSI lanes and CAM_PWDN.
set -euo pipefail
template=$1
sensor=$2
output=$3
case $sensor in
    imx577) addr=1a; module=RADXA-CAMERA-12M ;;
    ar0234) addr=10; module=default ;;
    *) exit 2 ;;
esac
# Rename symbol paths and local fixups together with the sensor node.
dtc -q -I dtb -O dts "$template" |
    sed "s/imx477@1a/$sensor@$addr/g; s/imx477/$sensor/g" |
    dtc -q -I dts -O dtb -o "$output"
node=/fragment@1/__overlay__/$sensor@$addr
if ! fdtget -p "$output" "$node" >/dev/null 2>&1; then
    node=/fragment@1/__overlay__/camera-$sensor@$addr
fi
fdtput -t s "$output" /metadata title "Enable Radxa ${sensor^^}"
fdtput -t s "$output" /metadata description "Two-lane ${sensor^^} RAW10 camera"
fdtput -t s "$output" "$node" compatible "openhd,$sensor"
fdtput -t x "$output" "$node" reg "$addr"
fdtput -t s "$output" "$node" rockchip,camera-module-facing back
fdtput -t s "$output" "$node" rockchip,camera-module-name "$module"
fdtput -t s "$output" "$node" rockchip,camera-module-lens-name default
# Both Radxa modules provide their own oscillator (24 MHz / 12 MHz).
fdtput -d "$output" "$node" clocks
fdtput -d "$output" "$node" clock-names
fdtput -d "$output" "/__local_fixups__$node" clocks
fdtput -t u "$output" "$node/port/endpoint" link-frequencies 0 450000000
[[ $(fdtget -t u "$output" "$node/port/endpoint" data-lanes) == "1 2" ]]
