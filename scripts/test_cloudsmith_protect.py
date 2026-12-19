"""Packages of image runs are tagged, and cleanup keeps tagged packages."""

import contextlib
import io
import unittest
from datetime import datetime, timezone

from cloudsmith_cleanup import cleanup, protected
from cloudsmith_protect import TAG, matches, pins_from_lines, pins_of, protect

NOW = datetime(2026, 12, 11, 12, tzinfo=timezone.utc)


def deb(identifier, name, version, tags=None, downloads=0, uploaded="2026-09-03T12:00:00Z", release=None):
    return {"slug_perm": identifier, "name": name, "version": version, "release": release,
            "downloads": downloads, "uploaded_at": uploaded, "tags": tags or {}, "tags_immutable": {}}


class FakeCloudsmith:
    """Two repositories; records searches, tag requests and deletions."""

    def __init__(self, packages):
        self.packages = packages
        self.queries, self.tagged, self.deleted = [], [], []

    def list_all(self, path, query=None):
        if path.startswith("/repos/"):
            return [{"slug": repo} for repo in self.packages]
        repo = path.split("/")[3]
        self.queries.append((repo, query))
        return list(self.packages.get(repo, []))

    def request(self, path, method="GET", body=None):
        if method == "POST":
            self.tagged.append((path, body))
            return {}, {}
        if method == "DELETE":
            self.deleted.append(path)
            return None, {}
        identifier = path.rstrip("/").split("/")[-1]
        return next(p for ps in self.packages.values() for p in ps if p["slug_perm"] == identifier), {}


def quiet(function, *args, **kwargs):
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        return function(*args, **kwargs)


class ProtectTests(unittest.TestCase):
    def test_pins_of_a_manifest(self):
        manifest = {"images": {"pi": ["openhd=3.0-1", "qopenhd=3.0-2"], "rock": ["openhd=3.0-1"]}}
        self.assertEqual(pins_of(manifest), [("openhd", "3.0-1"), ("qopenhd", "3.0-2")])
        for bad in ({}, {"images": []}, {"images": {"pi": "openhd=1"}}, {"images": {"pi": ["openhd"]}}):
            with self.assertRaises(ValueError):
                pins_of(bad)

    def test_pins_of_a_pin_file(self):
        self.assertEqual(pins_from_lines("openhd=3.0-1\n\nopen-hd-web-ui=1:4.2.318\n"),
                         [("open-hd-web-ui", "1:4.2.318"), ("openhd", "3.0-1")])
        with self.assertRaises(ValueError):
            pins_from_lines("openhd\n")

    def test_versions_match_exactly(self):
        self.assertTrue(matches(deb("a", "openhd", "3.0-1"), "openhd", "3.0-1"))
        # Cloudsmith keeps the epoch in the version, or in its own field
        self.assertTrue(matches(deb("a", "web-ui", "1:4.2.318"), "web-ui", "1:4.2.318"))
        self.assertTrue(matches(dict(deb("a", "x20", "4.2-1"), epoch=1), "x20", "1:4.2-1"))
        # As Cloudsmith reports openhd-x20: the release repeats the end of the version
        x20 = deb("2VTKaXZQPmOu", "openhd-x20", "3.0-beta4-202612070110-39979600", release="39979600")
        self.assertTrue(matches(x20, "openhd-x20", "3.0-beta4-202612070110-39979600"))
        self.assertFalse(matches(x20, "openhd-x20", "3.0-beta4-202612070110-39979600-39979600"))
        self.assertFalse(matches(deb("a", "web-ui", "4.2.318"), "web-ui", "1:4.2.318"))
        self.assertFalse(matches(deb("a", "web-ui", "1:4.2.318"), "web-ui", "4.2.318"))
        # Cloudsmith searches as text, so longer versions and other names come back too
        self.assertFalse(matches(deb("a", "openhd", "3.0-10"), "openhd", "3.0-1"))
        self.assertFalse(matches(deb("a", "openhd-x20", "3.0-1"), "openhd", "3.0-1"))

    def test_tags_every_upload_once_and_reports_missing(self):
        client = FakeCloudsmith({
            "dev-release": [deb("bookworm", "openhd", "3.0-1"), deb("bullseye", "openhd", "3.0-1"),
                            deb("newer", "openhd", "3.0-10"),
                            deb("done", "qopenhd", "3.0-2", tags={"info": ["run-20261211"]})],
            "release": [],
        })
        pins = [("openhd", "3.0-1"), ("qopenhd", "3.0-2"), ("gone", "1.0")]
        tagged, missing = quiet(protect, client, "openhd", ["dev-release", "release"], pins, ["run-20261211"])
        self.assertEqual(tagged, 2)
        self.assertEqual(missing, ["gone=1.0"])
        self.assertEqual([path.split("/")[4] for path, _ in client.tagged], ["bookworm", "bullseye"])
        self.assertEqual(client.tagged[0][1], {"action": "Add", "tags": ["run-20261211"], "is_immutable": False})
        self.assertIn(("dev-release", 'name:^openhd$ AND version:"3.0-1"'), client.queries)

    def test_dry_run_tags_nothing(self):
        client = FakeCloudsmith({"dev-release": [deb("a", "openhd", "3.0-1")]})
        tagged, missing = quiet(protect, client, "openhd", ["dev-release"], [("openhd", "3.0-1")],
                                ["keep-3.0.0-rc1"], dry_run=True)
        self.assertEqual((tagged, missing, client.tagged), (0, [], []))

    def test_tag_names(self):
        for good in ("run-20261211", "keep-3.0.0-rc1", "keep-3.0.0"):
            self.assertTrue(TAG.fullmatch(good), good)
        for bad in ("run-2026121", "keep-", "keep 3.0", "release", "run-20261211x"):
            self.assertFalse(TAG.fullmatch(bad), bad)


class CleanupKeepsTaggedPackages(unittest.TestCase):
    def test_protected(self):
        self.assertTrue(protected(deb("a", "o", "1", {"info": ["keep-3.0.0-rc1"]}), NOW))
        self.assertTrue(protected(dict(deb("a", "o", "1"), tags_immutable={"info": ["keep-3.0.0"]}), NOW))
        self.assertTrue(protected(deb("a", "o", "1", {"info": ["run-20261028"]}), NOW))   # 44 days
        self.assertFalse(protected(deb("a", "o", "1", {"info": ["run-20261026"]}), NOW))  # 46 days
        self.assertFalse(protected(deb("a", "o", "1", {"info": ["run-20261399"]}), NOW))
        self.assertFalse(protected(deb("a", "o", "1", {"version": ["latest"]}), NOW))
        self.assertFalse(protected(deb("a", "o", "1"), NOW))

    def test_cleanup_skips_them(self):
        client = FakeCloudsmith({"dev-release": [
            deb("unused", "openhd", "3.0-1"),
            deb("stage", "openhd", "3.0-2", {"info": ["keep-3.0.0-rc1"]}),
            deb("recent-run", "openhd", "3.0-3", {"info": ["run-20261201"]}),
            deb("old-run", "openhd", "3.0-4", {"info": ["run-20260901"]}),
        ]})
        cutoff = datetime(2026, 11, 11, 12, tzinfo=timezone.utc)
        self.assertEqual(quiet(cleanup, client, "openhd", cutoff, False, now=NOW), 0)
        self.assertEqual(sorted(path.split("/")[-2] for path in client.deleted), ["old-run", "unused"])

    def test_tag_added_after_listing_still_keeps_it(self):
        listed = deb("late", "openhd", "3.0-1")
        client = FakeCloudsmith({"dev-release": [listed]})
        tagged = dict(listed, tags={"info": ["run-20261211"]})
        client.request = lambda path, method="GET", body=None: (
            (client.deleted.append(path), (None, {}))[1] if method == "DELETE" else (tagged, {}))
        cutoff = datetime(2026, 11, 11, 12, tzinfo=timezone.utc)
        quiet(cleanup, client, "openhd", cutoff, False, now=NOW)
        self.assertEqual(client.deleted, [])


if __name__ == "__main__":
    unittest.main()
