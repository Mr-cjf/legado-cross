import hashlib
import os
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

if __package__:
    from . import package_linux
else:
    import package_linux

SCRIPT = Path(__file__).with_name("package_linux.py")
ARCHIVE_NAME = "legado-cross-linux-x64.tar.gz"
BUNDLE_FILES = {
    "legado_cross": b"#!/bin/sh\n",
    "app_icon.png": b"png",
    "lib/libflutter_linux_gtk.so": b"engine",
    "lib/libapp.so": b"aot",
    "lib/libplugin.so": b"plugin",
    "data/icudtl.dat": b"icu",
    "data/flutter_assets/AssetManifest.bin": b"manifest",
    "data/flutter_assets/FontManifest.json": b"[]",
    "data/flutter_assets/NOTICES.Z": b"notices",
    "data/flutter_assets/assets/dsh/runtime-manifest.json": b'{"version": "1"}',
    "share/applications/dev.example.legado_cross.desktop": b"[Desktop Entry]\n",
    "share/icons/hicolor/256x256/apps/dev.example.legado_cross.png": b"png",
}


class PackageLinuxTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.bundle = self.root / "linux bundle"
        for member, payload in BUNDLE_FILES.items():
            self.put(member, payload)
        self.output = self.root / "linux artifact"

    def put(self, member, payload):
        target = self.bundle / member
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(payload)
        return target

    def run_package(self, release_dir=None, output=None):
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--release-dir",
                str(release_dir or self.bundle),
                "--output",
                str(output or self.output),
            ],
            capture_output=True,
            text=True,
            check=False,
        )

    def package_ok(self):
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def read_archive(self):
        with tarfile.open(self.output / ARCHIVE_NAME, "r:gz") as archive:
            return {member.name: member for member in archive.getmembers()}

    def test_packages_bundle_and_checksum(self):
        result = self.package_ok()
        archive_path = self.output / ARCHIVE_NAME
        checksum_path = self.output / "SHA256SUMS.txt"
        self.assertEqual(archive_path.name, "legado-cross-linux-x64.tar.gz")
        self.assertTrue(archive_path.is_file())
        digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        self.assertEqual(
            checksum_path.read_text(encoding="ascii"),
            f"{digest}  {ARCHIVE_NAME}\n",
        )
        with tarfile.open(archive_path, "r:gz") as archive:
            members = {member.name: member for member in archive.getmembers()}
            self.assertCountEqual(members, BUNDLE_FILES)
            self.assertFalse(
                any(name.startswith("legado-cross-linux-x64/") for name in members)
            )
            for name, payload in BUNDLE_FILES.items():
                self.assertTrue(members[name].isreg(), name)
                self.assertEqual(
                    archive.extractfile(members[name]).read(), payload, name
                )
        self.assertIn(str(archive_path), result.stdout)
        self.assertIn(str(checksum_path), result.stdout)
        self.assertEqual(
            sorted(path.name for path in self.output.iterdir()),
            sorted([ARCHIVE_NAME, "SHA256SUMS.txt"]),
        )

    def test_marks_runner_executable_and_preserves_source_modes(self):
        self.package_ok()
        members = self.read_archive()
        self.assertTrue(members["legado_cross"].mode & 0o111)
        source_mode = stat.S_IMODE(
            (self.bundle / "data/icudtl.dat").lstat().st_mode
        )
        self.assertEqual(members["data/icudtl.dat"].mode, source_mode)

    @unittest.skipUnless(os.name == "posix", "POSIX permissions are required")
    def test_preserves_explicit_posix_permissions(self):
        os.chmod(self.bundle / "legado_cross", 0o750)
        os.chmod(self.bundle / "data/icudtl.dat", 0o640)
        self.package_ok()
        members = self.read_archive()
        self.assertEqual(members["legado_cross"].mode, 0o750)
        self.assertEqual(members["data/icudtl.dat"].mode, 0o640)

    def test_preserves_relative_symlinks(self):
        link = self.bundle / "lib/libplugin_extra.so"
        try:
            os.symlink("libplugin.so", link)
        except (OSError, NotImplementedError) as error:
            self.skipTest(f"Symlinks unavailable: {error}")
        self.package_ok()
        with tarfile.open(self.output / ARCHIVE_NAME, "r:gz") as archive:
            members = {member.name: member for member in archive.getmembers()}
        expected = set(BUNDLE_FILES) | {"lib/libplugin_extra.so"}
        self.assertCountEqual(members, expected)
        symlink = members["lib/libplugin_extra.so"]
        self.assertTrue(symlink.issym())
        self.assertEqual(symlink.linkname, "libplugin.so")
        self.assertEqual(symlink.mode, 0o777)

    def test_rejects_link_targets_outside_bundle(self):
        for target in ("../../etc/passwd", "/usr/lib/libfoo.so", ""):
            with self.subTest(target=target):
                with self.assertRaises(ValueError):
                    package_linux.validate_link_target("lib/link.so", target)
        package_linux.validate_link_target("lib/libplugin.so", "libplugin.so.1")

    def test_excludes_user_data_and_tests(self):
        contamination = {
            "data/agent_store/preferences.json": b"{}",
            "data/reader_store/reading.json": b"{}",
            "data/appdata/state.bin": b"x",
            "data/cache/cache.bin": b"x",
            "data/logs/app.log": b"log",
            "data/secrets/token.txt": b"token",
            "data/Cookies.v1.json": b"[]",
            "data/booksource.json": b"[]",
            "data/injection.JSON": b'{"bookSourceUrl": "https://example.com"}',
            "data/duplicate.json": b'{"bookSourceUrl": "a", "bookSourceUrl": "b"}',
            "data/broken.json": b"{",
            "data/app.log": b"log",
            "data/storage.sqlite": b"sqlite",
            "data/storage.sqlite-wal": b"wal",
            "data/.env": b"SECRET=1",
            "data/tests/sample.txt": b"x",
            "data/example_test.dart": b"x",
            "data/runner.pdb": b"x",
            "unrelated.bin": b"root file outside allowlist",
            "unrelated/extra.bin": b"root dir outside allowlist",
            "test/extra.bin": b"root test dir",
            "local.properties": b"root excluded",
        }
        for member, payload in contamination.items():
            self.put(member, payload)
        self.package_ok()
        self.assertCountEqual(self.read_archive(), BUNDLE_FILES)

    def test_rejects_missing_or_empty_required_files(self):
        (self.bundle / "legado_cross").unlink()
        (self.bundle / "lib/libflutter_linux_gtk.so").unlink()
        (self.bundle / "lib/libapp.so").write_bytes(b"")
        (self.bundle / "data/icudtl.dat").write_bytes(b"")
        self.put("data/flutter_assets/AssetManifest.bin", b"")
        result = self.run_package()
        self.assertEqual(result.returncode, 1)
        for missing in (
            "legado_cross",
            "libflutter_linux_gtk.so",
            "libapp.so",
            "icudtl.dat",
            "AssetManifest.bin",
        ):
            self.assertIn(missing, result.stderr)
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

    def test_rejects_output_inside_release(self):
        result = self.run_package(output=self.bundle / "artifact")
        self.assertEqual(result.returncode, 1)
        self.assertIn("outside", result.stderr)
        self.assertFalse((self.bundle / "artifact").exists())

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
