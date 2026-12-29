"""Exercise the dependency bootstrap through install-fast.sh without an Apple SDK."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent

# Test doubles stop deliberately at the compiler build boundary. Real Blood
# provenance/frozen behavior is tested separately against a fresh package cache.
TOOLS = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
name = Path(sys.argv[0]).name
args = sys.argv[1:]
if name == "uname":
    print("Darwin" if args == ["-s"] else "arm64")
elif name == "git":
    if "rev-parse" in args:
        print("5e39bf1df33b6f948a10ad29dc8060682bf0233d")
    else:
        assert "status" in args
elif name == "xcrun":
    assert args[:2] == ["--sdk", "iphoneos"]
    print("26.0" if args[-1] == "--show-sdk-version" else "/mock/iPhoneOS.sdk")
elif name == "blood":
    receipt = Path(os.environ["TEST_RECEIPT"])
    lock = Path("package.lock")
    assert os.environ["BLOOD_PKG_OFFICIAL_REPO"] == os.environ["BLOOD_SOURCE"]
    assert os.environ["BLOOD_PKG_ALLOW_LOCAL"] == "0"
    assert os.environ["BLOOD_PKG_CACHE"] == os.environ["TEST_EXPECT_CACHE"]
    with open(os.environ["TEST_CALLS"], "a") as log:
        log.write(json.dumps(args) + "\\n")
    if args == ["pkg", "fetch"]:
        assert lock.is_file()
        if os.environ.get("TEST_MUTATE_LOCK"):
            lock.write_bytes(lock.read_bytes() + b"\\n")
        receipt.touch()
    else:
        assert receipt.is_file()
        assert "--frozen" in args and "build" in args and "--offline" in args
        assert args[args.index("--target") + 1] == "ios-arm64"
        print("Reached frozen device build (test double)", file=sys.stderr)
        sys.exit(71)
else:
    raise AssertionError(name)
"""


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.workspace = Path(temporary.name)
        self.preview = self.workspace / "repository" / "experimental/blood/ui/preview"
        shutil.copytree(HERE, self.preview, ignore=shutil.ignore_patterns("__pycache__"))
        self.lock = self.preview.parent / "package.lock"
        shutil.copy2(HERE.parent / "package.lock", self.lock)
        self.original = self.lock.read_bytes()
        source = self.workspace / "pinned-renderer"
        for file in ("ios/BloodViewController.m", "mac/metal_mac.m"):
            path = source / "pkg/ui" / file
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        bin_dir = self.workspace / "bin"
        bin_dir.mkdir()
        mock = bin_dir / "mock"
        mock.write_text(TOOLS)
        mock.chmod(0o755)
        for name in ("uname", "git", "xcrun", "blood", "xcodebuild"):
            (bin_dir / name).symlink_to(mock)
        self.receipt = self.workspace / "receipt"
        self.calls = self.workspace / "calls"
        home = self.workspace / "home"
        default_cache = home / "Library/Caches/org.readah.lnreader.bloodpreview/v0.0.26/pkgs"
        self.env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"],
                        HOME=str(home), BLOOD=str(bin_dir / "blood"), BLOOD_SOURCE=str(source),
                        BLOOD_PKG_OFFICIAL_REPO="https://must-not-be-used.invalid",
                        BLOOD_PKG_ALLOW_LOCAL="1", BLOOD_PKG_CACHE="",
                        TEST_EXPECT_CACHE=str(default_cache),
                        TEST_RECEIPT=str(self.receipt), TEST_CALLS=str(self.calls))

    def invoke(self, **extra_env):
        self.calls.write_text("")
        result = subprocess.run([str(self.preview / "install-fixture.sh"), "--ipa"],
                                cwd=self.workspace, env=dict(self.env, **extra_env),
                                text=True, capture_output=True)
        calls = [json.loads(line) for line in self.calls.read_text().splitlines()]
        return result, calls

    def test_fresh_and_warm_cache_reach_frozen_build(self):
        self.assertFalse(self.receipt.exists())
        for _ in range(2):
            result, calls = self.invoke()
            self.assertEqual(result.returncode, 71, result.stderr)
            self.assertIn("Reached frozen device build", result.stderr)
            self.assertEqual(calls[0], ["pkg", "fetch"])
            self.assertIn("--frozen", calls[1])
            self.assertTrue(self.receipt.is_file())
            self.assertEqual(self.lock.read_bytes(), self.original)

    def test_explicit_cache_is_respected(self):
        cache = str(self.workspace / "custom-cache")
        result, calls = self.invoke(BLOOD_PKG_CACHE=cache, TEST_EXPECT_CACHE=cache)
        self.assertEqual(result.returncode, 71, result.stderr)
        self.assertEqual(calls[0], ["pkg", "fetch"])

    def test_checkout_path_with_spaces_is_rejected_before_fetch(self):
        link = self.workspace / "pinned renderer"
        link.symlink_to(self.env["BLOOD_SOURCE"])
        result, calls = self.invoke(BLOOD_SOURCE=str(link))
        self.assertEqual(result.returncode, 1)
        self.assertIn("whitespace-free checkout path", result.stderr)
        self.assertEqual(calls, [])

    def test_changed_lock_fails_before_build(self):
        result, calls = self.invoke(TEST_MUTATE_LOCK="1")
        self.assertEqual(result.returncode, 1)
        self.assertIn("changed package.lock; refusing to build", result.stderr)
        self.assertEqual(calls, [["pkg", "fetch"]])

    def test_missing_lock_fails_before_fetch(self):
        self.lock.unlink()
        result, calls = self.invoke()
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing checked-in Blood UI package.lock", result.stderr)
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
