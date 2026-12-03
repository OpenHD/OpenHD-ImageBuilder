"""Order the legacy X21 launcher after SysUtils provisioning/settings import."""
from pathlib import Path
import argparse
import re

WRITABLE_SHARE = '''# X21B SquashFS only supplies the lowercase mount point. Keep both paths
# backed by the same writable data for OpenHD and SysUtils.
if [ ! -d /usr/local/share/OpenHD ]; then
    mount -t tmpfs -o mode=0755,size=1m tmpfs /usr/local/share || exit 1
    mkdir -p /usr/local/share/openhd || exit 1
    ln -s openhd /usr/local/share/OpenHD || exit 1
fi
mount --bind /ohd/ohd-rw /usr/local/share/openhd || exit 1
'''

WAIT = '''# ImageWriter provisioning must finish before OpenHD consumes settings.
openhd_ready=0
for openhd_wait in $(seq 1 60); do
    if [ -S /run/openhd/openhd_sys.sock ]; then openhd_ready=1; break; fi
    sleep 1
done
if [ "$openhd_ready" != 1 ]; then
    echo "SysUtils did not become ready; OpenHD was not started." >&2
    exit 1
fi
'''

def prepare(path):
    text = path.read_text()
    if '# X21B SquashFS only supplies' not in text:
        bind = 'mount --bind /ohd/ohd-rw /usr/local/share/openhd\n'
        if text.count(bind) != 1:
            raise ValueError('Expected one writable OpenHD share mount in the verified X21 seed')
        text = text.replace(bind, WRITABLE_SHARE)

    if '# ImageWriter provisioning must finish' not in text:
        launch = re.compile(r'^.*\bnohup\s+/ohd/usr/bin/openhd(?:\s+[^\n]*)?$', re.M)
        matches = list(launch.finditer(text))
        if len(matches) != 1:
            raise ValueError('Expected one direct OpenHD launch in the verified X21 seed')
        at = matches[0].start()
        if '/ohd/usr/bin/openhd_sys_utils' not in text[:at]:
            raise ValueError('SysUtils must start before OpenHD')
        text = text[:at] + WAIT + text[at:]
    path.write_bytes(text.encode())


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('launcher', type=Path)
    prepare(p.parse_args().launcher)
