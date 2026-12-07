import json
import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAUNCHER = ROOT / "additionalFiles/openhd-boot-console.sh"


class BootConsoleTest(unittest.TestCase):
    def run_launcher(self, role, backend, console=True, switch_ok=True):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            trace = root / "trace"
            config = root / "config.json"
            if role is not None:
                config.write_text(json.dumps({"run_mode": role}))
            (root / "active").write_text("tty3\n")
            commands = {
                "plymouth": 'echo "plymouth $*" >>"$TRACE"',
                "systemctl": 'echo "systemctl $*" >>"$TRACE"',
                "chvt": f'echo "chvt $*" >>"$TRACE"; exit {0 if switch_ok else 1}',
                "openhd": (
                    'if [ -t 0 ] && [ -t 1 ]; then mode="tty TERM=$TERM"; '
                    'else mode=journal; fi; echo "openhd $mode" >>"$TRACE"'
                ),
            }
            for name, body in commands.items():
                command = root / name
                command.write_text("#!/bin/sh\n" + body + "\n")
                command.chmod(0o755)
            master, slave = os.openpty()
            try:
                tty = os.ttyname(slave) if console else str(root / "no-vt")
                replacements = {
                    "/usr/local/share/OpenHD/SysUtils/config.json": config,
                    "/usr/bin/plymouth": root / "plymouth",
                    "/usr/local/bin/openhd": root / "openhd",
                    "/sys/class/tty/tty0/active": root / "active",
                    "/dev/tty0": tty,
                    "/dev/tty1": tty,
                }
                source = LAUNCHER.read_text()
                for original, replacement in replacements.items():
                    source = source.replace(original, shlex.quote(str(replacement)))
                subprocess.run(
                    ["/bin/sh", "-c", source, "openhd-boot-console", backend],
                    env={**os.environ, "PATH": f"{root}:{os.environ['PATH']}", "TRACE": str(trace)},
                    stdin=subprocess.DEVNULL, capture_output=True, check=True, timeout=5,
                )
                return trace.read_text().splitlines()
            finally:
                os.close(master)
                os.close(slave)

    def test_ground_leaves_splash_for_graphical_handoff(self):
        for role in ("ground", None):
            with self.subTest(role=role):
                self.assertEqual(self.run_launcher(role, "plymouth"), ["openhd journal"])

    def test_air_releases_each_splash_before_starting_the_dashboard(self):
        for backend, splash_command in (
            ("plymouth", "plymouth quit"),
            ("rockchip", "systemctl stop openhd-rockchip-boot-splash.service"),
            ("nxp", "systemctl stop openhd-nxp-boot-splash.service"),
        ):
            with self.subTest(backend=backend):
                self.assertEqual(
                    self.run_launcher("air", backend),
                    [splash_command, "systemctl stop getty@tty1.service", "chvt 1", "openhd tty TERM=linux"],
                )

    def test_headless_air_releases_splash_and_keeps_daemon_output_in_journal(self):
        self.assertEqual(
            self.run_launcher("air", "nxp", console=False),
            ["systemctl stop openhd-nxp-boot-splash.service", "openhd journal"],
        )

    def test_failed_console_switch_does_not_prevent_openhd_startup(self):
        self.assertEqual(
            self.run_launcher("air", "plymouth", switch_ok=False),
            ["plymouth quit", "systemctl stop getty@tty1.service", "chvt 1", "openhd journal"],
        )


if __name__ == "__main__":
    unittest.main()
