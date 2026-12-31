import hashlib
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from zipfile import ZipFile

if __package__:
    from . import package_macos
else:
    import package_macos

SCRIPT = Path(__file__).with_name("package_macos.py")
APP_NAME = "legado_cross.app"
ARCHIVE_NAME = "legado-cross-macos-universal.zip"
RELEASE_FILES = {
    "Contents/Info.plist": b"plist",
    "Contents/MacOS/legado_cross": b"#!/bin/sh\n",
    "Contents/Frameworks/App.framework/Versions/A/App": b"app-binary",
    "Contents/Frameworks/App.framework/Versions/A/Resources/Info.plist": b"framework-plist",
    "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/AssetManifest.bin": b"manifest",
    "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/FontManifest.json": b"[]",
    "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/NOTICES.Z": b"notices",
    "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/assets/dsh/runtime-manifest.json": b'{"version": "1"}',
    "Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS": b"flutter",
    "Contents/Resources/AppIcon.icns": b"icon",
    "Contents/_CodeSignature/CodeResources": b"signature",
    "Contents/PkgInfo": b"APPL????",
}


class PackageMacosTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.release = self.root / "macOS Release"
        self.app = self.release / APP_NAME
        for member, payload in RELEASE_FILES.items():
            self.put(member, payload)
        self.output = self.root / "macOS artifact"

    def put(self, member, payload, app=None):
        target = (app or self.app) / member
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(payload)
        return target

    def run_package(self, release_dir=None, output=None):
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--release-dir",
                str(release_dir or self.release),
                "--output",
                str(output or self.output),
            ],
            capture_output=True,
            text=True,
            check=False,
        )

    def expected_members(self):
        return {f"{APP_NAME}/{member}" for member in RELEASE_FILES}

    def package_ok(self, release_dir=None):
        result = self.run_package(release_dir=release_dir)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def test_packages_app_bundle_and_checksum(self):
        result = self.package_ok()
        archive_path = self.output / ARCHIVE_NAME
        checksum_path = self.output / "SHA256SUMS.txt"
        self.assertEqual(
            archive_path.name, "legado-cross-macos-universal.zip"
        )
        self.assertTrue(archive_path.is_file())
        digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        self.assertEqual(
            checksum_path.read_text(encoding="ascii"),
            f"{digest}  {ARCHIVE_NAME}\n",
        )
        with ZipFile(archive_path) as archive:
            self.assertCountEqual(archive.namelist(), self.expected_members())
            self.assertEqual(
                {name.split("/", 1)[0] for name in archive.namelist()},
                {APP_NAME},
            )
            for member, payload in RELEASE_FILES.items():
                self.assertEqual(
                    archive.read(f"{APP_NAME}/{member}"), payload
                )
        self.assertIn(str(archive_path), result.stdout)
        self.assertIn(str(checksum_path), result.stdout)
        self.assertEqual(
            sorted(path.name for path in self.output.iterdir()),
            sorted([ARCHIVE_NAME, "SHA256SUMS.txt"]),
        )

    def test_accepts_app_bundle_directly(self):
        self.package_ok(release_dir=self.app)
        with ZipFile(self.output / ARCHIVE_NAME) as archive:
            self.assertCountEqual(archive.namelist(), self.expected_members())

    def test_preserves_unix_modes_and_marks_executable(self):
        self.package_ok()
        with ZipFile(self.output / ARCHIVE_NAME) as archive:
            executable = archive.getinfo(
                f"{APP_NAME}/Contents/MacOS/legado_cross"
            )
            self.assertEqual(executable.create_system, 3)
            executable_mode = executable.external_attr >> 16
            self.assertTrue(stat.S_ISREG(executable_mode))
            self.assertEqual(stat.S_IMODE(executable_mode) & 0o111, 0o111)

            plist = archive.getinfo(f"{APP_NAME}/Contents/Info.plist")
            source_mode = stat.S_IMODE(
                (self.app / "Contents/Info.plist").lstat().st_mode
            )
            self.assertEqual(plist.create_system, 3)
            plist_mode = plist.external_attr >> 16
            self.assertTrue(stat.S_ISREG(plist_mode))
            self.assertEqual(stat.S_IMODE(plist_mode), source_mode)

    @unittest.skipUnless(os.name == "posix", "POSIX permissions are required")
    def test_preserves_explicit_posix_permissions(self):
        os.chmod(self.app / "Contents/Info.plist", 0o640)
        os.chmod(self.app / "Contents/MacOS/legado_cross", 0o750)
        self.package_ok()
        with ZipFile(self.output / ARCHIVE_NAME) as archive:
            plist = archive.getinfo(f"{APP_NAME}/Contents/Info.plist")
            executable = archive.getinfo(
                f"{APP_NAME}/Contents/MacOS/legado_cross"
            )
            self.assertEqual(stat.S_IMODE(plist.external_attr >> 16), 0o640)
            self.assertEqual(
                stat.S_IMODE(executable.external_attr >> 16), 0o750
            )

    def test_preserves_relative_symlinks(self):
        versions = (
            self.app / "Contents/Frameworks/App.framework/Versions"
        )
        current = versions / "Current"
        app_link = self.app / "Contents/Frameworks/App.framework/App"
        resources_link = (
            self.app / "Contents/Frameworks/App.framework/Resources"
        )
        try:
            os.symlink("A", current, target_is_directory=True)
            os.symlink("Versions/Current/App", app_link)
            os.symlink(
                "Versions/Current/Resources",
                resources_link,
                target_is_directory=True,
            )
        except (OSError, NotImplementedError) as error:
            self.skipTest(f"Symlinks unavailable: {error}")
        self.package_ok()
        links = {
            "Contents/Frameworks/App.framework/Versions/Current": "A",
            "Contents/Frameworks/App.framework/App": "Versions/Current/App",
            "Contents/Frameworks/App.framework/Resources": "Versions/Current/Resources",
        }
        with ZipFile(self.output / ARCHIVE_NAME) as archive:
            expected = self.expected_members() | {
                f"{APP_NAME}/{member}" for member in links
            }
            self.assertCountEqual(archive.namelist(), expected)
            for member, target in links.items():
                info = archive.getinfo(f"{APP_NAME}/{member}")
                mode = info.external_attr >> 16
                self.assertTrue(stat.S_ISLNK(mode), member)
                self.assertEqual(stat.S_IMODE(mode), 0o777, member)
                self.assertEqual(info.create_system, 3, member)
                self.assertEqual(
                    archive.read(info), target.encode("utf-8"), member
                )

    def test_rejects_link_targets_outside_bundle(self):
        for target in (
            "/etc/passwd",
            "C:\\Windows\\system32",
            "",
            "../../../../outside",
            "../../../../outside/../..",
        ):
            with self.subTest(target=target):
                with self.assertRaises(ValueError):
                    package_macos.validate_link_target(
                        "Contents/MacOS/link", target
                    )
        package_macos.validate_link_target(
            "Contents/Frameworks/App.framework/App",
            "Versions/Current/App",
        )
        package_macos.validate_link_target(
            "Contents/Resources/link",
            "../Frameworks/App.framework/Versions/A/Resources/Info.plist",
        )

    def test_excludes_user_data_and_tests(self):
        contamination = {
            "Contents/Resources/reader_store/reading.json": b"{}",
            "Contents/Resources/agent_store/preferences.json": b"{}",
            "Contents/Resources/appdata/state.bin": b"x",
            "Contents/Resources/cache/cache.bin": b"x",
            "Contents/Resources/logs/app.log": b"log",
            "Contents/Resources/secrets/token.txt": b"token",
            "Contents/Resources/Cookies.v1.json": b"[]",
            "Contents/Resources/booksource.json": b"[]",
            "Contents/Resources/injection.JSON": b'{"bookSourceUrl": "https://example.com"}',
            "Contents/Resources/duplicate.json": b'{"bookSourceUrl": "a", "bookSourceUrl": "b"}',
            "Contents/Resources/broken.json": b"{",
            "Contents/Resources/app.log": b"log",
            "Contents/Resources/storage.sqlite": b"sqlite",
            "Contents/Resources/storage.sqlite-wal": b"wal",
            "Contents/Resources/.env": b"SECRET=1",
            "Contents/Resources/debug/out.txt": b"x",
            "Contents/Resources/tests/sample.txt": b"x",
            "Contents/Resources/example_test.dart": b"x",
            "Contents/Resources/runner.pdb": b"x",
            "Contents/Resources/dump.tmp": b"x",
        }
        for member, payload in contamination.items():
            self.put(member, payload)
        self.package_ok()
        with ZipFile(self.output / ARCHIVE_NAME) as archive:
            self.assertCountEqual(archive.namelist(), self.expected_members())

    def test_rejects_missing_or_empty_required_files(self):
        (self.app / "Contents/Info.plist").unlink()
        (self.app / "Contents/MacOS/legado_cross").unlink()
        (self.app / "Contents/Frameworks/App.framework/Versions/A/App").unlink()
        (
            self.app
            / "Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS"
        ).unlink()
        self.put(
            "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/AssetManifest.bin",
            b"",
        )
        result = self.run_package()
        self.assertEqual(result.returncode, 1)
        for missing in (
            "Contents/Info.plist",
            "Contents/MacOS/legado_cross",
            "App.framework/Versions/A/App",
            "AssetManifest.bin",
            "FlutterMacOS.framework/Versions/A/FlutterMacOS",
        ):
            self.assertIn(missing, result.stderr)
        self.assertFalse(self.output.exists())

    def test_rejects_ambiguous_release_directory(self):
        (self.release / "Other.app").mkdir()
        result = self.run_package()
        self.assertEqual(result.returncode, 1)
        self.assertIn(".app", result.stderr)
        self.assertFalse(self.output.exists())

    def test_refuses_existing_artifacts(self):
        self.output.mkdir()
        existing = self.output / ARCHIVE_NAME
        existing.write_bytes(b"keep")
        result = self.run_package()
        self.assertEqual(result.returncode, 1)
        self.assertIn("already exists", result.stderr)
        self.assertEqual(existing.read_bytes(), b"keep")
        self.assertFalse((self.output / "SHA256SUMS.txt").exists())

    def test_refuses_existing_checksum(self):
        self.output.mkdir()
        checksum = self.output / "SHA256SUMS.txt"
        checksum.write_bytes(b"keep")
        result = self.run_package()
        self.assertEqual(result.returncode, 1)
        self.assertIn("already exists", result.stderr)
        self.assertEqual(checksum.read_bytes(), b"keep")
        self.assertFalse((self.output / ARCHIVE_NAME).exists())

    def test_rejects_output_inside_release(self):
        result = self.run_package(output=self.release / "artifact")
        self.assertEqual(result.returncode, 1)
        self.assertIn("outside", result.stderr)
        self.assertFalse((self.release / "artifact").exists())

    def test_rolls_back_when_checksum_publish_fails(self):
        original = package_macos.publish_new
        calls = []

        def fake_publish(source, destination):
            calls.append(destination)
            if len(calls) == 2:
                raise OSError("simulated failure")
            return original(source, destination)

        with mock.patch.object(
            package_macos, "publish_new", side_effect=fake_publish
        ):
            with self.assertRaises(OSError):
                package_macos.package(self.release, self.output)
        self.assertEqual(len(calls), 2)
        self.assertEqual(list(self.output.iterdir()), [])

    def test_help(self):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("--release-dir", result.stdout)
        self.assertIn("--output", result.stdout)


if __name__ == "__main__":
    unittest.main()
