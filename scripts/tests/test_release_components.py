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


if __name__ == "__main__":
    unittest.main()
