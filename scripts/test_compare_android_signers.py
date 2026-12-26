import hashlib
import io
import json
import subprocess
import tempfile
import time
import unittest
from contextlib import ExitStack, redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock
from urllib.request import Request

from scripts import compare_android_signers as compare


OLD_APK = b"synthetic old APK"
NEW_APK = b"synthetic new APK"
SIGNER_A = "a1" * 32
SIGNER_B = "b2" * 32
STAMP = "c3" * 32
ASSET_URL = (
    "https://github.com/Mr-cjf/legado-cross/releases/download/"
    "preview-123abcd/legado-cross-android.apk"
)


class FakeResponse(io.BytesIO):
    status = 200


def signer_output(*digests):
    lines = [
        f"Signer #{index} certificate SHA-256 digest: {digest}"
        for index, digest in enumerate(digests, start=1)
    ]
    return "\n".join([*lines, f"Source Stamp Signer certificate SHA-256 digest: {STAMP}"])


class CompareAndroidSignersTest(unittest.TestCase):
    def setUp(self):
        resources = ExitStack()
        self.addCleanup(resources.close)
        self.directory = Path(resources.enter_context(tempfile.TemporaryDirectory()))
        self.manifest = self.directory / "preview.json"
        self.apk = self.directory / "new.apk"
        self.apk.write_bytes(NEW_APK)
        self.asset = {
            "name": "legado-cross-android.apk",
            "state": "uploaded",
            "browser_download_url": ASSET_URL,
            "size": len(OLD_APK),
            "digest": "sha256:" + hashlib.sha256(OLD_APK).hexdigest(),
        }
        self.opener = resources.enter_context(mock.patch.object(compare.urllib.request, "build_opener"))
        self.run_apksigner = resources.enter_context(mock.patch.object(compare.subprocess, "run"))
        self.response = FakeResponse(OLD_APK)
        self.opener.return_value.open.return_value = self.response

    def run_main(self):
        self.manifest.write_text(json.dumps([{
            "tag_name": "preview-123abcd",
            "draft": False,
            "prerelease": True,
            "assets": [self.asset],
        }]), encoding="utf-8")
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = compare.main(["--apk", str(self.apk), "--manifest", str(self.manifest)])
        return code, stdout.getvalue(), stderr.getvalue()

    def test_matching_sets_ignore_order_case_and_source_stamp(self):
        def fake_verify(command, **kwargs):
            self.assertEqual(command[:3], ["apksigner", "verify", "--print-certs"])
            self.assertEqual(kwargs["timeout"], compare.APKSIGNER_TIMEOUT_SECONDS)
            apk = Path(command[3])
            if apk == self.apk:
                self.assertEqual(apk.read_bytes(), NEW_APK)
                output = signer_output(SIGNER_B.upper(), SIGNER_A).replace(STAMP, "d4" * 32)
            else:
                self.assertEqual(apk.read_bytes(), OLD_APK)
                output = signer_output(SIGNER_A, SIGNER_B)
            return subprocess.CompletedProcess(command, 0, output, "")

        self.run_apksigner.side_effect = fake_verify
        code, stdout, stderr = self.run_main()
        self.assertEqual(code, 0)
        self.assertIn("2 个 signer", stdout)
        self.assertIn("覆盖安装仍需设备验证", stdout)
        self.assertEqual(stderr, "")
        self.opener.return_value.open.assert_called_once_with(
            ASSET_URL, timeout=compare.SOCKET_TIMEOUT_SECONDS
        )
        self.assertEqual(self.run_apksigner.call_count, 2)
        old_path = Path(self.run_apksigner.call_args_list[0].args[0][3])
        self.assertFalse(old_path.parent.exists())

    def test_different_verified_sets_are_incompatible(self):
        self.run_apksigner.side_effect = [
            subprocess.CompletedProcess([], 0, signer_output(SIGNER_A, SIGNER_B), ""),
            subprocess.CompletedProcess([], 0, signer_output(SIGNER_A), ""),
        ]
        code, stdout, stderr = self.run_main()
        self.assertEqual(code, 1)
        self.assertEqual(stdout, "")
        self.assertIn("不兼容", stderr)
        self.assertIn(SIGNER_B, stderr)

    def test_wrong_hash_is_unverifiable_before_apksigner(self):
        self.asset["digest"] = "sha256:" + "0" * 64
        code, _, stderr = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("SHA-256 校验不符", stderr)
        self.run_apksigner.assert_not_called()

    def test_short_download_is_unverifiable(self):
        self.opener.return_value.open.return_value = FakeResponse(OLD_APK[:-1])
        code, _, stderr = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("大小不符", stderr)
        self.run_apksigner.assert_not_called()

    def test_oversized_download_is_cut_off_at_declared_size(self):
        with mock.patch.object(self.response, "read", wraps=self.response.read) as read:
            self.asset["size"] = 1
            code, _, stderr = self.run_main()
            read.assert_called_once_with(2)
        self.assertEqual(code, 2)
        self.assertIn("超过清单声明", stderr)
        self.run_apksigner.assert_not_called()

    def test_oversized_manifest_asset_is_rejected_before_download(self):
        self.asset["size"] = compare.MAX_APK_BYTES + 1
        code, _, stderr = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("大小无效或超过", stderr)
        self.opener.assert_not_called()

    def test_unofficial_release_urls_are_rejected_before_download(self):
        for url in (
            ASSET_URL.replace("https:", "http:"),
            ASSET_URL.replace("Mr-cjf", "other"),
            ASSET_URL.replace("github.com", "github.com.example"),
            ASSET_URL + "?extra=1",
        ):
            with self.subTest(url=url):
                self.asset["browser_download_url"] = url
                self.assertEqual(self.run_main()[0], 2)
        self.opener.assert_not_called()

    def test_redirects_only_allow_github_https_asset_hosts(self):
        handler = compare.ReleaseRedirectHandler()
        request = Request(ASSET_URL)
        url = "https://release-assets.githubusercontent.com/path?opaque=1"
        redirected = handler.redirect_request(request, None, 302, "Found", {}, url)
        self.assertEqual(redirected.full_url, url)
        for destination in (
            "http://release-assets.githubusercontent.com/path",
            "https://release-assets.githubusercontent.com.example/path",
            "https://github.com/other/repo/releases/download/tag/apk",
        ):
            with self.subTest(destination=destination), self.assertRaises(compare.VerificationError):
                handler.redirect_request(request, None, 302, "Found", {}, destination)

    def test_download_has_a_wall_clock_deadline(self):
        with (
            mock.patch.object(compare, "DOWNLOAD_TIMEOUT_SECONDS", 1),
            mock.patch.object(self.response, "read", side_effect=lambda _: time.sleep(2)),
        ):
            code, _, stderr = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("旧 APK 下载超过 1 秒", stderr)
        self.run_apksigner.assert_not_called()

    def test_failed_apksigner_verification_is_unverifiable(self):
        self.run_apksigner.return_value = subprocess.CompletedProcess(
            [], 1, signer_output(SIGNER_A), "DOES NOT VERIFY"
        )
        code, _, stderr = self.run_main()
        self.assertEqual(code, 2)
        self.assertIn("DOES NOT VERIFY", stderr)
        self.run_apksigner.assert_called_once()

    def test_missing_or_malformed_signer_digests_are_unverifiable(self):
        for output in (signer_output(), signer_output(SIGNER_A, "invalid")):
            with self.subTest(output=output):
                self.opener.return_value.open.return_value = FakeResponse(OLD_APK)
                self.run_apksigner.return_value = subprocess.CompletedProcess([], 0, output, "")
                code, _, stderr = self.run_main()
                self.assertEqual(code, 2)
                self.assertIn("signer 证书 SHA-256", stderr)


if __name__ == "__main__":
    unittest.main()
