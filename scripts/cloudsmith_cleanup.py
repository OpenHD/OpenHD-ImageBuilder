#!/usr/bin/env python3
"""Clean unused packages and retain the newest X21/Luckfox image uploads."""

from __future__ import annotations

import argparse
import calendar
import json
import os
import re
import sys
import time
from datetime import datetime, timedelta, timezone
from urllib.error import HTTPError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen


API_URL = "https://api.cloudsmith.io/v1"
# Packages an image run used carry run-YYYYMMDD (scripts/cloudsmith_protect.py): a
# release stage can be cut from the run, with exactly these packages, for 30 days
# (Igor); they are kept a little longer. keep-<version> marks the packages of a
# release stage, which its final version is rebuilt from: kept for good.
RUN_TAG_DAYS = 45


def tags_of(package: dict) -> set[str]:
    names = set()
    for field in ("tags", "tags_immutable"):
        groups = package.get(field)
        if isinstance(groups, dict):
            for values in groups.values():
                if isinstance(values, list):
                    names.update(value for value in values if isinstance(value, str))
    return names


def protected(package: dict, now: datetime) -> bool:
    """Whether an image run or release stage still needs the package (see RUN_TAG_DAYS)."""
    for tag in tags_of(package):
        if tag.startswith("keep-"):
            return True
        run = re.fullmatch(r"run-(\d{4})(\d{2})(\d{2})", tag)
        if run:
            try:
                day = datetime(*map(int, run.groups()), tzinfo=timezone.utc)
            except ValueError:
                continue
            if now - day <= timedelta(days=RUN_TAG_DAYS):
                return True
    return False


def luckfox_image(package: dict) -> bool:
    # Finished images and their companion files only: reusable openhd-base
    # seeds, SDKs and independently versioned component archives are excluded.
    return package.get('format') == 'raw' and bool(re.fullmatch(
        r'openhd-luckfox-pico-(?:mini-nand|pro-max-nand|ultra-w|pro-max|mini|plus|zero|ultra)'
        r'(?:\.img\.xz|-firmware\.zip(?:\.sha256)?|\.pico-ohd(?:\.sha256)?|\.components\.json|\.sha256)',
        package.get('filename', ''), re.IGNORECASE))


def month_ago(now: datetime) -> datetime:
    year, month = (now.year - 1, 12) if now.month == 1 else (now.year, now.month - 1)
    day = min(now.day, calendar.monthrange(year, month)[1])
    return now.replace(year=year, month=month, day=day)


def upload_time(package: dict) -> datetime | None:
    uploaded = package.get("uploaded_at")
    if not isinstance(uploaded, str):
        return None
    try:
        timestamp = datetime.fromisoformat(uploaded.replace("Z", "+00:00"))
    except ValueError:
        return None
    return timestamp if timestamp.tzinfo is not None else None


def eligible(package: dict, cutoff: datetime) -> bool:
    # Missing or malformed metadata must never qualify a package for deletion.
    if type(package.get("downloads")) is not int or package["downloads"] != 0:
        return False
    timestamp = upload_time(package)
    return timestamp is not None and timestamp < cutoff


def package_family(package: dict) -> str | None:
    if not all(isinstance(package.get(key), str) and package[key] for key in ("format", "name")):
        return None
    # Keep platform variants separate; versions and dated filenames are not identities.
    identity = [package.get(key) for key in
                ("format", "name", "package_type", "arch", "architecture", "distro", "distro_version")]
    # Early X21 uploads used the entire dated filename as their package name.
    if package["format"] == "raw" and package["name"] == package.get("filename"):
        legacy = re.fullmatch(
            r"(firmware|OpenHD-X21B-full)-\d{4}(?:-\d{2}){5}\.(zip|ohd)",
            package["name"], re.IGNORECASE,
        )
        if legacy:
            name, extension = (part.lower() for part in legacy.groups())
            if (name, extension) in (("firmware", "zip"), ("openhd-x21b-full", "ohd")):
                identity[1] = name
    architectures = package.get("architectures")
    if isinstance(architectures, list):
        architectures = sorted(architectures, key=lambda value: json.dumps(value, sort_keys=True))
    return json.dumps([*identity, architectures], sort_keys=True)


def upload_rank(package: dict) -> tuple[datetime, str] | None:
    timestamp = upload_time(package)
    identifier = package.get("slug_perm")
    if timestamp is None or not isinstance(identifier, str) or not identifier:
        return None
    # Permanent IDs break timestamp ties consistently, leaving exactly one upload.
    return timestamp, identifier


def superseded(packages: list[dict]) -> dict[str, tuple[dict, dict]]:
    families: dict[str, list[dict]] = {}
    for package in packages:
        family = package_family(package)
        if family is not None:
            families.setdefault(family, []).append(package)
    candidates = {}
    for family in families.values():
        if any(upload_rank(package) is None for package in family):
            continue
        newest = max(family, key=upload_rank)
        # A failed or unfinished upload must not displace a usable older version.
        if newest.get("is_downloadable") is not True:
            continue
        for package in family:
            if package["slug_perm"] != newest["slug_perm"]:
                candidates[package["slug_perm"]] = (package, newest)
    return candidates


def still_superseded(current: dict, keeper: dict, original: dict) -> bool:
    current_rank = upload_rank(current)
    keeper_rank = upload_rank(keeper)
    return (
        keeper.get("is_downloadable") is True
        and package_family(current) is not None
        and package_family(current) == package_family(keeper) == package_family(original)
        and current_rank is not None and keeper_rank is not None
        and current_rank < keeper_rank
    )


class Cloudsmith:
    def __init__(self, api_key: str):
        self.api_key = api_key

    def request(self, path: str, method: str = "GET", body: dict | None = None) -> tuple[object, object]:
        headers = {
            "X-Api-Key": self.api_key,
            "Accept": "application/json",
            "User-Agent": "OpenHD-ImageBuilder-cleanup",
        }
        if body is not None:
            headers["Content-Type"] = "application/json"
        request = Request(
            API_URL + path,
            data=None if body is None else json.dumps(body).encode(),
            method=method,
            headers=headers,
        )
        for attempt in range(5):
            try:
                with urlopen(request, timeout=60) as response:
                    data = None if response.status == 204 else json.load(response)
                    return data, response.headers
            except HTTPError as exc:
                if exc.code == 404 and method == "DELETE":
                    return None, exc.headers
                if exc.code not in (429, 500, 502, 503, 504) or attempt == 4:
                    # Do not print response bodies, which may contain sensitive data.
                    raise RuntimeError(f"{method} {path}: HTTP {exc.code}") from None
                try:
                    delay = float(exc.headers.get("Retry-After", 2 ** attempt))
                except ValueError:
                    delay = 2 ** attempt
                print(f"HTTP {exc.code}; retrying in {min(60, max(1, delay))}s", flush=True)
                time.sleep(min(60, max(1, delay)))
        raise RuntimeError("Cloudsmith retry limit reached")

    def list_all(self, path: str, query: str | None = None) -> list[dict]:
        items = []
        page = 1
        while True:
            parameters = {"page": page, "page_size": 100}
            if query is not None:
                parameters['query'] = query
            data, headers = self.request(path + "?" + urlencode(parameters))
            if not isinstance(data, list) or any(not isinstance(item, dict) for item in data):
                raise RuntimeError(f"Unexpected list response for {path}")
            items.extend(data)
            total = headers.get("X-Pagination-Pagetotal")
            if not data or (total is not None and page >= int(total)):
                return items
            page += 1


def report_quota(client: Cloudsmith, owner: str) -> None:
    """Report storage/delivery limits without blocking cleanup on missing access."""
    namespace = quote(owner, safe="")
    for kind in ("quota", "quota/oss"):
        try:
            data, _ = client.request(f"/{kind}/{namespace}/")
            print(f"{kind}: {json.dumps(data, sort_keys=True)}", flush=True)
        except Exception as exc:
            print(f"{kind}: unavailable ({exc})", flush=True)


def cleanup(client: Cloudsmith, owner: str, cutoff: datetime, dry_run: bool,
            luckfox_only: bool = False, now: datetime | None = None) -> int:
    now = now or datetime.now(timezone.utc)
    namespace = quote(owner, safe="")
    repos = ([{'slug': 'dev-release'}] if luckfox_only else
             client.list_all(f"/repos/{namespace}/"))
    if not repos:
        raise RuntimeError(f"No repositories visible for {owner}; check API key permissions")
    # Process X21 retention first, preserving the API order for other repositories.
    repos.sort(key=lambda repo: repo.get("slug") != "x21")
    failures = 0
    matched = 0
    deleted = 0
    for repo in repos:
        slug = repo.get("slug")
        if not isinstance(slug, str) or not slug:
            raise RuntimeError("Repository response is missing its slug")
        path = f"/packages/{namespace}/{quote(slug, safe='')}/"
        print(f"Scanning {owner}/{slug}", flush=True)
        try:
            # Finish pagination before deleting, so deletions cannot shift page offsets.
            packages = (client.list_all(path, query='luckfox') if luckfox_only else
                        client.list_all(path))
            latest_only = slug == "x21"
            images = [p for p in packages if luckfox_image(p)]
            if latest_only:
                candidates = superseded(packages)
            else:
                candidates = superseded(images)
                if not luckfox_only:
                    candidates.update({p['slug_perm']: (p, None) for p in packages
                                       if not luckfox_image(p) and eligible(p, cutoff)})
            kept = [identifier for identifier, (package, _) in candidates.items() if protected(package, now)]
            for identifier in kept:
                del candidates[identifier]
            matched += len(candidates)
            print(f"  {len(packages)} packages; {len(candidates)} candidates; "
                  f"{len(kept)} kept for image runs and release stages", flush=True)
            for identifier, (package, keeper) in candidates.items():
                package_path = path + quote(identifier, safe="") + "/"
                ref = f"{owner}/{slug}/{identifier}"
                try:
                    if dry_run:
                        print(f"  Would delete {ref} ({package.get('filename', '')})", flush=True)
                        continue
                    current, _ = client.request(package_path)
                    if not isinstance(current, dict):
                        raise RuntimeError(f"Unexpected package response for {ref}")
                    if keeper is not None:
                        keeper_path = path + quote(keeper["slug_perm"], safe="") + "/"
                        live_keeper, _ = client.request(keeper_path)
                        qualifies = isinstance(live_keeper, dict) and still_superseded(
                            current, live_keeper, package,
                        )
                    else:
                        qualifies = eligible(current, cutoff)
                    if not qualifies or protected(current, now):
                        print(f"  Keeping {ref}: metadata changed", flush=True)
                        continue
                    client.request(package_path, method="DELETE")
                    deleted += 1
                    print(f"  Deleted {ref}", flush=True)
                except Exception as exc:
                    failures += 1
                    print(f"  Failed {ref}: {exc}", file=sys.stderr, flush=True)
        except Exception as exc:
            failures += 1
            print(f"Failed to scan {owner}/{slug}: {exc}", file=sys.stderr, flush=True)
    print(
        f"Finished: repositories={len(repos)}, candidates={matched}, "
        f"deleted={deleted}, failures={failures}, dry_run={dry_run}", flush=True,
    )
    return 1 if failures else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--owner", default=os.environ.get("CLOUDSMITH_OWNER", "openhd"))
    parser.add_argument("--delete", action="store_true", help="Delete matches (default: dry run)")
    parser.add_argument('--luckfox-images-only', action='store_true',
                        help='Only retain newest finished Luckfox images in dev-release')
    args = parser.parse_args()
    api_key = os.environ.get("CLOUDSMITH_API_KEY", "").strip()
    if not api_key or not args.owner.strip():
        parser.error("CLOUDSMITH_API_KEY and a non-empty owner are required")
    cutoff = month_ago(datetime.now(timezone.utc))
    print(f"Policy: downloads == 0 and uploaded_at < {cutoff.isoformat()}", flush=True)
    print("x21 override: keep the newest upload of each package; remove superseded uploads", flush=True)
    print('Luckfox images: keep newest per platform/file; preserve reusable bases and SDKs', flush=True)
    print(f"Always kept: tags keep-*, and run-YYYYMMDD for {RUN_TAG_DAYS} days (packages of image runs)", flush=True)
    try:
        client = Cloudsmith(api_key)
        owner = args.owner.strip()
        report_quota(client, owner)
        result = cleanup(client, owner, cutoff, not args.delete, args.luckfox_images_only)
        if args.delete:
            report_quota(client, owner)
        return result
    except Exception as exc:
        print(f"Cleanup failed: {exc}", file=sys.stderr, flush=True)
        return 1


if __name__ == "__main__":
    sys.exit(main())
