"""Offline CLI tests with synthesized APKs and Android tool stand-ins."""

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path


SCRIPT = Path(__file__).with_name("check_android_artifact.py")
FINGERPRINT = "ab" * 32
CANARY = "suppressed-value-canary"
BADGING = "package: name='dev.example.legado_cross' versionCode='7' versionName='2.3.4'"


class AndroidArtifactTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.apk = self.root / "app-release.apk"
        self.output = self.root / "attachments"
        self.pubspec = self.root / "pubspec.yaml"
        self.pubspec.write_text("name: synthetic\nversion: '2.3.4+7' # pinned\n", encoding="utf-8")
        self.env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}")
        self.tool("aapt", ("dump", "badging"), f"print({BADGING!r})")
        self.tool("apksigner", ("verify", "--print-certs"),
                  f"print('Signer #1 certificate SHA-256 digest: {FINGERPRINT}')")

    def tool(self, name, args, action):
        path = self.root / name
        path.write_text(
            f"#!{sys.executable}\nimport sys\n"
            f"assert sys.argv[1:-1] == {list(args)!r}\n{action}\n",
            encoding="utf-8",
        )
        path.chmod(0o700)

    def make_apk(self, entries=()):
        with zipfile.ZipFile(self.apk, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("AndroidManifest.xml", "synthetic manifest")
            archive.writestr("assets/flutter_assets/assets/dsh/android-dsh-lock.json", "{}")
            archive.writestr("assets/flutter_assets/assets/dsh/runtime-manifest.json", "{}")
            archive.writestr("assets/embedded_node/manifest.json", "{}")
            archive.writestr("assets/flutter_assets/FontManifest.json", "[]")
            archive.writestr("res/raw/labels.json", '{"labels": []}')
            for name, content in entries:
                archive.writestr(name, content)

    def run_check(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--apk", str(self.apk), "--output", str(self.output),
             "--pubspec", str(self.pubspec), *args],
            env=self.env, capture_output=True, text=True, check=False,
        )

    def assert_rejected(self, message, *args):
        result = self.run_check(*args)
        self.assertEqual(result.returncode, 1, result)
        self.assertIn(message, result.stderr)
        self.assertNotIn(CANARY, result.stdout + result.stderr)
        self.assertFalse(self.output.exists())

    def test_publish_uses_relative_checksum_and_keeps_the_validated_bytes(self):
        self.make_apk()
        self.output.mkdir()
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result)
        self.assertIn(f"certificate SHA-256: {FINGERPRINT}", result.stdout)
        self.assertEqual({path.name for path in self.output.iterdir()},
                         {"legado-cross-android.apk", "SHA256SUMS.txt"})
        published = self.output / "legado-cross-android.apk"
        self.assertEqual(published.read_bytes(), self.apk.read_bytes())
        digest = hashlib.sha256(published.read_bytes()).hexdigest()
        self.assertEqual((self.output / "SHA256SUMS.txt").read_bytes(),
                         f"{digest}  legado-cross-android.apk\n".encode("ascii"))

    def test_publish_with_matching_signer_fingerprint(self):
        self.make_apk()
        result = self.run_check("--expected-signer-sha256", FINGERPRINT.upper())
        self.assertEqual(result.returncode, 0, result)
        self.assertIn(f"certificate SHA-256: {FINGERPRINT}", result.stdout)
        self.assertEqual({path.name for path in self.output.iterdir()},
                         {"legado-cross-android.apk", "SHA256SUMS.txt"})

    def test_rejects_unexpected_signer_fingerprint(self):
        self.make_apk()
        self.assert_rejected("does not match --expected-signer-sha256",
                             "--expected-signer-sha256", "cd" * 32)

    def test_rejects_extra_signer_despite_matching_fingerprint(self):
        self.make_apk()
        self.tool("apksigner", ("verify", "--print-certs"),
                  f"print('Signer #1 certificate SHA-256 digest: {FINGERPRINT}')\n"
                  f"print('Signer #2 certificate SHA-256 digest: {'cd' * 32}')")
        self.assert_rejected("does not match --expected-signer-sha256",
                             "--expected-signer-sha256", FINGERPRINT)

    def test_rejects_invalid_pin_format_before_checking_the_apk(self):
        for invalid in ("", FINGERPRINT[:-1], "z" * 64, f"{FINGERPRINT}\n", CANARY):
            with self.subTest(pin=invalid):
                self.assert_rejected("--expected-signer-sha256 must be 64 hexadecimal characters",
                                     "--expected-signer-sha256", invalid)

    def test_rejects_package_version_name_and_build_number_mismatches(self):
        self.make_apk()
        for original, replacement, error in (
            ("dev.example.legado_cross", "dev.example.synthetic", "package name"),
            ("2.3.4", "2.3.5", "does not match pubspec"),
            ("versionCode='7'", "versionCode='8'", "does not match pubspec"),
        ):
            with self.subTest(field=original):
                self.tool("aapt", ("dump", "badging"), f"print({BADGING.replace(original, replacement)!r})")
                self.assert_rejected(error)

    def test_rejects_failed_signature_even_if_a_fingerprint_is_printed(self):
        self.make_apk()
        self.tool("apksigner", ("verify", "--print-certs"),
                  f"print('Signer #1 certificate SHA-256 digest: {FINGERPRINT}')\n"
                  f"sys.stderr.write({CANARY!r})\nsys.exit(1)")
        self.assert_rejected("apksigner failed")
        self.assert_rejected("apksigner failed", "--expected-signer-sha256", FINGERPRINT)

    def test_rejects_missing_signer_fingerprint(self):
        self.make_apk()
        self.tool("apksigner", ("verify", "--print-certs"), "pass")
        self.assert_rejected("did not report a certificate")
        self.assert_rejected("did not report a certificate", "--expected-signer-sha256", FINGERPRINT)

    def test_rejects_data_contamination_without_logging_names_or_values(self):
        for name, content, error in (
            (f"assets/flutter_assets/assets/{CANARY}.json",
             r'[{"book\u0053ourceUrl": "' + CANARY + '"}]', "book-source JSON"),
            (f"res/raw/book_sources_{CANARY}.json", "[]", "book-source JSON"),
            (f"assets/flutter_assets/test/support/{CANARY}.html", CANARY, "test fixture"),
            (f"assets/flutter_assets/assets/reader_store/{CANARY}.json", "{}", "local runtime data"),
            ("res/raw/cookies.v1.json", "{}", "local runtime data"),
            (f"assets/diagnostic-export-{CANARY}.zip", CANARY, "diagnostic export"),
        ):
            with self.subTest(category=error):
                self.make_apk([(name, content)])
                self.assert_rejected(error)

    def test_rejects_invalid_inputs(self):
        self.apk.write_bytes(b"synthetic non-ZIP")
        self.assert_rejected("invalid APK")
        self.make_apk()
        self.pubspec.write_text("version: 2.3.4\n", encoding="utf-8")
        self.assert_rejected("valid Android build number")

    def test_preserves_existing_user_output(self):
        self.make_apk()
        self.output.mkdir()
        original = self.output / "keep.txt"
        original.write_text(CANARY, encoding="utf-8")
        result = self.run_check()
        self.assertEqual(result.returncode, 1, result)
        self.assertEqual(list(self.output.iterdir()), [original])
        self.assertEqual(original.read_text(encoding="utf-8"), CANARY)


if __name__ == "__main__":
    unittest.main()
