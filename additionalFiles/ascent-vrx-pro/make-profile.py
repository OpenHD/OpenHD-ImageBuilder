"""Preserve VRX RF calibration and the CX485 firmware's socket and I/O setup."""
import json
from pathlib import Path
import sys

firmware = Path(sys.argv[1])
stock = json.loads((firmware / "bb_config_gnd_pro.json").read_text())
basic = stock["baseband"]["basic"]
assert basic["role"] == "dev" and basic["channel"]["init_band"] == "5G"
x21 = json.loads(Path(__file__).with_name("x21.json").read_text())
basic["channel"].update(x21.pop("channel"))
basic.update(x21)
assert basic["role"] == "ap" and basic["channel"]["band_mode"] == "band_single"
(firmware / "bb_config_x21.json").write_text(json.dumps(stock, indent=2) + "\n")
