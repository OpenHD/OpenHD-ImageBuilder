"""Run manifest and pin file for release stages."""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import component_pins  # noqa: E402


class ComponentPinsTests(unittest.TestCase):
    def test_collect_then_write_round_trip(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            for target, lines in (("pi-bullseye", "qopenhd=3.0-alpha-202612111200-ab\nopenhd=3.0-beta4-1\n\n"),
                                  ("x20", "openhd-x20=1:4.2.366\n")):
                (tmp / "lists").mkdir(exist_ok=True)
                (tmp / "lists" / f"{target}.txt").write_text(lines)
            with mock.patch.dict(os.environ, {"IGOR_VERSION": "3.0.0-dev.12", "GITHUB_RUN_ID": "42", "GITHUB_SHA": "abc"}):
                manifest = component_pins.collect(tmp / "lists", tmp / "image-manifest.json")
            self.assertEqual(manifest["images"]["pi-bullseye"],
                             ["openhd=3.0-beta4-1", "qopenhd=3.0-alpha-202612111200-ab"])
            self.assertEqual(manifest["version"], "3.0.0-dev.12")
            self.assertEqual(manifest["run_id"], "42")
            out = tmp / "component-pins.txt"
            with mock.patch.dict(os.environ, {"IMAGE_COMPONENTS": (tmp / "image-manifest.json").read_text()}):
                component_pins.write("x20", out)
            self.assertEqual(out.read_text(), "openhd-x20=1:4.2.366\n")

    def test_bare_images_object_is_accepted(self):
        self.assertEqual(component_pins.pins_for(json.dumps({"x20": ["b=2", "a=1"]}), "x20"), ["a=1", "b=2"])

    def test_target_missing_from_pinned_run_fails(self):
        with self.assertRaisesRegex(ValueError, "cannot be rebuilt"):
            component_pins.pins_for(json.dumps({"images": {"x20": ["a=1"]}}), "radxa-zero3w")

    def test_one_package_with_two_versions_fails(self):
        with self.assertRaisesRegex(ValueError, "openhd-x20 is listed as 1.5 and as 2.0"):
            component_pins.pins_for(json.dumps({"x20": ["openhd-x20=1.5", "openhd-x20=2.0"]}), "x20")
        self.assertEqual(component_pins.pins_for(json.dumps({"x20": ["a=1", "a=1"]}), "x20"), ["a=1"])

    def test_rejects_shell_in_pins(self):
        with self.assertRaises(ValueError):
            component_pins.pins_for(json.dumps({"x20": ["a=1 && reboot"]}), "x20")

    def test_without_components_the_pin_file_goes(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp, "component-pins.txt")
            out.write_text("stale=1\n")
            with mock.patch.dict(os.environ, {"IMAGE_COMPONENTS": ""}):
                component_pins.write("x20", out)
            self.assertFalse(out.exists())

    def test_cli_reports_errors_without_traceback(self):
        with mock.patch.dict(os.environ, {"IMAGE_COMPONENTS": "{not json"}):
            self.assertEqual(component_pins.main(["write", "--target", "x20", "--output", os.devnull]), 1)


class WhitespaceComponentsTests(unittest.TestCase):
    def test_whitespace_only_components_fail(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"IMAGE_COMPONENTS": "  \n"}):
            with self.assertRaises(ValueError):
                component_pins.write("x20", Path(tmp) / "component-pins.txt")


if __name__ == "__main__":
    unittest.main()
