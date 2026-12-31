import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

if __package__:
    from . import package_windows
else:
    import package_windows


SCRIPT = Path(__file__).with_name("package_windows.py")
ARCHIVE = "legado-cross-windows-x64.zip"
CHECKSUM = "SHA256SUMS.txt"
RELEASE_FILES = {
    "legado_cross.exe": b"synthetic runner",
    "flutter_windows.dll": b"synthetic Flutter DLL",
    "dartjni.dll": b"synthetic jni DLL",
    "another_plugin.dll": b"synthetic optional DLL",
    "native_assets.json": b'{"native-assets": {}}',
    "data/app.so": b"synthetic AOT library",
    "data/icudtl.dat": b"synthetic ICU data",
    "data/flutter_assets/AssetManifest.bin": b"synthetic Flutter asset manifest",
    "data/flutter_assets/FontManifest.json": b"[]",
    "data/flutter_assets/NOTICES.Z": b"synthetic notices",
    "data/flutter_assets/assets/dsh/runtime-manifest.json": b'{"version": "0.0.0"}',
    "data/flutter_assets/assets/dsh/android-dsh-lock.json": b'{"packages": {}}',
    "data/flutter_assets/packages/ui/shaders/ink_sparkle.frag": b"synthetic shader",
    "data/flutter_assets/assets/translations/zh.json": b'{"hello": "world"}',
}


class PackageWindowsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.release = self.root / "Windows Release"
        self.output = self.root / "Windows artifact"
        for member, contents in RELEASE_FILES.items():
            self.put(member, contents)

    def put(self, member, contents):
        path = self.release / member
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(contents)

    def run_package(self, output=None):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--release-dir", str(self.release),
             "--output", str(output or self.output)],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_extracts_runtime_files_and_matches_checksum(self):
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual({path.name for path in self.output.iterdir()}, {ARCHIVE, CHECKSUM})
        archive_path = self.output / ARCHIVE
        extracted = self.root / "extracted"
        with ZipFile(archive_path) as archive:
            self.assertIsNone(archive.testzip())
            self.assertCountEqual(archive.namelist(), RELEASE_FILES)
            archive.extractall(extracted)
        for member, contents in RELEASE_FILES.items():
            self.assertEqual((extracted / member).read_bytes(), contents)
        digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        self.assertEqual((self.output / CHECKSUM).read_bytes(), f"{digest}  {ARCHIVE}\n".encode())

    def test_rejects_missing_or_empty_runtime_files(self):
        (self.release / "flutter_windows.dll").unlink()
        self.put("data/icudtl.dat", b"")
        result = self.run_package()
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("flutter_windows.dll", result.stderr)
        self.assertIn("data/icudtl.dat", result.stderr)
        self.assertFalse(self.output.exists())

    def test_filters_contamination_without_dropping_runtime_assets(self):
        contamination = {
            "unrelated.exe": b"synthetic unrelated executable",
            "data/booksource.json": b"[]",
            "data/flutter_assets/arbitrary.JSON": (
                '{"records":[{"bookSourceUrl":"https://synthetic.invalid"}]}'.encode("utf-16")
            ),
            "data/flutter_assets/another.json": b'{"bookSourceName":"synthetic"}',
            "data/flutter_assets/duplicate-keys.json": (
                b'{"record":{"bookSourceUrl":"https://synthetic.invalid"},"record":null}'
            ),
            "data/flutter_assets/tests/example.txt": b"synthetic fixture",
            "data/flutter_assets/example_test.dart": b"synthetic test",
            "data/flutter_assets/reader_store/reading.json": b"{}",
            "data/flutter_assets/agent_store/prefs.json": b"{}",
            "data/flutter_assets/Cookies.v1.json": b"{}",
            "data/flutter_assets/storage.sqlite": b"synthetic local storage",
            "data/flutter_assets/storage.sqlite-wal": b"synthetic database journal",
            "data/flutter_assets/diagnostics/report.txt": b"synthetic diagnostic",
            "data/flutter_assets/crash-report.json": b"{}",
            "data/flutter_assets/.env": b"SYNTHETIC=yes",
            "data/flutter_assets/app.log": b"synthetic log",
            "data/flutter_assets/app.log.1": b"synthetic rotated log",
            "data/flutter_assets/link.lnk": b"synthetic Windows shortcut",
            "runner.pdb": b"synthetic debug symbols",
        }
        for member, contents in contamination.items():
            self.put(member, contents)
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stderr)
        with ZipFile(self.output / ARCHIVE) as archive:
            self.assertCountEqual(archive.namelist(), RELEASE_FILES)

    def test_excludes_file_and_directory_symlinks(self):
        outside = self.root / "outside"
        outside.mkdir()
        payload = outside / "sample.bin"
        payload.write_bytes(b"synthetic external data")
        try:
            (self.release / "data/linked.bin").symlink_to(payload)
            (self.release / "data/linked-directory").symlink_to(outside, target_is_directory=True)
        except (NotImplementedError, OSError) as error:
            self.skipTest(f"Symlinks unavailable: {error}")
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stderr)
        with ZipFile(self.output / ARCHIVE) as archive:
            self.assertCountEqual(archive.namelist(), RELEASE_FILES)

    def test_excludes_hard_links(self):
        payload = self.root / "sample.bin"
        payload.write_bytes(b"synthetic external data")
        try:
            os.link(payload, self.release / "data/linked.bin")
        except (NotImplementedError, OSError) as error:
            self.skipTest(f"Hard links unavailable: {error}")
        result = self.run_package()
        self.assertEqual(result.returncode, 0, result.stderr)
        with ZipFile(self.output / ARCHIVE) as archive:
            self.assertCountEqual(archive.namelist(), RELEASE_FILES)

    def test_refuses_existing_artifacts_without_overwriting(self):
        for name in (ARCHIVE, CHECKSUM):
            with self.subTest(name=name):
                output = self.output / name
                output.mkdir(parents=True)
                (output / name).write_bytes(b"existing output")
                result = self.run_package(output)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Output already exists", result.stderr)
                self.assertEqual(list(output.iterdir()), [output / name])
                self.assertEqual((output / name).read_bytes(), b"existing output")

    def test_refuses_output_inside_release(self):
        nested = self.release / "data" / "output"
        for output in (self.release, nested):
            with self.subTest(output=output):
                result = self.run_package(output)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("outside the Release directory", result.stderr)
        self.assertFalse(nested.exists())
        self.assertFalse((self.release / ARCHIVE).exists())

    def test_checksum_collision_during_publish_rolls_back_new_archive(self):
        original_publish = package_windows.publish_new

        def simulate_concurrent_output(source, destination):
            if destination.name == CHECKSUM:
                destination.write_bytes(b"another publisher's checksum")
            original_publish(source, destination)

        with patch.object(package_windows, "publish_new", side_effect=simulate_concurrent_output):
            with self.assertRaises(FileExistsError):
                package_windows.package(self.release, self.output)
        self.assertEqual(list(self.output.iterdir()), [self.output / CHECKSUM])
        self.assertEqual((self.output / CHECKSUM).read_bytes(), b"another publisher's checksum")


if __name__ == "__main__":
    unittest.main()
