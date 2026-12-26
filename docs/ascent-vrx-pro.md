# Ascent VRX Pro RK3568

Use the Linux ImageBuilder with loop mounts, root, Bash, Python 3, mtools, xz-utils, coreutils, binutils, gdisk, util-linux, e2fsprogs systemd, curl and dpkg-deb. Allow 8 GiB of working space. The target uses a local board image because it contains the stock firmware and a matched 5.10.198 driver. It preserves the vendor loader, FIT partition, native QOpenHD, Rockchip MPP, keypad and SysUtils.

Put both files in one directory.

* `OpenHD-Ascent-VRX-Pro-5.10.198-USB-Keys.img.xz` is the base pinned by SHA-256 in `images/ascent-vrx-pro`.
* `openhd-artlink` is the ARM64 OpenHD binary built for Bullseye with CX485 support and the matching static Artosyn client. The daemon comes from the base. The previous binary cannot read CX485 replies safely.

From the ImageBuilder root, run

```sh
sudo env VRX_INPUTS=/path/to/inputs ./build.sh ascent-vrx-pro
```

The default output goes to `deploy/` with a SHA-256 file. Change `VRX_OUTPUT` to select another directory. The dedicated recipe updates a temporary copy of the base. It checks the input digest, binary architecture, service enablement, boot options, root filesystem and compressed output.

## Radio and USB

Set `VRX_ARTLINK=caddx` (default) or `VRX_ARTLINK=x21` when building. After flashing, edit the first line of `ARTLINK.TXT` on VRXBOOT and reboot. The VRX remains an OpenHD ground station in both modes.

| Value | VRX baseband | Expected peer |
| --- | --- | --- |
| caddx | DEV, stock Caddx configuration | AP with matching Caddx radio settings |
| x21 | AP, L4 v1.3.3 framing parameters and 5 GHz channel set | X21 DEV with matching radio settings |

Both upload CX485 firmware to RAM and use the same OpenHD Artosyn daemon and port 3. No NAND update is needed. The X21 profile preserves board calibration. Role detection does not prove RF compatibility. OpenHD video and telemetry require the peer to send OpenHD framing. This build does not decode proprietary Caddx video.

`VRX_USB` or `USB-MODE.TXT` selects `device` (default), `host` or `auto`. In device mode connect desktop QOpenHD over USB Ethernet to `169.254.77.1` on TCP port 5760. No personal SSH keys or debug passwords are included. Without HDMI the onboard UI runs on a virtual output. The HDMI watcher switches back to the packaged DRM compositor on connection.

## Checks

```sh
systemctl is-active vrx-board openhd-sys-utils openhd-artosyn openhd qopenhd
journalctl -b -u vrx-board -u openhd | grep -E 'CX485|PRIMARY_LINK|Artosyn diag|socket open port'
```

Expect one high-speed USB device at `1d6b:8030`, `PRIMARY_LINK` set to `ARTOSYN`, port 3 open and `metrics=yes`. Check `rx_ok` and air telemetry separately with a paired transmitter. The optional IP tunnel needs kernel TUN support, which this stock kernel lacks.

## Paired receivers and CI

Set `VRX_CADDX_PEER` to the eight hexadecimal digits of an already paired
air unit's AP address to retain that peer on a new SD card. This changes only
the Caddx configuration. Without this input the factory setting is preserved.

The **Build Ascent VRX Pro SD image** workflow downloads a pinned generic
Caddx image from Igor, verifies its SHA-256, and checks the embedded ARM64
binary against its own digest. It then installs the two ARM64 application binaries from checksum-pinned CI packages using `additionalFiles/ascent-vrx-pro/fetch-apps.sh`. Pin that file in the Igor admin catalog so nightly retention keeps it.
A fresh image can be pinned by updating the Igor file ID and both digests in
`images/ascent-vrx-pro`. Only pin generic images without credentials or a personal peer.

The workflow runs for board changes on dev-release or by manual selection
of caddx or x21. Igor hosts nightly downloads. With FleetControl signed in or an Igor tester invitation, use Developer → Caddx Ascent. The Lite+ 472 entry
uses the USB updater. The VRX Pro entry targets a microSD card.

## Ground battery and OSD recording

On the VRX Pro the board marker enables the ground battery widget by default.
OpenHD reads the input supply on SARADC 5, averages ten readings and applies
the board divider and offset. A voltage-only reading has a positive voltage
in millivolts and current −1. QOpenHD shows pack voltage without inferring
cell count, charge percentage or current. Verify the reading against the
power supply before relying on it.

On the first boot of a newly flashed card the storage service checks the
boot device and original GPT, then uses the remaining capacity for a FAT32
partition named VRXVIDEO. Existing fourth partitions are never formatted.
A card must have at least 512 MiB beyond the image. Without valid recording
storage the ground display can still start. Check `journalctl -u vrx-video`
and `findmnt /Video` if recording is unavailable.

With live video, press **REC** on the receiver once to start recording with
the OSD. Press it again to stop. Wait for the saved filename before powering
off. The button controls the ground recorder only. The keypad sends the same
event as an unmodified R key, so shortcuts pause while editing a text field.
If you see “Waiting for video”, recording begins when the first frame arrives.
You can also use **Recording → Record Ground video with OSD** and
**Stop Ground recording**. The Rockchip recorder combines the decoded video and Qt HUD
in H.264 Matroska files up to 1280×720 at a target of 30 fps. It ends the
clip near 3900 MiB or when less than 64 MiB remains.

For the same app versions as CI, run `bash additionalFiles/ascent-vrx-pro/fetch-apps.sh /path/to/inputs`. For a local app refresh, provide the Bullseye ARM64 packages as `openhd.deb`
and `qopenhd-native-rk3566.deb` in the input directory. Set `VRX_UPDATE_APPS=1`
and install qemu-user-static on the builder. Without that flag the pinned
app versions remain in place and may lack voltage telemetry.
