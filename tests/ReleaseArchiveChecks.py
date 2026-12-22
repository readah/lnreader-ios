#!/usr/bin/env python3
"""Small synthetic archive fixtures; no device or user data required."""
from io import BytesIO
from pathlib import Path
import plistlib
import runpy
import unittest
import zipfile

checker = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/check-ipa.py"))
inspect_ipa, PREFIX = checker["inspect_ipa"], checker["PREFIX"]
VERSION = {"CFBundleShortVersionString": "2.5.0", "CFBundleVersion": "32"}


def fixture(binary="LNReader", data=b"binary", **overrides):
    info = {**VERSION, "CFBundleIdentifier": "com.lnreader.app", "CFBundleExecutable": "LNReader",
            "CFBundlePackageType": "APPL", "MinimumOSVersion": "26.0",
            "CFBundleSupportedPlatforms": ["iPhoneOS"], **overrides}
    output = BytesIO()
    with zipfile.ZipFile(output, "w") as ipa:
        ipa.writestr(PREFIX + "Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        ipa.writestr(PREFIX + binary, data)
        ipa.writestr(PREFIX + "Assets.car", b"assets")
    return output


class ReleaseArchiveChecks(unittest.TestCase):
    def test_valid(self):
        self.assertEqual(inspect_ipa(fixture(), VERSION)["CFBundleVersion"], "32")

    def test_wrong_build_or_version(self):
        for change in ({"CFBundleVersion": "31"}, {"CFBundleShortVersionString": "2.4.3"}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                inspect_ipa(fixture(**change), VERSION)

    def test_simulator_or_wrong_executable(self):
        for change in ({"CFBundleSupportedPlatforms": ["iPhoneSimulator"]}, {"CFBundleExecutable": "debug"}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                inspect_ipa(fixture(**change), VERSION)

    def test_missing_or_empty_binary(self):
        for change in ({"binary": "LNReader.debug.dylib"}, {"data": b""}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                inspect_ipa(fixture(**change), VERSION)


if __name__ == "__main__":
    unittest.main()
