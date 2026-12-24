# Zero 3W Air with Raspberry Pi Camera Module 3

Build the full image from a Linux host with the standard ImageBuilder dependencies.

```bash
touch additionalFiles/dev-build
sudo ./build.sh radxa-zero3w false false true
```

The image uses the existing OpenHD Bullseye base with kernel
`5.10.160-radxa-rk356x` and RKAIQ `5.0x1.2-rc2`. The build installs the
IMX708 and DW9817 modules, and stages the Zero 3W CSI overlay. In ImageWriter, select Air, IMX708 and 1920x1080@60. SysUtils activates the overlay on first boot. The IMX708 startup hook applies 3× sensor digital gain. It also installs the native RK3566 QOpenHD
package for Ground mode.

The active profile combines IMX708 exposure and focus settings with the RK3566 reference ISP21 processing and the corrected gain scale. Both of Avaf's profiles produced black
ISP output on the tested Zero 3W and are available for further tuning under
`/usr/share/openhd/iq-profiles/imx708/`. For
manual focus, identify the DW9817 subdevice with `media-ctl -p` and set
its `focus_absolute` V4L2 control.

The bench test should check that the sensor and lens appear in the media
graph, RKAIQ selects the `uhq` profile, OpenHD opens `rkisp_mainpath` and
encodes with MPP, and Ground receives stable video through the intended
radio. Check focus and exposure against a real scene before calling the
profile validated.

OpenHD reports the selected codec in `OPENHD_CAMERA_STATUS_AIR`. QOpenHD
uses that telemetry to select the decoder on its native Rockchip backend.
An RTP-only receiver needs a
matching SDP or explicit codec configuration because both codecs use dynamic
payload type 96.

The startup hook defaults to the 1920x1080 readout and a 60 fps exposure budget. OpenHD selects the cropped 1536x864 readout and its matching RKAIQ profile for 720p120. The image requires
the arm64 OpenHD package with the MPP-only Zero 3W executable and configures
the OpenHD service to launch it. The runtime uses MPP revision
`20959ec3dabb313b8c33ca0b7b09c06ffd2a9caa`, matching the X21B production
manifest. In QOpenHD, select H.264 or H.265 under OpenHD > Camera > Stream.
Check both capture and encoded frame rates on the live unit.

720p120 uses the cropped sensor readout with lens shading correction disabled
because the reference correction table produces a black image in this mode.
Booting directly into 720p120 reached 120 fps with native H.265 on the bench.
Changing the frame rate on a running unit can stall capture. Reboot Air after
selecting 720p120 if video stalls, or select a 60 fps mode for normal operation.

## Flight-controller UART

The image enables **UART4 M1** in the Device Tree and includes the overlay in
the default boot entries. Select `/dev/ttyS4` for flight-controller telemetry
under **Ports → Air Unit** and set the baud rate to match the controller.

ImageBuilder generates the Extlinux configuration with `prompt 0` and
`timeout 0`. A local diversion preserves this behavior when SysUtils or a
kernel upgrade regenerates the configuration. UART2 M0 stays available for
boot diagnostics. Extlinux settings apply after U-Boot's earlier serial
autoboot check, so a separate bootloader change and a hardware boot test are
needed before treating UART2 M0 as a general-purpose telemetry port.

## Arducam IMX519

The same image stages the IMX519 driver, Zero 3W overlay, and RKAIQ 5 profiles.
Select IMX519 in ImageWriter or in QOpenHD before swapping the camera with power
off. SysUtils activates the selected camera overlay. OpenHD reboots Air when
the IMX519 frame rate changes so the sensor and ISP start with the same profile.

Native MPP streamed 1080p60 and 720p120 with H.264 and H.265 on the bench.
The receiver stream is 1920x1080 or 1280x720. The tested ISP setup scales from
a slightly smaller active crop in both modes. The tuning uses the RK3566
reference ISP calibration with IMX519 exposure and gain settings. Focus and
color calibration remain bench work.

[Avaf's tuning and compatibility table](https://github.com/avafinger/rockchip-iqfiles)

## Sony IMX415

Select **IMX415** on the Zero 3W in ImageWriter or under **Sony** in QOpenHD.
The image installs the Radxa IMX415 driver, a CAM0 overlay and an ISP21 IQ
profile derived from Firefly's IMX415 tuning. The overlay expects a four-lane
module at I²C address `0x1a` with an onboard 37.125 MHz clock and wiring
compatible with the Zero 3W CSI connector.

The sensor uses RAW12 binning and the ISP crops the active area to 1920x1080.
RKAIQ keeps 30 fps fixed while controlling exposure and gain.

## Direct IMX290-compatible camera

Select IMX462 for the direct sensor tested on CAM0.
The bench module reported the shared IMX327/IMX462 chip ID and produced color
with IMX290 tuning adapted to RKAIQ 5. Select 1080p30, 1080p60, or 720p120.
The lower-rate 720p modes scale from the 1080p sensor readout. Changing frame
rate reboots Air so RKAIQ loads the matching fixed-rate profile. The driver
keeps frame length fixed and bounds exposure to the selected mode.

## Arducam IMX462 Pivariety

Select **IMX462 Pivariety** for the bridge module at I²C address `0x0c`.
The Zero 3W image stages a separate overlay and a fixed-rate 1080p60 RKAIQ
profile with lifted shadows. The tested firmware reported one RAW10 sensor mode.

## Other Sony profiles

The Rock 5 image carries the OpenHD IMX477 profile and its IMX577 alias.
Avaf's Rock 5 RKAIQ 6 IMX290 profile is also available under
`/usr/share/openhd/iq-profiles/rock5-rkaiq6/`, with aliases for IMX327 and
IMX462. To try it on an IMX462 with RKAIQ `6.0x6.1` and ISP `2.4.0`,
use the filename expected by that camera's overlay. For example, for
module `imx462` and lens `default`:

```bash
sudo ln -sfn /usr/share/openhd/iq-profiles/rock5-rkaiq6/imx462_imx462_default.json \
    /etc/iqfiles/imx462_imx462_default.json
sudo systemctl restart rkaiq_3A
```

The Zero 3W uses RKAIQ 5. Its existing RK3566 profiles and the two
IMX708 profiles are staged independently of the Rock 5 files.

## USB camera

Select **USB camera** in ImageWriter to use a webcam as the sole physical
camera and leave the secondary camera set to **None**. The USB camera uses
software encoding. For a USB feed in the secondary slot, select USB there in
QOpenHD. To run with only that feed, select the dummy source for the primary
slot and turn its **Camera stream** off.

## Radxa Camera 12M 577 and Camera 2M AR0234 (experimental)

Select Air and the **Radxa** vendor in ImageWriter on ZERO 3W or ROCK 3A.
Use one camera at a time. Power down before connecting the module. After a
camera change in QOpenHD, let SysUtils switch the overlay and reboot Air.

| Camera | ID | Two-lane RAW10 input | NV12 output target |
| --- | --- | --- | --- |
| Sony IMX577 | 116 | 2028×1080 RGGB, centered crop | 1920×1080 at 30 fps |
| onsemi AR0234 color | 117 | 1920×1080 GRBG | 1920×1080 at 60 fps |

Both use the 450 MHz link and module oscillator. The image builds the
[Radxa sensor drivers](https://github.com/radxa/kernel/tree/5b0e9592f7aad799785e8b59c2efb3f908f99960/drivers/media/i2c)
with distinct bindings and a Linux 5.10 backport. The AR0234 uses
[Radxa RK356x tuning](https://github.com/radxa-pkg/rockchip-iqfiles/blob/108266f476656021a3610ded910c49956090049a/rockchip-iqfiles-rk356x/ar0234_default_default.json).
IMX577 uses provisional OpenHD IMX477 ISP21 tuning with lens shading disabled.
Neither profile has been validated on hardware. AR0234 mono, external trigger
and high-speed modes are outside these profiles.

Build the updated OpenHD, SysUtils and QOpenHD packages before building the
image. The image build checks for both new camera IDs and rejects stale packages.
The IMX477 installer also stages the two new overlays on these boards.

On a bench unit, check the following after a cold boot.

1. Inspect `media-ctl -p -d /dev/media0` and the other media devices for the
   selected sensor and `rkisp_mainpath` on the same graph.
2. Run `journalctl -b -u rkaiq_3A -u openhd`. Check the IQ filename,
   sensor probe, crop and absence of CSI errors. Verify the ready state with
   `/usr/local/libexec/openhd-rk356x-radxa-media --check imx577` or
   `/usr/local/libexec/openhd-rk356x-radxa-media --check ar0234`.
3. Check live capture and received frame rate, color, exposure and stability
   with H.264 and H.265. Confirm that switching back to the previous camera
   removes the Radxa overlay.
