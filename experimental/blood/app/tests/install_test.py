"""Physical-device installer contract. Apple commands are explicit test doubles, not a device build."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[4]
BUNDLE = "org.readah.lnreader.bloodpreview"
DOUBLE = r'''#!/usr/bin/env python3
import json, os, plistlib, struct, sys
from pathlib import Path
tool = Path(sys.argv[0]).name
a = sys.argv[1:]
log = Path(os.environ["CALL_LOG"])
with log.open("a") as file:
    file.write(json.dumps([tool, *a]) + "\n")
def arg(name):
    return a[a.index(name) + 1]
if tool == "uname":
    print("Darwin" if a == ["-s"] else "arm64")
elif tool == "git":
    if "rev-parse" in a:
        print("0" * 40 if os.getenv("WRONG_SOURCE") else "5e39bf1df33b6f948a10ad29dc8060682bf0233d")
    elif "show" in a:
        assert a[-1] in {"HEAD:LICENSE", "HEAD:UNICODE-LICENSE.txt", "HEAD:THIRD-PARTY-NOTICES.md"}
        print("fixture attribution")
    else:
        assert "status" in a and "pkg/ui" in a
elif tool == "blood":
    if a == ["version"]:
        print("blood 0.0.26")
    elif a == ["pkg", "fetch"]:
        assert Path(os.environ["BLOOD_PKG_OFFICIAL_REPO"]) == Path(os.environ["BLOOD_SOURCE"])
        assert os.environ["BLOOD_PKG_ALLOW_LOCAL"] == "0"
        Path(os.environ["BLOOD_PKG_CACHE"]).mkdir(parents=True, exist_ok=True)
        (Path(os.environ["BLOOD_PKG_CACHE"]) / "receipt").touch()
        if os.getenv("MUTATE_LOCK"):
            with Path("package.lock").open("ab") as lock: lock.write(b"\n")
    else:
        assert arg("--target") == "ios-arm64" and "--offline" in a
        if arg("build") == "lnreader.productui":
            assert "--frozen" in a and arg("--rt-prefix") == "lnr_product_ui"
            assert (Path(os.environ["BLOOD_PKG_CACHE"]) / "receipt").is_file()
        else:
            assert arg("build") == "lnreader"
        Path(arg("--emit-header")).write_text("/* test header */")
        Path(arg("-o")).write_bytes(b"test archive")
elif tool == "xcrun":
    if a[:2] == ["--sdk", "iphoneos"]:
        if a[-1] == "--show-sdk-path": print("/fake/iPhoneOS.sdk")
        elif a[-1] == "--show-sdk-version": print("26.1")
        elif a[2] in {"clang", "libtool"}:
            if a[2] == "clang":
                assert arg("-target") == "arm64-apple-ios26.0" and "-std=c23" in a and "-fobjc-arc" in a
                assert Path(arg("-c")).is_file()
            Path(arg("-o")).write_bytes(b"test binary")
        else: raise AssertionError(a)
    elif a[:3] == ["devicectl", "list", "devices"]:
        Path(arg("--json-output")).write_text(json.dumps({"result":{"devices":[{
            "identifier":"FAKE-DEVICE","deviceProperties":{"name":"Test Phone"},
            "connectionProperties":{"pairingState":"paired","tunnelState":"connected"},
            "hardwareProperties":{"reality":"physical","udid":"FAKE-UDID"}}]}}))
    elif a[:4] == ["devicectl","device","install","app"]:
        assert arg("--device") == "FAKE-DEVICE" and Path(a[-1]).is_dir()
    elif a[:4] == ["devicectl","device","process","launch"]:
        assert arg("--device") == "FAKE-DEVICE" and a[-1] == "org.readah.lnreader.bloodpreview"
    else: raise AssertionError(a)
elif tool == "xcodebuild":
    assert arg("-configuration") == "Blood" and arg("-scheme") == "LNReader"
    assert arg("-sdk") == "iphoneos" and a[-1] == "build"
    assert "-onlyUsePackageVersionsFromResolvedFile" in a and "BLOOD_PREPARED=YES" in a
    root = Path(arg("-project")).parent
    info = plistlib.loads((root / ".build/blood-app/Info.plist").read_bytes())
    assert info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["lnreader-blood"]
    assert info["BGTaskSchedulerPermittedIdentifiers"][:2] == [
        "org.readah.lnreader.bloodpreview.library.refresh", "org.readah.lnreader.bloodpreview.chapter.downloads"]
    assert len(info["LNReaderBloodNotices"]) == 3
    assert "UTImportedTypeDeclarations" in info and "UTExportedTypeDeclarations" not in info
    name = "LNReaderBloodPreview"
    app = Path(arg("-derivedDataPath"))/"Build/Products/Blood-iphoneos"/(name+".app")
    app.mkdir(parents=True, exist_ok=True)
    info.update(CFBundleIdentifier="com.other.app" if os.getenv("WRONG_PRODUCT") else "org.readah.lnreader.bloodpreview",
                CFBundlePackageType="APPL", CFBundleExecutable=name, MinimumOSVersion="26.0",
                CFBundleSupportedPlatforms=["iPhoneOS"])
    (app/"Info.plist").write_bytes(plistlib.dumps(info))
    version = struct.pack("<IIIIII", 0x32, 24, 2, 26 << 16, 26 << 16, 0)
    (app/name).write_bytes(struct.pack("<IiiIIIII", 0xFEEDFACF,0x0100000C,0,2,1,len(version),0,0)+version)
    (app/name).chmod(0o755)
    if not "CODE_SIGNING_ALLOWED=NO" in a:
        assert arg("-destination") == "id=FAKE-DEVICE" and "-allowProvisioningUpdates" in a
        (app/"embedded.mobileprovision").write_bytes(b"test profile")
    else:
        assert arg("-destination") == "generic/platform=iOS"
elif tool == "codesign":
    assert a[:2] == ["--verify", "--strict"]
else: raise AssertionError(tool)
'''


class Installer(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        self.root = base / "repo with spaces"
        self.home = base / "home"
        self.log = base / "calls"
        self.log.touch()
        self.source = base / "blood"
        (self.source / "pkg/ui/mac").mkdir(parents=True)
        (self.source / "pkg/ui/mac/metal_mac.m").write_text("/* test renderer */")
        for name in ("scripts/install-blood.sh", "scripts/install-release.sh", "scripts/build-ipa.sh", "scripts/lib/pick-device.py",
                     "experimental/blood/ui/preview/pack-device.py","experimental/blood/ui/preview/install-fast.sh",
                     "experimental/blood/app/prepare.sh","experimental/blood/app/make-info.py",
                     "experimental/blood/app/core.modulemap","experimental/blood/app/ui.modulemap",
                     "experimental/blood/ui/package.lock", "Info.plist"):
            dest = self.root / name
            dest.parent.mkdir(parents=True,exist_ok=True)
            shutil.copy2(ROOT / name, dest)
        apple = self.root / "experimental/blood/ui/product/apple"
        apple.mkdir(parents=True)
        for name in ("BloodProductSurface.h","BloodProductSurface.m"):
            (apple/name).write_text("/* contract fixture */")
        (self.root/"LNReader.xcodeproj").mkdir()
        tools = base/"tools"
        tools.mkdir()
        mock = tools/"mock"
        mock.write_text(DOUBLE)
        mock.chmod(0o755)
        for name in ("uname","git","blood","xcrun","xcodebuild","codesign"):
            (tools/name).symlink_to(mock)
        self.env = dict(os.environ, HOME=str(self.home), BLOOD=str(tools/"blood"), BLOOD_SOURCE=str(self.source),
                        PATH=str(tools)+os.pathsep+os.environ["PATH"], CALL_LOG=str(self.log), BLOOD_PKG_CACHE="")
    def invoke(self, *args, old=False, entry=None, **env):
        entry = entry or ("experimental/blood/ui/preview/install-fast.sh" if old else "scripts/install-blood.sh")
        self.log.write_text("")
        result = subprocess.run([str(self.root/entry), *args], cwd=self.root, env=dict(self.env, **env),
                                capture_output=True, text=True)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        return result,calls
    def test_signed_device_compatibility_command(self):
        result,calls=self.invoke("fast","--device","Test Phone",old=True)
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertTrue(any(c[:5]==["xcrun","devicectl","device","install","app"] for c in calls))
        self.assertTrue(any(c[:5]==["xcrun","devicectl","device","process","launch"] for c in calls))
        self.assertFalse(any("lnreader.preview" in c for c in calls))
    def test_unsigned_without_device_or_signing(self):
        result,calls=self.invoke("--ipa")
        self.assertEqual(result.returncode,0,result.stderr)
        self.assertFalse(any("devicectl" in c or c[0]=="codesign" for c in calls))
        with zipfile.ZipFile(self.root/"LNReaderBlood-unsigned.ipa") as ipa:
            self.assertIn("Payload/LNReaderBloodPreview.app/Info.plist",ipa.namelist())
    def test_old_install_and_pack_commands_never_build_regular_app(self):
        installed,calls=self.invoke("fast","--device","Test Phone",entry="scripts/install-release.sh")
        self.assertEqual(installed.returncode,0,installed.stderr)
        self.assertTrue(any(c[:5]==["xcrun","devicectl","device","install","app"] for c in calls))
        packaged,calls=self.invoke("release",entry="scripts/build-ipa.sh")
        self.assertEqual(packaged.returncode,0,packaged.stderr)
        self.assertFalse(any("devicectl" in c for c in calls))
        self.assertTrue((self.root/"LNReaderBlood-unsigned.ipa").is_file())
    def test_wrong_source_never_reaches_compilation(self):
        result,calls=self.invoke("--ipa", WRONG_SOURCE="1")
        self.assertNotEqual(result.returncode,0)
        self.assertNotIn("xcodebuild",[c[0] for c in calls])
        self.assertFalse(any("build" in c for c in calls if c[0]=="blood"))
    def test_modified_lock_never_reaches_xcode(self):
        result,calls=self.invoke("--ipa", MUTATE_LOCK="1")
        self.assertNotEqual(result.returncode,0)
        self.assertIn("changed package.lock", result.stderr)
        self.assertNotIn("xcodebuild",[c[0] for c in calls])
    def test_mismatched_bundle_is_never_installed(self):
        result,calls=self.invoke("--no-launch", WRONG_PRODUCT="1")
        self.assertNotEqual(result.returncode,0)
        self.assertFalse(any(c[:5]==["xcrun","devicectl","device","install","app"] for c in calls))


if __name__ == "__main__": unittest.main()
