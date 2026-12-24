"""igor-publish.sh sending a file in parts to an Igor that is played here."""
import hashlib
import json
import os
import pathlib
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'igor-publish.sh'
PART = 1000


class Igor(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def body(self):
        return self.rfile.read(int(self.headers.get('Content-Length', 0)))

    def answer(self, value, **headers):
        data = json.dumps(value).encode()
        self.send_response(200)
        for name, content in headers.items():
            self.send_header(name, content)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body, seen = json.loads(self.body() or b'{}'), self.server.seen
        path = self.path.removeprefix('/api/ci/releases')
        if path == '':
            self.answer({'id': 'r'})
        elif path == '/r/files':
            self.answer({'file': {'id': 'f'}, 'partSize': PART, 'parts': -(-body['size'] // PART)})
        elif '/parts/' in path:
            self.answer({'url': f'http://127.0.0.1:{self.server.server_port}/part/{path.rsplit("/", 1)[1]}', 'headers': {}})
        else:
            seen[path.rsplit('/', 1)[1]] = body
            self.answer({'status': 'DRAFT'})

    def do_PUT(self):
        self.server.parts[int(self.path.rsplit('/', 1)[1])] = self.body()
        self.answer({}, ETag='"e"')


class PartsTests(unittest.TestCase):
    def send(self, content, tools=None, **env):
        server = ThreadingHTTPServer(('127.0.0.1', 0), Igor)
        server.seen, server.parts = {}, {}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with tempfile.TemporaryDirectory() as folder:
                image = pathlib.Path(folder, 'a.img')
                image.write_bytes(content)
                for name, text in (tools or {}).items():
                    tool = pathlib.Path(folder, 'bin', name)
                    tool.parent.mkdir(exist_ok=True)
                    tool.write_text(text)
                    tool.chmod(0o755)
                result = subprocess.run(
                    ['bash', str(SCRIPT), '--channel', 'testing', '--version', '3.0.0-rc1', '--device', 'x20', '--build', '1-1', str(image)],
                    env={'PATH': f'{folder}/bin:{os.environ["PATH"]}', 'IGOR_URL': f'http://127.0.0.1:{server.server_port}',
                         'IGOR_TOKEN': 'x', **env}, capture_output=True, text=True, timeout=60)
        finally:
            server.shutdown()
            server.server_close()
        return result, server

    def test_the_parts_make_the_file(self):
        content = os.urandom(4321)
        result, igor = self.send(content)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(b''.join(igor.parts[n] for n in sorted(igor.parts)), content)
        self.assertEqual([p['sha256'] for p in igor.seen['finish']['parts']],
                         [hashlib.sha256(igor.parts[n]).hexdigest() for n in sorted(igor.parts)])
        self.assertIn('Igor holds it back', result.stderr)

    def test_a_part_that_cannot_be_read_stops_the_upload(self):
        result, igor = self.send(os.urandom(2500), tools={'dd': '#!/bin/bash\n/usr/bin/dd "$@"\nexit 1\n'})
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(igor.seen, {})

    def test_a_file_that_changes_meanwhile_is_not_published(self):
        # Same length, other content, once the first part is cut out
        change = '#!/bin/bash\nfor a; do case $a in if=*) f=${a#if=} ;; esac; done\nhead -c 2500 /dev/urandom | /usr/bin/dd of="$f" status=none conv=notrunc\nexec /usr/bin/dd "$@"\n'
        result, igor = self.send(os.urandom(2500), tools={'dd': change}, IGOR_PARALLEL='1')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('changed during the upload', result.stderr)
        self.assertEqual(igor.seen, {})

    def test_no_upload_at_a_time_is_refused(self):
        for value in ('0', '-1', 'x'):
            result, _ = self.send(b'x', IGOR_PARALLEL=value)
            self.assertEqual(result.returncode, 2, result.stderr)


if __name__ == '__main__':
    unittest.main()
