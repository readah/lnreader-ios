#!/usr/bin/env python3
"""Validate the isolated physical-device preview and optionally pack its unsigned IPA."""

import argparse
import os
from pathlib import Path
import plistlib
import stat
import struct
import tempfile
import zipfile

NAME = "LNReaderBloodPreview"
BUNDLE = "org.readah.lnreader.bloodpreview"
MINIMUM = "26.0"
PREFIX = f"Payload/{NAME}.app/"
HEADER = struct.Struct("<IiiIIIII")
LOAD = struct.Struct("<II")
BUILD_VERSION = struct.Struct("<IIIIII")


def verify_executable(binary):
    """Accept a thin little-endian arm64 Mach-O executable built for iPhoneOS 26."""
    with binary.open("rb") as executable:
        head = executable.read(HEADER.size)
        if len(head) != HEADER.size:
            raise ValueError("truncated Mach-O header")
        magic, cpu, _, kind, count, size, _, _ = HEADER.unpack(head)
        if (magic, cpu, kind) != (0xFEEDFACF, 0x0100000C, 2):
            raise ValueError("preview is not a thin arm64 Mach-O executable")
        if size > binary.stat().st_size - HEADER.size or count > size // LOAD.size:
            raise ValueError("invalid Mach-O load command table")
        commands = executable.read(size)
        start = 0
        versions = []
        for _ in range(count):
            if start + LOAD.size > size:
                raise ValueError("truncated Mach-O load command")
            command, length = LOAD.unpack_from(commands, start)
            if length < LOAD.size or length % 8 or length > size - start:
                raise ValueError("invalid Mach-O load command length")
            if command == 0x32:  # LC_BUILD_VERSION
                if length < BUILD_VERSION.size:
                    raise ValueError("truncated LC_BUILD_VERSION")
                _, _, platform, minimum, sdk, tools = BUILD_VERSION.unpack_from(commands, start)
                if length != BUILD_VERSION.size + 8 * tools:
                    raise ValueError("invalid LC_BUILD_VERSION tools")
                versions.append((platform, minimum, sdk))
            start += length
        if start != size or len(versions) != 1:
            raise ValueError("missing or ambiguous Mach-O platform")
        platform, minimum, sdk = versions[0]
        if platform != 2 or minimum != 26 << 16 or sdk < minimum:
            raise ValueError("Mach-O is not an iPhoneOS 26.0 device build (simulators are rejected)")


def validate_app(app, source):
    if app.is_symlink() or app.name != f"{NAME}.app" or not app.is_dir():
        raise ValueError("expected the isolated preview .app")
    with (app / "Info.plist").open("rb") as metadata:
        info = plistlib.load(metadata)
    with source.open("rb") as original:
        expected = plistlib.load(original)
    required = {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleExecutable": NAME,
        "CFBundlePackageType": "APPL",
        "MinimumOSVersion": MINIMUM,
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
    }
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        required[key] = expected[key]
    for key, value in required.items():
        if info.get(key) != value:
            raise ValueError(f"{key}: {info.get(key)!r} != {value!r}")
    binary = app / NAME
    if binary.is_symlink() or not binary.is_file() or not binary.stat().st_mode & 0o111:
        raise ValueError("missing or non-executable preview binary")
    verify_executable(binary)
    return info


def pack_unsigned(app, source, output):
    info = validate_app(app, source)
    # The standalone target has no nested frameworks, entitlements or resources
    # with symlinks. Fail rather than silently discarding a future signing artifact.
    members = sorted(app.rglob("*"))
    for path in members:
        if path.is_symlink() or not (path.is_file() or path.is_dir()):
            raise ValueError(f"unexpected non-regular bundle member: {path.name}")
        if path.name in {"embedded.mobileprovision", "_CodeSignature", "CodeResources"}:
            raise ValueError("refusing to package a signed/provisioned preview")
    fd, temporary = tempfile.mkstemp(prefix=".blood-preview-", suffix=".ipa", dir=output.parent)
    os.close(fd)
    try:
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            # Stable paths, ordering, permissions and timestamps. The app executable
            # itself is whatever Xcode produced; packaging does not modify it.
            for name in ("Payload/", PREFIX):
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = ((stat.S_IFDIR | 0o755) << 16) | 0x10
                archive.writestr(entry, b"")
            for path in members:
                relative = path.relative_to(app).as_posix()
                directory = path.is_dir()
                entry = zipfile.ZipInfo(PREFIX + relative + ("/" if directory else ""))
                entry.create_system = 3
                mode = 0o755 if directory or path.stat().st_mode & 0o111 else 0o644
                entry.external_attr = ((stat.S_IFDIR if directory else stat.S_IFREG) | mode) << 16
                if directory:
                    entry.external_attr |= 0x10
                    archive.writestr(entry, b"")
                else:
                    entry.compress_type = zipfile.ZIP_DEFLATED
                    with path.open("rb") as stream, archive.open(entry, "w") as destination:
                        # Stream, rather than holding the whole linked executable in memory.
                        while chunk := stream.read(1024 * 1024):
                            destination.write(chunk)
        with zipfile.ZipFile(temporary) as archive:
            names = archive.namelist()
            if len(names) != len(set(names)) or any(not n.startswith("Payload/") for n in names):
                raise ValueError("unexpected IPA archive members")
            for name in ("Info.plist", NAME):
                if names.count(PREFIX + name) != 1:
                    raise ValueError(f"missing or duplicate IPA member: {name}")
            if plistlib.loads(archive.read(PREFIX + "Info.plist")) != info or archive.testzip():
                raise ValueError("IPA failed metadata or CRC validation")
        os.replace(temporary, output)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("source_plist", type=Path)
    parser.add_argument("output", nargs="?", type=Path, help="optional unsigned IPA destination")
    args = parser.parse_args()
    try:
        info = (pack_unsigned(args.app, args.source_plist, args.output)
                if args.output else validate_app(args.app, args.source_plist))
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Blood preview: {error}\n")
    print("PASS: iPhoneOS arm64", info["CFBundleIdentifier"], info["CFBundleShortVersionString"],
          f'({info["CFBundleVersion"]})')


if __name__ == "__main__":
    main()
