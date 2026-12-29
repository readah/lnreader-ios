#!/usr/bin/env python3
"""Derive the isolated iOS app's metadata from the same target's authoritative Info.plist."""

import argparse
from pathlib import Path
import plistlib
import subprocess

BUNDLE = "org.readah.lnreader.bloodpreview"


def variant(info):
    # Fail if upstream's app-link or background-task contracts change, rather
    # than stealing a production link or scheduling another app's identifier.
    entry, = info["CFBundleURLTypes"]
    if entry["CFBundleURLSchemes"] != ["lnreader"]:
        raise ValueError("unexpected production URL schemes")
    entry["CFBundleURLSchemes"] = ["lnreader-blood"]
    entry["CFBundleURLName"] = BUNDLE + ".entry"
    expected = ["com.lnreader.library.refresh", "com.lnreader.chapter.downloads",
                "$(PRODUCT_BUNDLE_IDENTIFIER).continued.*"]
    if info["BGTaskSchedulerPermittedIdentifiers"] != expected:
        raise ValueError("unexpected production background task identifiers")
    info["BGTaskSchedulerPermittedIdentifiers"] = [
        BUNDLE + ".library.refresh", BUNDLE + ".chapter.downloads", expected[-1]]
    # File import should accept the established formats, not compete with the
    # regular reader to own their type declarations on the same device.
    if "UTExportedTypeDeclarations" in info:
        info["UTImportedTypeDeclarations"] = (info.get("UTImportedTypeDeclarations", [])
                                               + info.pop("UTExportedTypeDeclarations"))
    return info


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("blood_source", type=Path)
    args = parser.parse_args()
    info = variant(plistlib.loads(args.source.read_bytes()))
    info["LNReaderBloodNotices"] = {
        name: subprocess.check_output(["git", "-C", str(args.blood_source), "show", "HEAD:" + name]).decode()
        for name in ("LICENSE", "UNICODE-LICENSE.txt", "THIRD-PARTY-NOTICES.md")
    }
    data = plistlib.dumps(info)
    if not args.output.exists() or args.output.read_bytes() != data:
        args.output.write_bytes(data)
