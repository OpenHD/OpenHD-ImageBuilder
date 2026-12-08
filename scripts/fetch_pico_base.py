"""Fetch a verified Pico board base from OpenHD Spaces or a retained SDK build."""
import argparse
import hashlib
import json
import re
from pathlib import Path
import subprocess
import urllib.parse
import urllib.request

REPO = 'OpenHD/luckfox-pico-sdk'
BASE_URL = 'https://fra1.digitaloceanspaces.com/openhd-images/BaseImages/Pico/'


def requires_current_sdk(target):
    return target.endswith('-nand') or target == 'luckfox-pico-pro-max'


def published_url(target, filename, version=None):
    if version is not None and not re.fullmatch(r'[0-9a-f]{40}', version):
        raise ValueError('Invalid SDK revision in published Pico base metadata')
    parts = [target, version, filename] if version else [target, filename]
    return BASE_URL + '/'.join(urllib.parse.quote(part, safe='') for part in parts)


def api(path):
    return json.loads(subprocess.check_output(['gh', 'api', path]))


def select(target, sdk_commit=None):
    query = 'branch=main&per_page=30'
    if sdk_commit:
        query += '&head_sha=' + urllib.parse.quote(sdk_commit, safe='')
    else:
        query += '&status=completed'
    runs = api(f'repos/{REPO}/actions/workflows/build.yml/runs?{query}')
    name = 'openhd-base-' + target
    for run in runs['workflow_runs']:
        artifacts = api(f'repos/{REPO}/actions/runs/{run["id"]}/artifacts?name={name}')['artifacts']
        if any(a['name'] == name and not a['expired'] for a in artifacts):
            return run
    raise ValueError(f'No retained SDK base for {target}; run the SDK build workflow for this target')


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(4 << 20), b''):
            h.update(block)
    return h.hexdigest()


class IncompatiblePublishedBase(ValueError):
    """A published base predates the required board capabilities."""


def fetch(target, output, run=None, github_output=None, sdk_commit=None):
    output.mkdir(parents=True, exist_ok=True)
    # Published bases remain available after GitHub's temporary artifacts expire.
    name = 'openhd-base-' + target
    from_artifact = False
    try:
        with urllib.request.urlopen(published_url(target, name + '.json'), timeout=30) as response:
            manifest = json.load(response)
        if manifest['target'] != target or manifest['runtime_abi'] != 'armv7a-hardfloat-uclibc':
            raise ValueError('Wrong published Pico base')
        if sdk_commit and manifest.get('sdk_commit') != sdk_commit:
            raise IncompatiblePublishedBase('Published Pico base is from a different SDK revision')
        if manifest.get('usb_role') != 'host' or manifest.get('usb_role_switching') is not True:
            raise IncompatiblePublishedBase('Published Pico base predates selectable USB host/Ethernet support')
        if Path(manifest['image']).name != manifest['image']:
            raise ValueError('Invalid Pico base image filename')
        version = manifest['sdk_commit']
        filenames = [manifest['image']]
        if manifest['boot_medium'] == 'spi_nand':
            seed = manifest.get('rootfs_seed', '')
            if Path(seed).name != seed or not seed:
                raise ValueError('Invalid NAND seed filename')
            filenames.append(seed)
        if manifest['boot_medium'] == 'emmc':
            filenames += [name + '-firmware.zip', name + '-firmware.zip.sha256']
        for filename in filenames:
            urllib.request.urlretrieve(published_url(target, filename, version), output / filename)
        if manifest['boot_medium'] == 'emmc':
            (output / (name + '-firmware.zip')).rename(output / 'firmware.zip')
            checksum = (output / (name + '-firmware.zip.sha256')).read_text().split()[0]
            if digest(output / 'firmware.zip') != checksum:
                raise ValueError('Published base firmware checksum mismatch')
    except (urllib.error.HTTPError, IncompatiblePublishedBase) as error:
        if isinstance(error, urllib.error.HTTPError) and error.code not in (403, 404):
            raise
        if run is None:
            run = (select(target, sdk_commit) if sdk_commit else select(target))['id']
        from_artifact = True
        subprocess.run(['gh', 'run', 'download', str(run), '--repo', REPO,
                        '--name', name, '--dir', str(output)], check=True)
        subprocess.run(['sha256sum', '-c', name + '.sha256'], cwd=output, check=True)
        metadata = output / (name + '.json')
        original = metadata.read_text()
        # SDK bases from November 2026 emitted this Python boolean in JSON.
        # Verify the original artifact before repairing only the known field.
        corrected = re.sub(r'("usb_role_switching"\s*:\s*)True(?=\s*[,}])', r'\1true', original)
        manifest = json.loads(corrected)
        if corrected != original:
            metadata.write_text(corrected)

        if manifest['boot_medium'] == 'emmc':
            subprocess.run(['sha256sum', '-c', 'firmware.zip.sha256'], cwd=output, check=True)
    if manifest['target'] != target or manifest['runtime_abi'] != 'armv7a-hardfloat-uclibc':
        raise ValueError('Base target or ABI mismatch')
    if sdk_commit and manifest.get('sdk_commit') != sdk_commit:
        raise ValueError(f'Pico base does not match SDK revision {sdk_commit}')
    if manifest.get('usb_role') != 'host':
        raise ValueError('Selected Pico base lacks USB host support; rebuild SDK board bases')
    if manifest.get('usb_role_switching') is not True:
        raise ValueError('Selected Pico base lacks selectable USB roles; rebuild SDK board bases')
    if Path(manifest['image']).name != manifest['image']:
        raise ValueError('Invalid Pico base image filename')
    if digest(output / manifest['image']) != manifest['sha256']:
        raise ValueError('Base disk checksum mismatch')
    if manifest['boot_medium'] == 'spi_nand':
        seed = manifest.get('rootfs_seed', '')
        if not seed or Path(seed).name != seed:
            raise ValueError('Invalid NAND seed filename')
        if manifest.get('application_slots') is not False:
            raise ValueError('NAND base must not enable application slots')
        if digest(output / manifest['rootfs_seed']) != manifest['rootfs_seed_sha256']:
            raise ValueError('NAND rootfs seed checksum mismatch')
    (output / (name + '.json')).write_text(json.dumps(manifest) + '\n')
    if github_output is not None:
        with github_output.open('a') as stream:
            stream.write(f"publish_base={'true' if from_artifact else 'false'}\n")
    return manifest


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--target', required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--run', type=int)
    p.add_argument('--assembly-sdk-commit')
    p.add_argument('--github-output', type=Path)
    a = p.parse_args()
    sdk_commit = a.assembly_sdk_commit if requires_current_sdk(a.target) else None
    fetch(a.target, a.output, a.run, a.github_output, sdk_commit)
