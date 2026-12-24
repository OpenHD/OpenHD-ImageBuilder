"""FleetControl and Igor releases share one workflow without touching each other."""
from pathlib import Path
import json
import os
import re
import shutil
import subprocess
import tempfile
import textwrap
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
        self.assertEqual(len(steps), 5)
        for step in steps:
            self.assertIn("env.IGOR_RUN == 'true'", condition(step, 8))

    def test_a_stage_fails_when_an_upload_does(self):
        for name, job in jobs().items():
            for step in re.split(r"^      - ", job, flags=re.M)[1:]:
                if "publish_igor.sh" in step:
                    with self.subTest(job=name):
                        self.assertIn("continue-on-error: ${{ (inputs.channel || 'nightly') == 'nightly' }}", step)

    def test_images_come_from_the_commit_of_the_stage(self):
        for name in ("supported-images", "full-images", "openhd-hardware-x20", "openhd-hardware-x21",
                     "openhd-hardware-orqa", "experimental-pi5-image", "image-manifest"):
            with self.subTest(job=name):
                first = re.split(r"^      - ", jobs()[name], flags=re.M)[1]
                self.assertIn("ref: ${{ inputs.commit }}", first)

    def test_uploads_use_the_scripts_of_the_workflow(self):
        """The commit of a stage may be older than the upload in parts."""
        for name in ("supported-images", "full-images", "openhd-hardware-x20", "openhd-hardware-x21"):
            with self.subTest(job=name):
                self.assertIn("bash igor-tools/scripts/publish_igor.sh", jobs()[name])
                self.assertIn("path: igor-tools", jobs()[name])

    def test_uploads_name_the_commit_the_image_was_built_from(self):
        self.assertIn("SOURCE_COMMIT: ${{ inputs.commit || github.sha }}", WORKFLOW)
        for name in ("supported-images", "full-images", "openhd-hardware-x20", "openhd-hardware-x21"):
            for line in jobs()[name].splitlines():
                if re.search(r"bash \S*publish_(igor|dev_image)\.sh", line):
                    with self.subTest(line=line.strip()):
                        self.assertIn('GITHUB_SHA="$SOURCE_COMMIT" bash', line)

    def test_images_a_stage_does_not_send_cannot_fail_it(self):
        for name in ("openhd-hardware-x21", "openhd-hardware-orqa", "luckfox-pico-images", "experimental-pi5-image"):
            with self.subTest(job=name):
                self.assertTrue(condition(jobs()[name], 4).startswith("(!inputs.components || inputs.target != 'all') && ("))

    def test_paths_do_not_cancel_each_other(self):
        group = re.search(r"^  group: (.*)$", WORKFLOW, re.M).group(1)
        self.assertIn("format('igor-{0}-'", group)

    def test_release_name_is_the_same_in_all_places(self):
        names = re.findall(r"'3\.0\.0'\) \|\| '([^']+)'", WORKFLOW)
        self.assertEqual(len(names), 2)
        self.assertEqual({f"OpenHD-{name}" for name in names}, {(ROOT / "last.release").read_text().strip()})


class X86SourcesTests(unittest.TestCase):
    """The step that chooses the commits x86 is built from, run as it stands in the workflow."""
    OS = re.search(r"OPENHD_OS: ([0-9a-f]{40})", WORKFLOW).group(1)

    def choose(self, components="", target="all", heads=True):
        step = jobs()["x86-sources"].split("        run: |\n", 1)[1]
        with tempfile.TemporaryDirectory() as tmp:
            git = Path(tmp, "git")
            git.write_text("#!/bin/bash\n" + ('case "$2" in *OpenHD-SysUtils) c=c;; *QOpenHD) c=b;; *) c=a;; esac\n'
                                              'printf "%040d\\trefs/heads/dev-release\\n" 0 | tr 0 $c\n' if heads else "exit 128\n"))
            git.chmod(0o755)
            env = {"PATH": f"{tmp}:{os.environ['PATH']}", "GITHUB_OUTPUT": f"{tmp}/out", "OPENHD_OS": self.OS,
                   "IMAGE_COMPONENTS": components, "IMAGE_TARGET": target}
            result = subprocess.run(["bash", "-c", textwrap.dedent(step)], env=env, text=True, capture_output=True)
            out = Path(tmp, "out")
            pairs = dict(line.split("=", 1) for line in out.read_text().splitlines()) if out.exists() else {}
            return result, pairs

    def test_a_dev_build_names_the_heads(self):
        result, out = self.choose()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((out["build"], out["openhd"], out["qopenhd"], out["sysutils"]), ("true", "a" * 40, "b" * 40, "c" * 40))
        # As component_pins.py and Igor take it
        pins = out["list"].split(" ")
        self.assertEqual(len(pins), 4)
        for pin in pins:
            self.assertRegex(pin, r"^[a-z0-9][a-z0-9.+-]*=[A-Za-z0-9.+~:_-]+$")

    def test_a_stage_gets_the_commits_of_its_run(self):
        first = self.choose()[1]["list"].split(" ")
        for components in ({"schema": 1, "images": {"x86": first, "x20": ["a=1"]}}, {"x86": first}):
            # No network needed: nothing may come from today's branch
            result, out = self.choose(json.dumps(components), heads=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(out["list"].split(" "), first)
            self.assertNotIn("warning", result.stdout)

    def test_another_recipe_is_refused(self):
        pins = [f"openhd-os={'d' * 40}", f"openhd={'a' * 40}", f"qopenhd={'b' * 40}", f"sysutils={'c' * 40}"]
        result, out = self.choose(json.dumps({"images": {"x86": pins}}))
        self.assertEqual((result.returncode, out), (1, {}))
        self.assertIn("::error::OpenHD-OS changed", result.stdout)

    def test_a_run_from_before_the_list_leaves_x86_out(self):
        old = json.dumps({"images": {"x20": ["a=1"]}})
        result, out = self.choose(old)
        self.assertEqual((result.returncode, out), (0, {"build": "false"}))
        self.assertEqual(self.choose(old, target="x86")[0].returncode, 1)

    def test_a_broken_list_fails(self):
        self.assertEqual(self.choose(json.dumps({"images": {"x86": ["openhd=dev-release"]}}))[0].returncode, 1)

    def test_github_out_of_reach_does_not_stop_a_dev_build(self):
        result, out = self.choose(heads=False)
        self.assertEqual((result.returncode, out["build"], out["openhd"]), (0, "true", "dev-release"))
        self.assertNotIn("list", out)

    def test_the_recipe_named_is_the_one_used(self):
        self.assertIn(f"uses: OpenHD/OpenHD-OS/.github/workflows/build.yml@{self.OS}", WORKFLOW)

    def test_commits_are_not_looked_for_in_cloudsmith(self):
        manifest = jobs()["image-manifest"]
        self.assertIn("jq 'del(.images.x86)' image-manifest.json > packages-manifest.json", manifest)
        self.assertNotIn("--manifest image-manifest.json", manifest)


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
