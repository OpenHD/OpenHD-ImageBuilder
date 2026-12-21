"""FleetControl and Igor releases share one workflow without touching each other."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/update-image.yml").read_text()
NOT_IGOR_JOB = "!inputs.igor_request && !inputs.version && !inputs.components"
# Everything that writes to openhd.tech or OpenHD Spaces
FLEETCONTROL = re.compile(r"publish_dev_image\.sh|promote_dev_images\.sh|stage_x21_usb_firmware\.sh|"
                          r"publish_x21_firmware_to_spaces\.sh|openhd\.tech/api|"
                          r"uses: \./\.github/workflows/publish-")


def jobs():
    body = WORKFLOW.split("\njobs:\n", 1)[1]
    parts = re.split(r"^  ([a-z0-9-]+):\n", body, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def condition(block, indent):
    found = re.search(rf"^ {{{indent}}}if: (.*)$", block, re.M)
    return found.group(1) if found else ""


class WorkflowPathTests(unittest.TestCase):
    def test_igor_runs_never_publish_to_fleetcontrol(self):
        checked = 0
        for name, job in jobs().items():
            if not FLEETCONTROL.search(job):
                continue
            if NOT_IGOR_JOB in condition(job, 4):
                checked += 1
                continue
            for step in re.split(r"^      - ", job, flags=re.M)[1:]:
                if FLEETCONTROL.search(step):
                    with self.subTest(job=name, step=step.splitlines()[0]):
                        self.assertIn("env.IGOR_RUN == 'false'", condition(step, 8))
                        checked += 1
        self.assertGreaterEqual(checked, 11)

    def test_igor_runs_leave_luckfox_bases_in_spaces_alone(self):
        caller = jobs()["luckfox-pico-images"]
        self.assertIn("publish_base: ${{ " + NOT_IGOR_JOB + " }}", caller)
        luckfox = (ROOT / ".github/workflows/luckfox-images.yml").read_text()
        steps = [s for s in re.split(r"^      - ", luckfox, flags=re.M) if "publish_pico_base.sh" in s]
        self.assertTrue(steps)
        for step in steps:
            self.assertIn("inputs.publish_base != false", condition(step, 8))

    def test_pinned_builds_do_not_send_unpinned_x21(self):
        step = [s for s in re.split(r"^      - ", jobs()["openhd-hardware-x21"], flags=re.M) if "publish_igor.sh" in s][0]
        self.assertIn("!inputs.components", condition(step, 8))

    def test_only_igor_runs_upload_to_igor(self):
        steps = [s for job in jobs().values() for s in re.split(r"^      - ", job, flags=re.M)[1:]
                 if "publish_igor.sh" in s]
        self.assertEqual(len(steps), 4)
        for step in steps:
            self.assertIn("env.IGOR_RUN == 'true'", condition(step, 8))

    def test_paths_do_not_cancel_each_other(self):
        group = re.search(r"^  group: (.*)$", WORKFLOW, re.M).group(1)
        self.assertIn("format('igor-{0}-'", group)

    def test_release_name_is_the_same_in_all_places(self):
        names = re.findall(r"'3\.0\.0'\) \|\| '([^']+)'", WORKFLOW)
        self.assertEqual(len(names), 2)
        self.assertEqual({f"OpenHD-{name}" for name in names}, {(ROOT / "last.release").read_text().strip()})


class ReleaseNameTests(unittest.TestCase):
    def prepare(self, **env):
        with tempfile.TemporaryDirectory() as tmp:
            shutil.copy(ROOT / "scripts/prepare_release.sh", tmp)
            base = {"PATH": os.environ["PATH"], "GITHUB_RUN_NUMBER": "7", "GITHUB_ENV": f"{tmp}/env"}
            result = subprocess.run(["bash", "prepare_release.sh"], cwd=tmp, env=base | env, text=True, capture_output=True)
            name = Path(tmp, "last.release")
            return result, name.read_text().strip() if name.exists() else None

    def test_fleetcontrol_name_is_kept(self):
        result, name = self.prepare(IMAGE_RELEASE="3.0-albatros-rc3", IGOR_RUN="false", IGOR_CHANNEL="nightly")
        self.assertEqual((result.returncode, name), (0, "OpenHD-3.0-albatros-rc3"), result.stderr)

    def test_fractional_candidate(self):
        result, name = self.prepare(IMAGE_RELEASE="3.0-albatros-rc3.5", IGOR_RUN="false")
        self.assertEqual((result.returncode, name), (0, "OpenHD-3.0-albatros-rc3.5"), result.stderr)

    def test_igor_names(self):
        for channel, version, expected in (("nightly", "3.0.0", "OpenHD-3.0.0-dev.7"),
                                           ("testing", "3.0.0-rc3", "OpenHD-3.0.0-rc3"),
                                           ("release", "3.0.0", "OpenHD-3.0.0")):
            with self.subTest(channel=channel):
                result, name = self.prepare(IMAGE_RELEASE=version, IGOR_RUN="true", IGOR_CHANNEL=channel)
                self.assertEqual((result.returncode, name), (0, expected), result.stderr)

    def test_stage_channel_without_igor_fails(self):
        result, name = self.prepare(IMAGE_RELEASE="3.0-albatros-rc3", IGOR_RUN="false", IGOR_CHANNEL="release")
        self.assertEqual((result.returncode, name), (1, None))


if __name__ == "__main__":
    unittest.main()
