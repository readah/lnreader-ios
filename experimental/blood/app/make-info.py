#!/usr/bin/env python3
"""Validate the Blood app metadata and attach pinned toolchain license notices."""

import argparse
from pathlib import Path
import plistlib
import subprocess

BUNDLE = "org.readah.lnreader.bloodpreview"


def variant(info):
    # Refuse an accidental regular app scheme/task identity or exported type.
    entry, = info["CFBundleURLTypes"]
    if entry["CFBundleURLSchemes"] != ["lnreader-blood"] or entry["CFBundleURLName"] != BUNDLE + ".entry":
        raise ValueError("expected isolated Blood URL scheme")
    expected = [BUNDLE + ".library.refresh", BUNDLE + ".chapter.downloads",
                "$(PRODUCT_BUNDLE_IDENTIFIER).continued.*"]
    if info["BGTaskSchedulerPermittedIdentifiers"] != expected:
        raise ValueError("expected isolated Blood background task identifiers")
    if "UTExportedTypeDeclarations" in info or "UTImportedTypeDeclarations" not in info:
        raise ValueError("Blood must import the established backup types")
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
