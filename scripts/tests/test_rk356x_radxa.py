"""Exercise the RKAIQ pre-start hook without touching a host media graph."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ASSETS = Path(__file__).resolve().parents[2] / "additionalFiles"


class RadxaMedia(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.hook = self.root / "hook"
        source = (ASSETS / "rk356x-radxa-media.sh").read_text()
        self.hook.write_text(source.replace("/dev/media[0-9]*", "/dev/null")
                             .replace("/run/", "./").replace("/etc/iqfiles/", "./"))
        for tool, body in {
            "systemctl": 'test "$3" = rkaiq_3A',
            "v4l2-ctl": 'echo "$@" >> calls',
            "media-ctl": """
echo "$@" >> calls
case "$3" in
    -p) echo "- entity 4: m00_b_$MODEL 2-0010 (1 pad, 1 link)"
        echo "- entity 9: rkisp_mainpath (1 pad, 1 link)" ;;
    -e) echo /dev/null ;;
    --get-v4l2) echo "$FORMAT" ;;
esac
""",
        }.items():
            exe = self.root / tool
            exe.write_text("#!/bin/sh\n" + body + "\n")
            exe.chmod(0o755)
        for profile in ("ar0234_default_default", "imx577_RADXA-CAMERA-12M_default"):
            (self.root / (profile + ".json")).write_text("{}")

    def invoke(self, model, fmt, *args):
        env = dict(os.environ, MODEL=model, FORMAT=fmt, PATH=f"{self.root}:{os.environ['PATH']}")
        return subprocess.run(["bash", self.hook, *args], cwd=self.root, env=env).returncode

    def test_sensor_modes_and_stale_state(self):
        for model, fmt, offset, blank in (
            ("imx577", "SRGGB10_1X10/2028x1080", 54, 1730),
            ("ar0234", "SGRBG10_1X10/1920x1080", 0, 145),
        ):
            with self.subTest(model=model):
                (self.root / "calls").write_text("")
                self.assertEqual(self.invoke(model, fmt), 0)
                calls = (self.root / "calls").read_text()
                self.assertIn(f"fmt:{fmt} crop:({offset},0)/1920x1080", calls)
                self.assertIn(f"vertical_blanking={blank}", calls)
                self.assertIn("pixelformat=NV12", calls)
                self.assertEqual(self.invoke(model, fmt, "--check", model), 0)
                self.assertNotEqual(self.invoke(model, fmt, "--check", "other"), 0)
                self.assertNotEqual(self.invoke(model, "wrong Bayer format"), 0)
                self.assertNotEqual(self.invoke(model, fmt, "--check", model), 0)

    def test_other_sensor_is_untouched(self):
        self.assertEqual(self.invoke("imx477", ""), 0)
        self.assertNotIn("-V", (self.root / "calls").read_text())
