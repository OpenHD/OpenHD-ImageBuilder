"""publish_igor.sh: images built as root are compressed, and a failure is visible in the run."""
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'publish_igor.sh'
CAN_SUDO = subprocess.run(['sudo', '-n', 'true'], capture_output=True).returncode == 0


class PublishIgorTests(unittest.TestCase):
    def publish(self, root_owned):
        with tempfile.TemporaryDirectory() as folder:
            folder = pathlib.Path(folder)
            image = folder / 'a.img'
            image.write_bytes(bytes(300_000))
            if root_owned:
                subprocess.run(['sudo', '-n', 'chown', 'root:root', str(image)], check=True)
            tools = folder / 'bin'
            tools.mkdir()
            (tools / 'curl').write_text('#!/bin/sh\necho reached-igor >&2\nexit 7\n')
            (tools / 'curl').chmod(0o755)
            env = dict(os.environ, PATH=f'{tools}:{os.environ["PATH"]}', IGOR_TOKEN='x', IGOR_VERSION='3.0.0-dev.1',
                       IGOR_URL='https://igor.invalid')
            return subprocess.run(['bash', str(SCRIPT), 'rock-5b', 'image', str(image)], env=env, capture_output=True, text=True)

    @unittest.skipUnless(CAN_SUDO, 'needs sudo')
    def test_an_image_owned_by_root_gets_as_far_as_the_upload(self):
        result = self.publish(root_owned=True)
        self.assertIn('reached-igor', result.stderr, result.stdout + result.stderr)

    def test_a_failure_is_shown_in_the_run(self):
        result = self.publish(root_owned=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('::error title=Not in Igor::', result.stdout)

    def test_without_a_token_only_a_dev_build_goes_on(self):
        for channel, code in (('nightly', 0), ('testing', 1), ('release', 1)):
            with self.subTest(channel=channel):
                env = {'PATH': os.environ['PATH'], 'IGOR_CHANNEL': channel}
                result = subprocess.run(['bash', str(SCRIPT), 'x20', 'image', 'a.img'], env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
