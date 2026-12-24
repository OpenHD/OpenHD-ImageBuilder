#!/usr/bin/env python3
import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("source", type=Path)
parser.add_argument("destination", type=Path)
parser.add_argument("fps", type=int)
parser.add_argument("--imx415-binned", action="store_true")
parser.add_argument("--imx477", action="store_true")
parser.add_argument("--imx577", action="store_true")
parser.add_argument("--ar0234", action="store_true")
args = parser.parse_args()

profile = json.loads(args.source.read_text())
if args.imx577 or args.ar0234:
    profile["sensor_calib"].update(
        resolution={"width": 2028 if args.imx577 else 1920, "height": 1080},
        CISMinFps=args.fps,
    )
if args.imx477:
    width, height = (1280, 720) if args.fps >= 60 else (1920, 1080)
    profile["sensor_calib"].update(
        resolution={"width": width, "height": height}, CISMinFps=args.fps
    )
for scene in profile["main_scene"]:
    for sub_scene in scene["sub_scene"]:
        isp = sub_scene["scene_isp21"]
        isp["ae_calib"]["CommCtrl"]["AecFrameRateMode"].update(
            isFpsFix=1, FpsValue=args.fps
        )
        if args.imx415_binned or args.imx577:
            # The reference shading table is calibrated for full-resolution readout.
            isp["lsc_v2"]["common"]["enable"] = 0

args.destination.write_text(json.dumps(profile, indent=2) + "\n")
