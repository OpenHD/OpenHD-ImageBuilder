"""Check newest-package selection within the requested feed and board."""
from pathlib import Path
import subprocess
import tempfile
import unittest
import sys
sys.dont_write_bytecode = True

ROOT = Path(__file__).resolve().parents[2]


PI_USERLAND_APT = r"""
# Emulate the userland download used to check the Pi FKMS player.
apt-get() {
  if [[ "$1 $2" == '-qq download' && "$3" == openhd-userland=* ]]; then
    mkdir -p pkg/DEBIAN pkg/usr/local/bin
    printf '%s\n' 'Package: openhd-userland' "Version: ${3#*=}" 'Architecture: armhf' \
      'Maintainer: Test <test@example.org>' 'Description: FKMS fixture' > pkg/DEBIAN/control
    touch pkg/usr/local/bin/openhd_pi_vid
    dpkg-deb --build pkg userland.deb >/dev/null
    return
  fi
  printf 'INSTALL %s\n' "$*"
  exit 77
}
"""


class ComponentSelectionTests(unittest.TestCase):
    def test_board_packages_select_newest_development_version(self):
        # Shell functions replace APT/dpkg; stop before any filesystem writes.
        setup = r"""
apt-cache() {
  printf '%s | 9.0 | https://dl.cloudsmith.io/public/openhd/release/deb/debian bullseye/main arm64 Packages\n' "$2"
  printf '%s | 1.0 | https://dl.cloudsmith.io/public/openhd/dev-release/deb/debian bullseye/main arm64 Packages\n' "$2"
  printf '%s | 2.0 | https://dl.cloudsmith.io/public/openhd/dev-release/deb/debian bullseye/main arm64 Packages\n' "$2"
}
dpkg() { [[ "$2" == 2.0 && "$4" == 1.0 ]]; }
apt-mark() { :; }
""" + PI_USERLAND_APT + r"""
export OPENHD_COMPONENT_CHANNEL=dev-release
"""
        # Reproduce an old base image whose source pin differs from the newest
        # indexed package. It must not prevent installation.
        with tempfile.TemporaryDirectory() as fixture:
            Path(fixture, "component-commits").write_text("openhd=oldcommit\n")
            script = (ROOT / "additionalFiles/install-current-components.sh").read_text()
            script = script.replace("/opt/additionalFiles", fixture)
            self.check_board_packages(setup, script)

    def check_board_packages(self, setup, script):
        cases = [("radxa-debian-rock3a", False, "qopenhd-native-rk3566=2.0"),
                 ("radxa-debian-rock5a", False, "qopenhd-native-rk3588=2.0"),
                 ("radxa-debian-rock5b", False, "qopenhd-native-rk3588=2.0"),
                 ("radxa-debian-rock-cm3", False, "qopenhd-native-rk3566=2.0"),
                 ("raspbian", False, "qopenhd=2.0"),
                 ("radxa-debian-rock5a", True, None),
                 ("debian-X20", False, None)]
        for board, lite, expected in cases:
            with self.subTest(board=board, lite=lite):
                env = f"export OS={board} OPENHD_LITE_IMAGE={str(lite).lower()}\n"
                result = subprocess.run(["bash"], input=setup + env + script, text=True, capture_output=True)
                self.assertEqual(result.returncode, 77, result.stderr)
                if board == "raspbian":
                    self.assertIn("openhd-userland=2.0", result.stdout)
                self.assertIn("openhd=2.0", result.stdout)
                self.assertIn("open-hd-web-ui=2.0", result.stdout)
                self.assertNotIn("=9.0", result.stdout)
                if expected:
                    self.assertIn(expected, result.stdout)
                else:
                    self.assertNotIn("qopenhd", result.stdout)

    def test_missing_channel_package_fails_before_install(self):
        setup = r"""
apt-cache() {
  printf '%s | 9.0 | https://dl.cloudsmith.io/public/openhd/release/deb/debian bullseye/main arm64 Packages\n' "$2"
}
dpkg() { echo arm64; }
apt-get() { echo UNEXPECTED_INSTALL; exit 77; }
export OPENHD_COMPONENT_CHANNEL=dev-release
"""
        with tempfile.TemporaryDirectory() as fixture:
            script = (ROOT / "additionalFiles/install-current-components.sh").read_text()
            script = script.replace("/opt/additionalFiles", fixture)
            result = subprocess.run(["bash"], input=setup + script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("No dev-release package indexed for openhd", result.stderr)
        self.assertNotIn("UNEXPECTED_INSTALL", result.stdout)

    def test_rc1_backend_wins_over_beta4_and_epoch_one_in_development_images(self):
        setup = r"""
apt-cache() {
  case "$2" in
    openhd|openhd-x20)
      printf '%s | 1:4.2.366 | https://dl.cloudsmith.io/public/openhd/%s/deb/debian Packages\n' "$2" "$OPENHD_COMPONENT_CHANNEL"
      printf '%s | 3.0-rc1-202611302125-9c2c2d37 | https://dl.cloudsmith.io/public/openhd/%s/deb/debian Packages\n' "$2" "$OPENHD_COMPONENT_CHANNEL"
      printf '%s | 3.0-beta4-202611282125-deadbeef | https://dl.cloudsmith.io/public/openhd/%s/deb/debian Packages\n' "$2" "$OPENHD_COMPONENT_CHANNEL"
      ;;
    *)
      printf '%s | 1:4.2.10 | https://dl.cloudsmith.io/public/openhd/%s/deb/debian Packages\n' "$2" "$OPENHD_COMPONENT_CHANNEL"
      ;;
  esac
}
apt-mark() { :; }
""" + PI_USERLAND_APT
        script = (ROOT / "additionalFiles/install-current-components.sh").read_text()
        with tempfile.TemporaryDirectory() as fixture:
            script = script.replace("/opt/additionalFiles", fixture)
            for board, package in (("raspbian", "openhd"), ("radxa-debian-rock5a", "openhd"),
                                   ("debian-X20", "openhd-x20")):
                for channel in ("dev-release", "release"):
                    with self.subTest(board=board, channel=channel):
                        env = f"export OS={board} OPENHD_PACKAGE={package} OPENHD_COMPONENT_CHANNEL={channel}\n"
                        result = subprocess.run(["bash"], input=setup + env + script, text=True, capture_output=True)
                        self.assertEqual(result.returncode, 77, result.stderr)
                        version = "3.0-rc1-202611302125-9c2c2d37" if channel == "dev-release" else "1:4.2.366"
                        self.assertIn(f"{package}={version}", result.stdout)
                        self.assertIn("openhd-sys-utils=1:4.2.10", result.stdout)


class PinnedComponentTests(unittest.TestCase):
    """A release stage installs exactly the package list of the run it was cut from."""
    setup = r"""
apt-cache() {
  printf '%s | 9.0 | https://dl.cloudsmith.io/public/openhd/release/deb/debian bullseye/main arm64 Packages\n' "$2"
  printf '%s | 2.0 | https://dl.cloudsmith.io/public/openhd/dev-release/deb/debian bullseye/main arm64 Packages\n' "$2"
  printf '%s | 1.5 | https://dl.cloudsmith.io/public/openhd/dev-release/deb/debian bullseye/main arm64 Packages\n' "$2"
}
dpkg() { [[ "$2" == 2.0 ]]; }
dpkg-query() { [[ "$*" == *openhd-linux-pi* ]] && echo "install ok installed"; return 0; }
apt-mark() { [[ $1 == showhold && $2 == openhd-linux-pi ]] && echo openhd-linux-pi; [[ $1 == hold ]] && echo "HOLD ${*:2}" >&2; return 0; }
# openhd-userland is only taken if its package holds the Pi player
apt-get() { [[ $2 == download ]] && return 0; printf 'INSTALL %s\n' "$*"; exit 77; }
dpkg-deb() { :; }
tar() { echo ./usr/local/bin/openhd_pi_vid; }
export OPENHD_COMPONENT_CHANNEL=dev-release OS=raspbian
"""

    def run_with_pins(self, pins):
        with tempfile.TemporaryDirectory() as fixture:
            Path(fixture, "component-pins.txt").write_text(pins)
            script = (ROOT / "additionalFiles/install-current-components.sh").read_text()
            script = script.replace("/opt/additionalFiles", fixture)
            return subprocess.run(["bash"], input=self.setup + script, text=True, capture_output=True)

    def test_pins_win_over_newest_and_cover_every_pinned_package(self):
        result = self.run_with_pins("openhd=1.5\nopenhd-sys-utils=1.5\nopen-hd-web-ui=1.5\nqopenhd=1.5\nopenhd-userland=1.5\n"
                                    "openhd-linux-pi=1.5\ngst-openhd-plugins=1.5\n")
        self.assertEqual(result.returncode, 77, result.stderr)
        install = [line for line in result.stdout.splitlines() if line.startswith("INSTALL")][0]
        for spec in ("openhd=1.5", "openhd-sys-utils=1.5", "open-hd-web-ui=1.5", "qopenhd=1.5", "openhd-userland=1.5",
                     "openhd-linux-pi=1.5", "gst-openhd-plugins=1.5"):
            self.assertIn(spec, install)
        self.assertNotIn("=2.0", install)

    def test_extra_pin_outside_the_openhd_feeds_fails(self):
        self.setup = self.setup.replace("apt-cache() {", "apt-cache() {\n  [[ $2 == raspberrypi-kernel ]] && "
            "{ printf '%s | 1.5 | http://archive.raspberrypi.org/debian bullseye/main armhf Packages\\n' \"$2\"; return; }")
        result = self.run_with_pins("openhd=1.5\nopenhd-sys-utils=1.5\nopen-hd-web-ui=1.5\nqopenhd=1.5\nopenhd-userland=1.5\nraspberrypi-kernel=1.5\n")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("raspberrypi-kernel=1.5 is not in any OpenHD feed", result.stderr)
        self.assertNotIn("INSTALL", result.stdout)

    def test_missing_pin_fails_before_install(self):
        result = self.run_with_pins("openhd=1.5\nopenhd-sys-utils=1.5\nopen-hd-web-ui=1.5\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("No pin for qopenhd", result.stderr)
        self.assertNotIn("INSTALL", result.stdout)

    def test_pinned_version_gone_from_feeds_fails(self):
        result = self.run_with_pins("openhd=1.4\nopenhd-sys-utils=1.5\nopen-hd-web-ui=1.5\nqopenhd=1.5\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("openhd=1.4 is no longer in any OpenHD feed", result.stderr)

    def test_conflicting_pins_fail(self):
        result = self.run_with_pins("openhd=1.5\nopenhd=2.0\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Conflicting pins for openhd", result.stderr)

    def test_bad_pin_line_fails(self):
        result = self.run_with_pins("openhd=1.5; rm -rf /\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Bad pin", result.stderr)



class FinishedImageTests(unittest.TestCase):
    """The run manifest holds the finished image's packages; a pinned build must match its pins exactly."""
    STATUS = ("Package: openhd\nStatus: install ok installed\nVersion: 1.5\n\n"
              "Package: qopenhd\nStatus: install ok installed\nVersion: 2.0\n\n"
              "Package: gst-openhd-plugins\nStatus: deinstall ok config-files\nVersion: 1.0\n\n"
              "Package: bash\nStatus: install ok installed\nVersion: 5.1\n")

    def export(self, pins=None):
        tmp = Path(tempfile.mkdtemp())
        (tmp / "var/lib/dpkg").mkdir(parents=True)
        (tmp / "var/lib/dpkg/status").write_text(self.STATUS)
        (tmp / "boot/openhd").mkdir(parents=True)
        (tmp / "openhd_image_packages.txt").write_text("openhd=1.0\nqopenhd=2.0\ngst-openhd-plugins=1.0\n")
        args = ["bash", str(ROOT / "scripts/export_image_packages.sh"), str(tmp), str(tmp / "out.txt")]
        if pins is not None:
            (tmp / "pins.txt").write_text(pins)
            args.append(str(tmp / "pins.txt"))
        return tmp, subprocess.run(args, text=True, capture_output=True)

    def test_versions_come_from_the_finished_image(self):
        tmp, result = self.export()
        self.assertEqual(result.returncode, 0, result.stderr)
        # openhd changed after install, the plugins were removed, bash is not an OpenHD package
        self.assertEqual((tmp / "out.txt").read_text(), "openhd=1.5\nqopenhd=2.0\n")
        self.assertEqual((tmp / "boot/openhd/image-packages.txt").read_text(), "openhd=1.5\nqopenhd=2.0\n")
        self.assertFalse((tmp / "openhd_image_packages.txt").exists())

    def test_pinned_build_matches_its_pins(self):
        _, result = self.export("qopenhd=2.0\nopenhd=1.5\n")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_pinned_build_with_other_packages_fails(self):
        tmp, result = self.export("openhd=1.4\nqopenhd=2.0\ngst-openhd-plugins=1.0\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("< openhd=1.4", result.stderr)
        self.assertIn("< gst-openhd-plugins=1.0", result.stderr)
        self.assertIn("> openhd=1.5", result.stderr)
        self.assertFalse((tmp / "out.txt").exists())


if __name__ == "__main__":
    unittest.main()
