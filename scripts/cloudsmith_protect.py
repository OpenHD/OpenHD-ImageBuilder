#!/usr/bin/env python3
"""Tag the exact OpenHD packages of an image run in Cloudsmith, so cleanup keeps them.

Each image run lists the packages it installed (image-manifest.json). A release
stage is later rebuilt from exactly that list, and the final version from the
list of its last release candidate; that only works while those packages are
still in Cloudsmith. Download counts do not show that a package is in use
(image builds do not count), so the packages get tags instead:

  run-YYYYMMDD    a run on that day used it; cloudsmith_cleanup.py keeps it for
                  RUN_TAG_DAYS days, the time a stage can still be cut from the run
  keep-<version>  a release stage (3.0.0-rc1, 3.0.0) was built with it; kept for good

Usage:
  cloudsmith_protect.py --manifest image-manifest.json --tag run-20261211 [--tag keep-3.0.0-rc1]
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import quote

from cloudsmith_cleanup import Cloudsmith, tags_of

TAG = re.compile(r"run-\d{8}|keep-[A-Za-z0-9][A-Za-z0-9._+~-]{0,62}")
# Repositories the images install OpenHD packages from
DEFAULT_REPOS = ("dev-release", "release")


def pins_of(manifest: dict) -> list[tuple[str, str]]:
    """Every package=version of every image in a run manifest, once."""
    images = manifest.get("images")
    if not isinstance(images, dict):
        raise ValueError("The manifest has no images object")
    pins = set()
    for target, packages in images.items():
        if not isinstance(packages, list):
            raise ValueError(f"The packages of {target} are not a list")
        for entry in packages:
            name, sep, version = str(entry).partition("=")
            if not sep or not name or not version:
                raise ValueError(f"Bad package entry {entry!r} in {target}")
            pins.add((name, version))
    return sorted(pins)


def matches(package: dict, name: str, version: str) -> bool:
    """Cloudsmith keeps the epoch in the version (1:4.2.318) and may split off a release."""
    if package.get("name") != name:
        return False
    found = package.get("version")
    release = package.get("release")
    full = f"{found}-{release}" if release else found
    if not isinstance(found, str):
        return False
    if full == version:
        return True
    # Without an epoch in the version field, it is in its own field
    epoch = package.get("epoch") or 0
    return ":" not in found and (f"{epoch}:{full}" if epoch else full) == version


def find(client: Cloudsmith, owner: str, repo: str, name: str, version: str) -> list[dict]:
    """Every upload of name=version in a repository (one per distribution and architecture)."""
    # Cloudsmith matches a quoted version as text; the exact check happens here.
    query = f'name:^{name}$ AND version:"{version}"'
    path = f"/packages/{quote(owner, safe='')}/{quote(repo, safe='')}/"
    return [p for p in client.list_all(path, query=query) if matches(p, name, version)]


def protect(client: Cloudsmith, owner: str, repos: list[str], pins: list[tuple[str, str]],
            tags: list[str], dry_run: bool = False) -> tuple[int, list[str]]:
    """Add the tags to every upload of the pins; returns the uploads tagged and the pins not found."""
    tagged = 0
    missing = []
    for name, version in pins:
        found = 0
        for repo in repos:
            for package in find(client, owner, repo, name, version):
                found += 1
                new = [tag for tag in tags if tag not in tags_of(package)]
                ref = f"{owner}/{repo}/{package.get('slug_perm')} ({name}={version})"
                if not new:
                    print(f"  Already tagged {ref}", flush=True)
                    continue
                if dry_run:
                    print(f"  Would tag {ref} with {', '.join(new)}", flush=True)
                    continue
                path = (f"/packages/{quote(owner, safe='')}/{quote(repo, safe='')}/"
                        f"{quote(package['slug_perm'], safe='')}/tag/")
                client.request(path, method="POST",
                               body={"action": "Add", "tags": new, "is_immutable": False})
                tagged += 1
                print(f"  Tagged {ref} with {', '.join(new)}", flush=True)
        if not found:
            missing.append(f"{name}={version}")
    return tagged, missing


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--tag", action="append", required=True, help="run-YYYYMMDD or keep-<version>")
    parser.add_argument("--owner", default=os.environ.get("CLOUDSMITH_OWNER", "openhd"))
    parser.add_argument("--repo", action="append", help=f"Repository to search (default: {', '.join(DEFAULT_REPOS)})")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    bad = [tag for tag in args.tag if not TAG.fullmatch(tag)]
    if bad:
        parser.error(f"Tags must be run-YYYYMMDD or keep-<version>: {', '.join(bad)}")
    api_key = os.environ.get("CLOUDSMITH_API_KEY", "").strip()
    if not api_key:
        print("CLOUDSMITH_API_KEY is not set; nothing is tagged", file=sys.stderr)
        return 1
    try:
        pins = pins_of(json.loads(args.manifest.read_text()))
        print(f"{len(pins)} packages, tags {', '.join(args.tag)}", flush=True)
        tagged, missing = protect(Cloudsmith(api_key), args.owner, args.repo or list(DEFAULT_REPOS),
                                  pins, args.tag, args.dry_run)
    except Exception as exc:
        print(f"Protecting the packages failed: {exc}", file=sys.stderr)
        return 1
    print(f"Finished: tagged={tagged}, not found={len(missing)}", flush=True)
    for pin in missing:
        print(f"  Not in Cloudsmith: {pin}", file=sys.stderr)
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
