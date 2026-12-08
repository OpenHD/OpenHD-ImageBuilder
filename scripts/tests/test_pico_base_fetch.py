"""Do not prefer an obsolete published base over a compatible SDK artifact."""
import hashlib
import io
import json
import os
from pathlib import Path
import sys
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import fetch_pico_base as fetcher
import wait_pico_bases as waiter


class BaseFetchTests(unittest.TestCase):
    def test_wait_releases_assembly_when_pro_max_sd_and_nand_artifacts_are_ready(self):
        matrix = {'include': [
            {'id': 'luckfox-pico-mini-nand', 'boot_medium': 'spi_nand'},
            {'id': 'luckfox-pico-pro-max-nand', 'boot_medium': 'spi_nand'},
            {'id': 'luckfox-pico-mini', 'boot_medium': 'sd_card'},
            {'id': 'luckfox-pico-pro-max', 'boot_medium': 'sd_card'},
        ]}
        running = {'workflow_runs': [{'id': 42, 'status': 'in_progress'}]}
        mini = {'name': 'openhd-base-luckfox-pico-mini-nand', 'expired': False}
        pro = {'name': 'openhd-base-luckfox-pico-pro-max-nand', 'expired': False}
        pro_sd = {'name': 'openhd-base-luckfox-pico-pro-max', 'expired': False}
        with patch.dict(os.environ, {'BOARD_MATRIX': json.dumps(matrix)}), \
                patch.object(sys, 'argv', ['wait_pico_bases.py', 'a' * 40]), \
                patch.object(waiter, 'api', side_effect=[
                    running, {'artifacts': [mini, pro]}, running, {'artifacts': [mini, pro, pro_sd]},
                ]), patch.object(waiter.time, 'sleep') as sleep:
            waiter.main()
            sleep.assert_called_once_with(30)

    @unittest.skipUnless(os.name == 'posix' and shutil.which('bash'), 'Bash fixture')
    def test_spaces_retention_keeps_current_revision_and_other_bucket_objects(self):
        target = 'luckfox-pico-pro-max'
        current = 'a' * 40
        previous = 'b' * 40
        prefix = f'BaseImages/Pico/{target}/'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = root / f'openhd-base-{target}.json'
            manifest.write_text(json.dumps(dict(target=target, sdk_commit=current, image='disk.img.xz')))
            revisions = root / 'revisions.json'
            def version(key, identifier, latest=True):
                return dict(Key=key, VersionId=identifier, IsLatest=latest)
            revisions.write_text(json.dumps(dict(Versions=[
                version(prefix + current + '/disk.img.xz', 'current'),
                version(prefix + current + '/disk.img.xz', 'old-current', False),
                version(prefix + previous + '/disk.img.xz', 'previous'),
                version(prefix + manifest.name, 'live-manifest'),
                version(prefix + manifest.name, 'old-manifest', False),
                version(prefix + 'manual/disk.img.xz', 'manual'),
                version('BaseImages/Pico/luckfox-pico-mini/' + previous + '/disk.img.xz', 'other'),
            ], DeleteMarkers=[version(prefix + previous + '/disk.img.xz', 'old-marker')])))
            calls = root / 'calls'
            for command, body in {
                'aws': 'printf "%s\n" "$*" >> "$CALLS"\nif [[ "$*" == *list-object-versions* ]]; then cat "$REVISIONS"; fi\n',
                'curl': 'if [[ "$FAIL_READ" == 1 ]]; then exit 1; fi\ncat "$MANIFEST"\n',
            }.items():
                tool = root / command
                tool.write_text('#!/bin/bash\n' + body)
                tool.chmod(0o755)
            script = Path(fetcher.__file__).with_name('publish_pico_base.sh')
            env = dict(os.environ, PATH=str(root) + ':' + os.environ['PATH'],
                       AWS_ACCESS_KEY_ID='test', AWS_SECRET_ACCESS_KEY='test',
                       CALLS=str(calls), REVISIONS=str(revisions), MANIFEST=str(manifest), FAIL_READ='1')
            rejected = subprocess.run(['bash', str(script), target, tmp], env=env)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertNotIn('delete-object', calls.read_text())

            calls.write_text('')
            env['FAIL_READ'] = '0'
            subprocess.run(['bash', str(script), target, tmp], env=env, check=True)
            removes = [command.rsplit(' ', 1)[-1] for command in calls.read_text().splitlines()
                       if 'delete-object' in command]
            self.assertEqual(removes, ['old-current', 'previous', 'old-manifest', 'old-marker'])

    def test_select_specific_nand_base_from_manual_sdk_build(self):
        target = 'luckfox-pico-pro-max-nand'
        def api(path):
            if '/workflows/' in path:
                self.assertNotIn('event=push', path)
                return {'workflow_runs': [{'id': 789}, {'id': 456}]}
            if '/789/' in path:
                return {'artifacts': [{'name': 'openhd-base-' + target, 'expired': True}]}
            return {'artifacts': [{'name': 'openhd-base-' + target, 'expired': False}]}
        with patch.object(fetcher, 'api', side_effect=api):
            self.assertEqual(fetcher.select(target)['id'], 456)

    def test_old_published_nand_base_is_replaced_by_the_current_sdk_artifact(self):
        target = 'luckfox-pico-mini-nand'
        name = 'openhd-base-' + target
        current = 'a' * 40
        disk = b'board-partitions'
        seed = b'rootfs-seed'
        legacy = dict(target=target, runtime_abi='armv7a-hardfloat-uclibc',
                      image='firmware.zip', boot_medium='spi_nand', usb_role='host',
                      usb_role_switching=True, application_slots=False,
                      rootfs_seed='seed.tar.xz', sdk_commit='b' * 40,
                      sha256=hashlib.sha256(disk).hexdigest(),
                      rootfs_seed_sha256=hashlib.sha256(seed).hexdigest())
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)

            def api(path):
                if '/workflows/' in path:
                    self.assertIn('head_sha=' + current, path)
                    self.assertNotIn('status=completed', path)
                    return {'workflow_runs': [{'id': 123, 'status': 'in_progress'}]}
                return {'artifacts': [{'name': name, 'expired': False}]}

            def run(command, **kwargs):
                if command[:3] == ['gh', 'run', 'download']:
                    self.assertEqual(command[3], '123')
                    (output / (name + '.json')).write_text(json.dumps(dict(legacy, sdk_commit=current)))
                    (output / legacy['image']).write_bytes(disk)
                    (output / legacy['rootfs_seed']).write_bytes(seed)

            with patch.object(fetcher, 'api', side_effect=api), \
                    patch.object(fetcher.subprocess, 'run', side_effect=run), \
                    patch.object(fetcher.urllib.request, 'urlopen', return_value=io.BytesIO(json.dumps(legacy).encode())), \
                    patch.object(fetcher.urllib.request, 'urlretrieve') as published_download:
                result = fetcher.fetch(target, output, sdk_commit=current)
                self.assertEqual(result['sdk_commit'], current)
                published_download.assert_not_called()

    def test_nand_seed_is_downloaded_and_verified(self):
        target = 'luckfox-pico-mini-nand'
        name = 'openhd-base-' + target
        contents = {'firmware.zip': b'board-partitions', 'seed.tar.xz': b'rootfs-seed'}
        manifest = dict(target=target, runtime_abi='armv7a-hardfloat-uclibc',
                        image='firmware.zip', boot_medium='spi_nand', usb_role='host',
                        application_slots=False, usb_role_switching=True, rootfs_seed='seed.tar.xz',
                        sdk_commit='a' * 40,
                        sha256=hashlib.sha256(contents['firmware.zip']).hexdigest(),
                        rootfs_seed_sha256=hashlib.sha256(contents['seed.tar.xz']).hexdigest())
        contents[name + '.json'] = json.dumps(manifest).encode()
        for corrupt in (False, True):
            with self.subTest(corrupt=corrupt), tempfile.TemporaryDirectory() as tmp:
                def retrieve(url, destination):
                    self.assertIn('/BaseImages/Pico/' + target + '/' + 'a' * 40 + '/', url)
                    data = contents[Path(destination).name]
                    if corrupt and Path(destination).name == 'seed.tar.xz':
                        data += b'corrupted'
                    Path(destination).write_bytes(data)

                github_output = Path(tmp) / 'github-output'
                with patch.object(fetcher.urllib.request, 'urlopen', return_value=io.BytesIO(json.dumps(manifest).encode())), \
                        patch.object(fetcher.urllib.request, 'urlretrieve', side_effect=retrieve), \
                        patch.object(fetcher.subprocess, 'run') as fallback:
                    if corrupt:
                        with self.assertRaisesRegex(ValueError, 'seed checksum'):
                            fetcher.fetch(target, Path(tmp), github_output=github_output)
                    else:
                        self.assertEqual(fetcher.fetch(target, Path(tmp), github_output=github_output), manifest)
                    fallback.assert_not_called()
                if corrupt:
                    self.assertFalse(github_output.exists())
                else:
                    self.assertEqual(github_output.read_text(), 'publish_base=false\n')

    def test_legacy_published_base_uses_selected_sdk_run(self):
        target = 'luckfox-pico-mini'
        name = 'openhd-base-' + target
        disk = b'verified-current-base'
        legacy = dict(target=target, runtime_abi='armv7a-hardfloat-uclibc',
                      image=name + '.img.xz', boot_medium='sd_card',
                      sha256=hashlib.sha256(disk).hexdigest())
        current = dict(legacy, usb_role='host', usb_role_switching=True)
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)

            def run(command, **kwargs):
                if command[:3] == ['gh', 'run', 'download']:
                    self.assertEqual(command[3], '123')
                    (output / (name + '.json')).write_text(json.dumps(current))
                    (output / current['image']).write_bytes(disk)

            with patch.object(fetcher.urllib.request, 'urlopen', return_value=io.BytesIO(json.dumps(legacy).encode())), \
                    patch.object(fetcher.urllib.request, 'urlretrieve') as published_download, \
                    patch.object(fetcher.subprocess, 'run', side_effect=run), \
                    patch.object(fetcher, 'select', return_value={'id': 123}) as select:
                github_output = output / 'github-output'
                result = fetcher.fetch(target, output, github_output=github_output)
                select.assert_called_once_with(target)
                self.assertEqual(github_output.read_text(), 'publish_base=true\n')
            self.assertEqual(result['usb_role'], 'host')
            published_download.assert_not_called()

    def test_legacy_boolean_is_repaired_only_after_checksum_verification(self):
        target = 'luckfox-pico-mini'
        name = 'openhd-base-' + target
        disk = b'verified-current-base'
        manifest = dict(target=target, runtime_abi='armv7a-hardfloat-uclibc',
                        image=name + '.img.xz', boot_medium='sd_card',
                        usb_role='host', usb_role_switching=True,
                        sha256=hashlib.sha256(disk).hexdigest())
        original = json.dumps(manifest).replace('true', 'True')
        for corrupt in (False, True):
            with self.subTest(corrupt=corrupt), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp)
                metadata = output / (name + '.json')

                def run(command, **kwargs):
                    if command[:3] == ['gh', 'run', 'download']:
                        metadata.write_text(original)
                        (output / manifest['image']).write_bytes(disk)
                    elif command[0] == 'sha256sum':
                        self.assertEqual(metadata.read_text(), original)
                        if corrupt:
                            raise fetcher.subprocess.CalledProcessError(1, command)

                legacy = dict(manifest, usb_role_switching=False)
                with patch.object(fetcher.urllib.request, 'urlopen', return_value=io.BytesIO(json.dumps(legacy).encode())), \
                        patch.object(fetcher.subprocess, 'run', side_effect=run):
                    if corrupt:
                        with self.assertRaises(fetcher.subprocess.CalledProcessError):
                            fetcher.fetch(target, output, 123)
                        self.assertEqual(metadata.read_text(), original)
                    else:
                        self.assertEqual(fetcher.fetch(target, output, 123), manifest)
                        self.assertEqual(json.loads(metadata.read_text()), manifest)

    def test_reject_old_artifact_after_published_fallback(self):
        target = 'luckfox-pico-mini'
        manifest = dict(target=target, runtime_abi='armv7a-hardfloat-uclibc',
                        image='base.img.xz', boot_medium='sd_card')
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp)

            def run(command, **kwargs):
                if command[:3] == ['gh', 'run', 'download']:
                    (output / ('openhd-base-' + target + '.json')).write_text(json.dumps(manifest))

            with patch.object(fetcher.urllib.request, 'urlopen', return_value=io.BytesIO(json.dumps(manifest).encode())), \
                    patch.object(fetcher.subprocess, 'run', side_effect=run):
                with self.assertRaisesRegex(ValueError, 'lacks USB host'):
                    fetcher.fetch(target, output, 123)


if __name__ == '__main__':
    unittest.main()
