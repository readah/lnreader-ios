#!/usr/bin/env python3
"""Validate the packaged device app, not just matching text in an unzip listing."""
import argparse
import plistlib
import re
import zipfile

PREFIX = "Payload/LNReader.app/"


def inspect_ipa(archive, expected):
    with zipfile.ZipFile(archive) as ipa:
        for name in ("Info.plist", "LNReader", "Assets.car"):
            path = PREFIX + name
            if ipa.namelist().count(path) != 1 or ipa.getinfo(path).file_size == 0:
                raise ValueError(f"missing, duplicated or empty archive member: {path}")
        info = plistlib.loads(ipa.read(PREFIX + "Info.plist"))
        for field in ("CFBundleShortVersionString", "CFBundleVersion"):
            if not expected.get(field) or info.get(field) != expected[field]:
                raise ValueError(f"{field}: packaged {info.get(field)!r} != source {expected.get(field)!r}")
        if (info.get("CFBundleExecutable") != "LNReader" or info.get("CFBundlePackageType") != "APPL"
                or info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]):
            raise ValueError("IPA does not contain the expected iPhoneOS app")
        if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", str(info.get("MinimumOSVersion", ""))):
            raise ValueError("missing or invalid MinimumOSVersion")
        return info


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa")
    parser.add_argument("source_plist")
    args = parser.parse_args()
    with open(args.source_plist, "rb") as source:
        info = inspect_ipa(args.ipa, plistlib.load(source))
    print("PASS: packaged", info["CFBundleIdentifier"], info["CFBundleShortVersionString"],
          f'({info["CFBundleVersion"]}), iOS {info["MinimumOSVersion"]}+')
