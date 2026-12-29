"""Synthetic packaging tests only: fixture Mach-O headers are not runnable binaries."""
import importlib.util
from pathlib import Path
import plistlib
import stat
import struct
import tempfile
import unittest
import zipfile

HERE = Path(__file__).parent
spec = importlib.util.spec_from_file_location("pack", HERE / "pack-device.py")
pack = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pack)


class DevicePackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = self.root / f"{pack.NAME}.app"
        self.app.mkdir()
        self.source = HERE / "ios" / "Info.plist"
        self.output = self.root / "fixture.ipa"
        self.info = plistlib.loads(self.source.read_bytes())
        self.info["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
        self.write_info()
        self.binary = self.app / pack.NAME
        self.write_macho()

    def write_info(self):
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))

    def write_macho(self, platform=2, cpu=0x0100000C, minimum=26 << 16):
        # Deliberately header-only: exercises the same architecture/platform parser
        # without falsely creating or claiming to build an actual iOS executable.
        version = struct.pack("<IIIIII", 0x32, 24, platform, minimum, 26 << 16, 0)
        self.binary.write_bytes(struct.pack("<IiiIIIII", 0xFEEDFACF, cpu, 0, 2, 1, len(version), 0, 0) + version)
        self.binary.chmod(0o755)

    def test_zip_is_deterministic_and_keeps_executable_bit(self):
        pack.pack_unsigned(self.app, self.source, self.output)
        content = self.output.read_bytes()
        pack.pack_unsigned(self.app, self.source, self.output)
        self.assertEqual(self.output.read_bytes(), content)
        with zipfile.ZipFile(self.output) as archive:
            self.assertEqual(archive.namelist(), ["Payload/", pack.PREFIX,
                                                 pack.PREFIX + "Info.plist", pack.PREFIX + pack.NAME])
            member = archive.getinfo(pack.PREFIX + pack.NAME)
            self.assertTrue((member.external_attr >> 16) & stat.S_IXUSR)
            self.assertIsNone(archive.testzip())
            self.assertEqual(archive.read(pack.PREFIX + pack.NAME), self.binary.read_bytes())

    def test_reject_simulator_even_with_device_plist(self):
        self.write_macho(platform=7)
        with self.assertRaisesRegex(ValueError, "iPhoneOS"):
            pack.pack_unsigned(self.app, self.source, self.output)
        self.assertFalse(self.output.exists())

    def test_reject_wrong_cpu_and_deployment(self):
        self.write_macho(cpu=0x01000007)
        with self.assertRaisesRegex(ValueError, "arm64"):
            pack.validate_app(self.app, self.source)
        self.write_macho(minimum=25 << 16)
        with self.assertRaisesRegex(ValueError, "26.0"):
            pack.validate_app(self.app, self.source)

    def test_reject_different_bundle_and_platform(self):
        self.info["CFBundleIdentifier"] = "com.lnreader.app"
        self.write_info()
        with self.assertRaisesRegex(ValueError, "CFBundleIdentifier"):
            pack.validate_app(self.app, self.source)
        self.info["CFBundleIdentifier"] = pack.BUNDLE
        self.info["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
        self.write_info()
        with self.assertRaisesRegex(ValueError, "CFBundleSupportedPlatforms"):
            pack.validate_app(self.app, self.source)

    def test_reject_provisioning_and_preserve_previous_archive(self):
        pack.pack_unsigned(self.app, self.source, self.output)
        previous = self.output.read_bytes()
        (self.app / "embedded.mobileprovision").write_bytes(b"fixture")
        with self.assertRaisesRegex(ValueError, "signed/provisioned"):
            pack.pack_unsigned(self.app, self.source, self.output)
        self.assertEqual(self.output.read_bytes(), previous)

    def test_reject_malformed_load_commands(self):
        self.binary.write_bytes(self.binary.read_bytes()[:-1])
        with self.assertRaisesRegex(ValueError, "invalid Mach-O"):
            pack.validate_app(self.app, self.source)
        self.write_macho()
        self.binary.chmod(0o644)
        with self.assertRaisesRegex(ValueError, "non-executable"):
            pack.validate_app(self.app, self.source)


if __name__ == "__main__":
    unittest.main()
