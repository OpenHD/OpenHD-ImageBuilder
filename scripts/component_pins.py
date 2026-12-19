#!/usr/bin/env python3
"""Run manifest of an image build, and the package pins a release stage is built from.

collect: joins the package lists (<target>.txt) of every image job into image-manifest.json
         ({"schema": 1, ..., "images": {"<target>": ["package=version", ...]}}).
write:   writes additionalFiles/component-pins.txt for one image target from the
         IMAGE_COMPONENTS JSON (a manifest as written by collect, or just its
         "images" object). Without IMAGE_COMPONENTS the pin file is removed and the
         image gets the newest packages of its channel.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

PIN = re.compile(r"^[a-z0-9][a-z0-9.+-]*=[A-Za-z0-9.+~:_-]+$")
TARGET = re.compile(r"^[a-z0-9][a-z0-9._-]*$")


def unique(pins: list[str], where: str) -> list[str]:
    """Drops repeated entries; one package with two versions cannot be installed as listed."""
    versions: dict[str, str] = {}
    for pin in pins:
        package, version = pin.split("=", 1)
        if versions.setdefault(package, version) != version:
            raise ValueError(f"{where}: {package} is listed as {versions[package]} and as {version}")
    return sorted(f"{package}={version}" for package, version in versions.items())


def read_packages(path: Path) -> list[str]:
    pins = [line.strip() for line in path.read_text().splitlines() if line.strip()]
    bad = [pin for pin in pins if not PIN.match(pin)]
    if bad:
        raise ValueError(f"{path}: not package=version: {', '.join(bad[:3])}")
    return unique(pins, str(path))


def collect(directory: Path, output: Path) -> dict:
    """Each image job uploads <target>.txt (artifact image-packages-<target>); they are downloaded into one folder."""
    images = {}
    for packages in sorted(directory.rglob("*.txt")):
        target = packages.stem
        if not TARGET.match(target):
            raise ValueError(f"bad image target {target!r}")
        images[target] = read_packages(packages)
    manifest = {
        "schema": 1,
        "version": os.environ.get("IGOR_VERSION") or os.environ.get("IMAGE_RELEASE", ""),
        "imagebuilder_commit": os.environ.get("GITHUB_SHA", ""),
        "run_id": os.environ.get("GITHUB_RUN_ID", ""),
        "pinned_from": os.environ.get("PINNED_FROM", ""),
        "images": images,
    }
    output.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    return manifest


def pins_for(components: str, target: str) -> list[str]:
    data = json.loads(components)
    if not isinstance(data, dict):
        raise ValueError("IMAGE_COMPONENTS must be a JSON object")
    images = data.get("images", data)
    if not isinstance(images, dict):
        raise ValueError("IMAGE_COMPONENTS.images must be a JSON object")
    pins = images.get(target)
    if pins is None:
        raise ValueError(f"the pinned run has no package list for {target}: "
                         "this image cannot be rebuilt from it")
    if not isinstance(pins, list) or not all(isinstance(pin, str) and PIN.match(pin) for pin in pins):
        raise ValueError(f"package list of {target} must be [\"package=version\", ...]")
    if not pins:
        raise ValueError(f"package list of {target} is empty")
    return unique(pins, f"package list of {target}")


def write(target: str, output: Path) -> None:
    raw = os.environ.get("IMAGE_COMPONENTS", "")
    components = raw.strip()
    if raw and not components:
        # The workflow counts any input as a pinned build; it must not quietly get the newest packages
        raise ValueError("IMAGE_COMPONENTS holds only whitespace")
    if not components:
        output.unlink(missing_ok=True)
        print(f"{target}: newest packages of the channel")
        return
    pins = pins_for(components, target)
    output.write_text("\n".join(pins) + "\n")
    print(f"{target}: {len(pins)} pinned packages")
    for pin in pins:
        print(f"  {pin}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    w = sub.add_parser("write")
    w.add_argument("--target", required=True)
    w.add_argument("--output", type=Path, default=Path("additionalFiles/component-pins.txt"))
    c = sub.add_parser("collect")
    c.add_argument("--dir", type=Path, required=True)
    c.add_argument("--output", type=Path, default=Path("image-manifest.json"))
    args = parser.parse_args(argv)
    try:
        if args.command == "write":
            write(args.target, args.output)
        else:
            manifest = collect(args.dir, args.output)
            print(f"{len(manifest['images'])} images in {args.output}")
    except (ValueError, json.JSONDecodeError) as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
