"""离线单元测试：iOS 打包、mtime 缓存复用、自动发布与文档同步扩展。

不联网、不调用真实 gh/git 远端，全部使用临时目录与 mock。
"""

from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import os
import signal
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock
from zipfile import ZipFile

if __package__:
    from . import (
        auto_release,
        ci_restore_mtime,
        compare_android_signers,
        docs_sync,
        package_ios,
    )
else:
    import auto_release
    import ci_restore_mtime
    import compare_android_signers
    import docs_sync
    import package_ios

SCRIPTS = Path(__file__).resolve().parent
PACKAGE_IOS_SCRIPT = SCRIPTS / "package_ios.py"
RESTORE_MTIME_SCRIPT = SCRIPTS / "ci_restore_mtime.py"
HEAD_SHA = "a" * 40
VERSION_FULL = "1.0.1+2"
SEMVER = "1.0.1"
REPO = "Mr-cjf/legado-cross"


def write_artifact(
    root: Path, directory_name: str, asset_name: str, payload: bytes
) -> str:
    """构造一个平台 artifact 目录（资产 + 自带 SHA256SUMS.txt），返回摘要。"""
    directory = root / directory_name
    directory.mkdir(parents=True, exist_ok=True)
    (directory / asset_name).write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (directory / "SHA256SUMS.txt").write_text(
        f"{digest}  {asset_name}\n", encoding="utf-8"
    )
    return digest


def write_checksums_dir(root: Path, entries: dict[str, str]) -> Path:
    directory = root / f"legado-cross-release-checksums-{VERSION_FULL}-{HEAD_SHA}"
    directory.mkdir(parents=True, exist_ok=True)
    text = "".join(f"{entries[name]}  {name}\n" for name in sorted(entries))
    (directory / "SHA256SUMS.txt").write_text(text, encoding="utf-8")
    return directory


def parse_checksum_text(text: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        digest, name = line.split("  ", 1)
        result[name] = digest
    return result


def build_core_artifacts(root: Path) -> dict[str, str]:
    digests = {
        "android": write_artifact(
            root,
            f"legado-cross-android-{VERSION_FULL}-{HEAD_SHA}-signed",
            "legado-cross-android.apk",
            b"android-apk-bytes",
        ),
        "windows": write_artifact(
            root,
            f"legado-cross-windows-{VERSION_FULL}-{HEAD_SHA}",
            "legado-cross-windows-x64.zip",
            b"windows-zip-bytes",
        ),
        "linux": write_artifact(
            root,
            f"legado-cross-linux-{VERSION_FULL}-{HEAD_SHA}",
            "legado-cross-linux-x64.tar.gz",
            b"linux-tgz-bytes",
        ),
    }
    write_checksums_dir(
        root,
        {
            "legado-cross-android.apk": digests["android"],
            "legado-cross-windows-x64.zip": digests["windows"],
            "legado-cross-linux-x64.tar.gz": digests["linux"],
        },
    )
    return digests


def build_macos_ios_artifacts(root: Path) -> dict[str, str]:
    digests = {
        "macos": write_artifact(
            root,
            f"legado-cross-macos-{VERSION_FULL}-{HEAD_SHA}-unsigned",
            "legado-cross-macos-universal.zip",
            b"macos-zip-bytes",
        ),
        "ios": write_artifact(
            root,
            f"legado-cross-ios-{VERSION_FULL}-{HEAD_SHA}-unsigned",
            "legado-cross-ios.ipa",
            b"ios-ipa-bytes",
        ),
    }
    return digests


def build_merged_checksums(root: Path, digests: dict[str, str]) -> None:
    assets = {platform.key: platform.asset for platform in auto_release.ALL_PLATFORMS}
    write_checksums_dir(
        root, {assets[key]: digest for key, digest in digests.items() if key in assets}
    )


class PackageIosTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def make_app(self) -> Path:
        app = self.root / "Runner.app"
        (app / "Frameworks").mkdir(parents=True)
        runner = app / "Runner"
        runner.write_bytes(b"#!/bin/sh\necho runner\n")
        runner.chmod(0o755)
        (app / "Info.plist").write_bytes(b"<?xml version='1.0'?><plist/>")
        (app / "Frameworks" / "App.framework").write_bytes(b"framework-bytes")
        return app

    def run_script(self, *args: str, output_env: Path | None = None):
        env = dict(os.environ)
        if output_env is not None:
            env["GITHUB_OUTPUT"] = str(output_env)
        else:
            env.pop("GITHUB_OUTPUT", None)
        return subprocess.run(
            [sys.executable, str(PACKAGE_IOS_SCRIPT), *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )

    def test_打包_app_dir_生成固定名_ipa_校验和并保留可执行权限(self):
        app = self.make_app()
        output = self.root / "out"
        gh_output = self.root / "github-output.txt"
        gh_output.write_text("", encoding="utf-8")
        result = self.run_script(
            "--app-dir",
            str(app),
            "--output",
            str(output),
            "--unsigned",
            output_env=gh_output,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        ipa = output / package_ios.ARCHIVE_NAME
        self.assertEqual(ipa.name, "legado-cross-ios.ipa")
        self.assertTrue(ipa.is_file())
        digest = hashlib.sha256(ipa.read_bytes()).hexdigest()
        sums = (output / "SHA256SUMS.txt").read_text(encoding="utf-8")
        self.assertEqual(sums, f"{digest}  legado-cross-ios.ipa\n")
        self.assertIn("unsigned=true", gh_output.read_text(encoding="utf-8"))
        with ZipFile(ipa) as archive:
            names = archive.namelist()
            self.assertIn("Payload/Runner.app/Runner", names)
            self.assertIn("Payload/Runner.app/Info.plist", names)
            info = archive.getinfo("Payload/Runner.app/Runner")
            self.assertTrue((info.external_attr >> 16) & 0o111)

    def test_未传_unsigned_时写入_false(self):
        app = self.make_app()
        output = self.root / "out"
        gh_output = self.root / "github-output.txt"
        gh_output.write_text("", encoding="utf-8")
        result = self.run_script(
            "--app-dir", str(app), "--output", str(output), output_env=gh_output
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("unsigned=false", gh_output.read_text(encoding="utf-8"))

    def test_复制已有_ipa(self):
        source = self.root / "built.ipa"
        source.write_bytes(b"fake-ipa-payload")
        output = self.root / "out"
        result = self.run_script("--ipa", str(source), "--output", str(output))
        self.assertEqual(result.returncode, 0, result.stderr)
        ipa = output / package_ios.ARCHIVE_NAME
        self.assertEqual(ipa.read_bytes(), source.read_bytes())
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        self.assertEqual(
            (output / "SHA256SUMS.txt").read_text(encoding="utf-8"),
            f"{digest}  legado-cross-ios.ipa\n",
        )

    def test_缺少输入或两个输入都传时报错(self):
        output = self.root / "out"
        self.assertNotEqual(self.run_script("--output", str(output)).returncode, 0)
        app = self.make_app()
        source = self.root / "built.ipa"
        source.write_bytes(b"ipa")
        result = self.run_script(
            "--app-dir", str(app), "--ipa", str(source), "--output", str(output)
        )
        self.assertNotEqual(result.returncode, 0)

    def test_help_正常退出(self):
        result = self.run_script("--help")
        self.assertEqual(result.returncode, 0, result.stderr)


class RestoreMtimeTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.intermediates = self.root / "intermediates"
        self.env = {
            **os.environ,
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
        }

    def git(self, *args: str) -> str:
        result = subprocess.run(
            ["git", *args],
            cwd=self.repo,
            env=self.env,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            check=True,
        )
        return result.stdout.strip()

    def commit(self, message: str) -> str:
        self.git("-c", "user.email=test@example.com", "-c", "user.name=Test", "commit", "-q", "-m", message)
        return self.git("rev-parse", "HEAD")

    def run_script(self, *args: str):
        return subprocess.run(
            [sys.executable, str(RESTORE_MTIME_SCRIPT), *args],
            cwd=self.repo,
            env=self.env,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )

    def test_回拨未变更文件_mtime_且_mark_写入_HEAD(self):
        self.git("init", "-q")
        (self.repo / "unchanged.txt").write_text("same\n", encoding="utf-8")
        (self.repo / "changed.txt").write_text("v1\n", encoding="utf-8")
        self.git("add", "--", "unchanged.txt", "changed.txt")
        first_sha = self.commit("first")
        (self.repo / "changed.txt").write_text("v2\n", encoding="utf-8")
        self.git("add", "--", "changed.txt")
        head_sha = self.commit("second")
        self.assertNotEqual(first_sha, head_sha)

        self.intermediates.mkdir(parents=True)
        (self.intermediates / ".last-build-sha").write_text(
            f"{first_sha}\n", encoding="utf-8"
        )
        changed_path = self.repo / "changed.txt"
        before_mtime_ns = changed_path.stat().st_mtime_ns
        result = self.run_script("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            int((self.repo / "unchanged.txt").stat().st_mtime), 946684800
        )
        self.assertEqual(changed_path.stat().st_mtime_ns, before_mtime_ns)
        self.assertIn("本次变更文件数 1", result.stdout)

        result = self.run_script("--intermediates", str(self.intermediates), "--mark")
        self.assertEqual(result.returncode, 0, result.stderr)
        marker = self.intermediates / ".last-build-sha"
        self.assertEqual(marker.read_text(encoding="utf-8").strip(), head_sha)

    def test_同一提交重跑时仍回拨全部跟踪文件(self):
        self.git("init", "-q")
        (self.repo / "file.txt").write_text("x\n", encoding="utf-8")
        self.git("add", "--", "file.txt")
        sha = self.commit("first")
        self.intermediates.mkdir(parents=True)
        (self.intermediates / ".last-build-sha").write_text(f"{sha}\n", encoding="utf-8")
        result = self.run_script("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(int((self.repo / "file.txt").stat().st_mtime), 946684800)
        self.assertIn("本次变更文件数 0", result.stdout)

    def test_无上次构建记录时跳过且不报错(self):
        self.git("init", "-q")
        (self.repo / "file.txt").write_text("x\n", encoding="utf-8")
        self.git("add", "--", "file.txt")
        self.commit("first")
        result = self.run_script("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("无上次构建记录", result.stdout)
        self.assertNotEqual(
            int((self.repo / "file.txt").stat().st_mtime), 946684800
        )

    def test_git_diff_失败时不改_mtime_且返回_0(self):
        self.git("init", "-q")
        (self.repo / "file.txt").write_text("x\n", encoding="utf-8")
        self.git("add", "--", "file.txt")
        self.commit("first")
        self.intermediates.mkdir(parents=True)
        (self.intermediates / ".last-build-sha").write_text(
            f"{'b' * 40}\n", encoding="utf-8"
        )
        result = self.run_script("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("::warning::", result.stdout)
        self.assertNotEqual(
            int((self.repo / "file.txt").stat().st_mtime), 946684800
        )

    def test_非_utf8_控制台下所有打印路径不崩溃(self):
        # 模拟 GitHub Windows runner 的 cp1252 控制台；显式关掉 UTF-8 模式以让 PYTHONIOENCODING 生效。
        env = {**self.env, "PYTHONIOENCODING": "cp1252", "PYTHONUTF8": "0"}

        def run_cp1252(*args: str):
            return subprocess.run(
                [sys.executable, str(RESTORE_MTIME_SCRIPT), *args],
                cwd=self.repo,
                env=env,
                capture_output=True,
                encoding="utf-8",
                errors="replace",
                check=False,
            )

        self.git("init", "-q")
        (self.repo / "file.txt").write_text("x\n", encoding="utf-8")
        self.git("add", "--", "file.txt")
        sha = self.commit("first")

        # 无 marker（首次冷启动）：中文提示不应触发 UnicodeEncodeError。
        result = run_cp1252("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("UnicodeEncodeError", result.stderr)
        self.assertIn("无上次构建记录", result.stdout)

        # 有 marker 且同一提交重跑：回拨未变更文件并打印中文统计。
        self.intermediates.mkdir(parents=True)
        marker = self.intermediates / ".last-build-sha"
        marker.write_text(f"{sha}\n", encoding="utf-8")
        result = run_cp1252("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("本次变更文件数 0", result.stdout)
        self.assertEqual(int((self.repo / "file.txt").stat().st_mtime), 946684800)

        # --mark：中文输出并写回 HEAD。
        result = run_cp1252("--intermediates", str(self.intermediates), "--mark")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("已记录上次构建 sha", result.stdout)
        self.assertEqual(marker.read_text(encoding="utf-8").strip(), sha)

        # 无效 marker：::warning 中文告警仍不崩溃。
        marker.write_text("not-a-sha\n", encoding="utf-8")
        result = run_cp1252("--intermediates", str(self.intermediates))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("::warning::上次构建记录无效", result.stdout)


class ValidateRunTest(unittest.TestCase):
    def make_run(self, **overrides) -> dict:
        run = {
            "workflowName": auto_release.WORKFLOW_NAME,
            "conclusion": "success",
            "event": "push",
            "headBranch": "main",
            "headSha": HEAD_SHA,
        }
        run.update(overrides)
        return run

    def test_接受_main_push_与手动_dispatch(self):
        self.assertEqual(
            auto_release.validate_run("1", self.make_run()), HEAD_SHA
        )
        self.assertEqual(
            auto_release.validate_run(
                "2", self.make_run(event="workflow_dispatch")
            ),
            HEAD_SHA,
        )

    def test_拒绝非_main_失败工作流与非法_sha(self):
        cases = [
            self.make_run(headBranch="feature/x"),
            self.make_run(event="pull_request"),
            self.make_run(conclusion="failure"),
            self.make_run(workflowName="其它工作流"),
            self.make_run(headSha="not-a-sha"),
        ]
        for run in cases:
            with self.assertRaises(auto_release.ReleaseError):
                auto_release.validate_run("9", run)


class ReleaseArtifactsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.download_root = self.root / "artifacts"
        self.download_root.mkdir()

    def test_五端产物选择与打包生成十二个资产(self):
        digests = {
            **build_core_artifacts(self.download_root),
            **build_macos_ios_artifacts(self.download_root),
        }
        build_merged_checksums(self.download_root, digests)
        groups = auto_release.scan_artifact_dirs(self.download_root)
        self.assertEqual(len(groups["macos"]), 1)
        self.assertEqual(len(groups["ios"]), 1)
        self.assertEqual(len(groups["checksums"]), 1)

        selected, missing = auto_release.select_release_artifacts(
            groups, VERSION_FULL
        )
        self.assertEqual(missing, [])
        self.assertEqual(
            set(selected),
            {"android", "windows", "linux", "macos", "ios"},
        )

        verified = {
            platform.key: auto_release.verify_platform_artifact(
                platform, selected[platform.key]
            )
            for platform in auto_release.ALL_PLATFORMS
            if platform.key in selected
        }
        self.assertEqual(verified, digests)
        verification = auto_release.verify_merged_checksum(
            groups, verified, VERSION_FULL
        )
        self.assertIn("五端", verification)

        output = self.root / "release-assets"
        staged = auto_release.stage_release_assets(
            output, SEMVER, selected, verified
        )
        self.assertEqual(len(staged), 2 * 5 + 2)
        self.assertEqual(len(staged), 12)
        names = {path.name for path in staged}
        expected = {
            "legado-cross-android.apk",
            "legado-cross-android-1.0.1.apk",
            "legado-cross-windows-x64.zip",
            "legado-cross-windows-x64-1.0.1.zip",
            "legado-cross-linux-x64.tar.gz",
            "legado-cross-linux-x64-1.0.1.tar.gz",
            "legado-cross-macos-universal.zip",
            "legado-cross-macos-universal-1.0.1.zip",
            "legado-cross-ios.ipa",
            "legado-cross-ios-1.0.1.ipa",
            "SHA256SUMS.txt",
            "SHA256SUMS-1.0.1.txt",
        }
        self.assertEqual(names, expected)
        old_sums = parse_checksum_text(
            (output / "SHA256SUMS.txt").read_text(encoding="utf-8")
        )
        self.assertEqual(
            set(old_sums),
            {
                "legado-cross-android.apk",
                "legado-cross-windows-x64.zip",
                "legado-cross-linux-x64.tar.gz",
                "legado-cross-macos-universal.zip",
                "legado-cross-ios.ipa",
            },
        )
        copy_sums = parse_checksum_text(
            (output / "SHA256SUMS-1.0.1.txt").read_text(encoding="utf-8")
        )
        self.assertEqual(len(copy_sums), 5)
        self.assertEqual(old_sums["legado-cross-ios.ipa"], digests["ios"])
        self.assertEqual(
            copy_sums["legado-cross-macos-universal-1.0.1.zip"],
            digests["macos"],
        )

    def test_仅核心三端时仍为八个资产且正常通过(self):
        digests = build_core_artifacts(self.download_root)
        build_merged_checksums(self.download_root, digests)
        groups = auto_release.scan_artifact_dirs(self.download_root)
        self.assertEqual(groups["macos"], [])
        self.assertEqual(groups["ios"], [])
        selected, missing = auto_release.select_release_artifacts(
            groups, VERSION_FULL
        )
        # missing 仅作提示（缺 macOS/iOS），不再阻断发布。
        self.assertEqual(len(missing), 2)
        self.assertTrue(all("macos" in item or "ios" in item for item in missing))
        self.assertEqual(set(selected), {"android", "windows", "linux"})
        verified = {
            platform.key: auto_release.verify_platform_artifact(
                platform, selected[platform.key]
            )
            for platform in auto_release.ALL_PLATFORMS
            if platform.key in selected
        }
        self.assertIn(
            "三端",
            auto_release.verify_merged_checksum(groups, verified, VERSION_FULL),
        )
        staged = auto_release.stage_release_assets(
            self.root / "release-assets", SEMVER, selected, verified
        )
        self.assertEqual(len(staged), 8)

    def test_render_notes_按平台与签名状态生成提示(self):
        common = dict(
            semver=SEMVER,
            version_full=VERSION_FULL,
            run_id="1",
            run_url=f"https://github.com/{REPO}/actions/runs/1",
            head_sha=HEAD_SHA,
            changes=["修复若干问题"],
            verification="合并校验和 artifact 与五端产物逐条一致",
            selected_platforms=("android", "windows", "linux", "macos", "ios"),
        )
        unsigned = auto_release.render_notes(
            **common, unsigned_macos=True, unsigned_ios=True
        )
        self.assertIn("**macOS 安装包（未签名）**", unsigned)
        self.assertIn("**iOS 安装包（未签名 IPA，需重签安装）**", unsigned)
        self.assertIn("legado-cross-macos-universal.zip", unsigned)
        self.assertIn("legado-cross-ios.ipa", unsigned)
        self.assertIn("legado-cross-macos-universal-1.0.1.zip", unsigned)
        self.assertIn("legado-cross-ios-1.0.1.ipa", unsigned)
        self.assertIn("五端", unsigned)

        signed = auto_release.render_notes(
            **common, unsigned_macos=False, unsigned_ios=False
        )
        self.assertNotIn("未签名", signed)
        self.assertNotIn("## 安装提示", signed)

        legacy = auto_release.render_notes(
            semver=SEMVER,
            version_full=VERSION_FULL,
            run_id="1",
            run_url=f"https://github.com/{REPO}/actions/runs/1",
            head_sha=HEAD_SHA,
            changes=[],
            verification="合并校验和 artifact 与三端产物逐条一致",
        )
        self.assertNotIn("legado-cross-macos-universal.zip", legacy)
        self.assertNotIn("legado-cross-ios.ipa", legacy)
        self.assertIn("三端", legacy)


class ReleaseFlowTest(unittest.TestCase):
    """mock 掉 gh 调用，验证 release() 串联选择/校验/打包/说明的全流程。"""

    def test_release_端到端五端未签名(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        source = Path(temporary.name) / "downloaded"
        source.mkdir()
        digests = {
            **build_core_artifacts(source),
            **build_macos_ios_artifacts(source),
        }
        build_merged_checksums(source, digests)

        def fake_download(repo, run_id, destination):
            for child in source.iterdir():
                shutil.copytree(child, destination / child.name)

        captured: dict = {}

        def fake_create_release(
            repo, tag, semver, head_sha, notes_file, assets, *, mark_latest=True
        ):
            captured["tag"] = tag
            captured["mark_latest"] = mark_latest
            captured["semver"] = semver
            captured["notes"] = notes_file.read_text(encoding="utf-8")
            captured["assets"] = sorted(path.name for path in assets)
            return "release created"

        run = {
            "workflowName": auto_release.WORKFLOW_NAME,
            "conclusion": "success",
            "event": "workflow_dispatch",
            "headBranch": "main",
            "headSha": HEAD_SHA,
            "url": f"https://github.com/{REPO}/actions/runs/12345",
        }
        with mock.patch.object(
            auto_release, "fetch_run_info", return_value=run
        ), mock.patch.object(
            auto_release, "fetch_pubspec", return_value="version: 1.0.1+2\n"
        ), mock.patch.object(
            auto_release, "release_exists", return_value=False
        ), mock.patch.object(
            auto_release, "tag_exists", return_value=False
        ), mock.patch.object(
            auto_release, "list_artifacts", return_value=[{"name": "artifact"}]
        ), mock.patch.object(
            auto_release, "download_artifacts", side_effect=fake_download
        ), mock.patch.object(
            auto_release, "collect_changes", return_value=["修复若干问题"]
        ), mock.patch.object(
            auto_release,
            "run_command",
            return_value=subprocess.CompletedProcess(
                ["gh"], 0, stdout="v1.0.0\n", stderr=""
            ),
        ), mock.patch.object(
            auto_release, "create_release", side_effect=fake_create_release
        ):
            tag, count, verification = auto_release.release(REPO, "12345")

        self.assertEqual(tag, "v1.0.1")
        self.assertEqual(count, 12)
        self.assertIn("五端", verification)
        self.assertEqual(captured["tag"], "v1.0.1")
        self.assertTrue(captured["mark_latest"])
        self.assertEqual(captured["semver"], "1.0.1")
        self.assertEqual(len(captured["assets"]), 12)
        self.assertIn("legado-cross-macos-universal.zip", captured["assets"])
        self.assertIn("legado-cross-macos-universal-1.0.1.zip", captured["assets"])
        self.assertIn("legado-cross-ios.ipa", captured["assets"])
        self.assertIn("legado-cross-ios-1.0.1.ipa", captured["assets"])
        self.assertIn("legado-cross-ios.ipa", captured["notes"])
        self.assertIn("**macOS 安装包（未签名）**", captured["notes"])
        self.assertIn("**iOS 安装包（未签名 IPA，需重签安装）**", captured["notes"])


class ExtraRunSignedMacosTest(unittest.TestCase):
    """--extra-run-id 用「自动发布」运行的已公证 macOS 附件覆盖「自动构建」运行的分组。"""

    RUN_ID = "12345"
    EXTRA_RUN_ID = "67890"
    UNSIGNED_MACOS_DIR = f"legado-cross-macos-{VERSION_FULL}-{HEAD_SHA}-unsigned"
    SIGNED_MACOS_DIR = f"legado-cross-macos-{VERSION_FULL}-{HEAD_SHA}"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.base = root / "base"
        self.base.mkdir()
        self.extra = root / "extra"
        self.extra.mkdir()
        self.core = build_core_artifacts(self.base)
        self.unsigned_digest = write_artifact(
            self.base,
            self.UNSIGNED_MACOS_DIR,
            "legado-cross-macos-universal.zip",
            b"unsigned-macos-zip-bytes",
        )
        build_merged_checksums(self.base, {**self.core, "macos": self.unsigned_digest})
        self.signed_digest = write_artifact(
            self.extra,
            self.SIGNED_MACOS_DIR,
            "legado-cross-macos-universal.zip",
            b"notarized-macos-zip-bytes",
        )
        build_merged_checksums(self.extra, {**self.core, "macos": self.signed_digest})

    def run_release(self, extra_run_id):
        sources = {self.RUN_ID: self.base, self.EXTRA_RUN_ID: self.extra}
        captured: dict = {"downloads": []}

        def fake_download(repo, run_id, destination):
            captured["downloads"].append(run_id)
            for child in sources[run_id].iterdir():
                shutil.copytree(child, destination / child.name)

        def fake_create_release(
            repo, tag, semver, head_sha, notes_file, assets, *, mark_latest=True
        ):
            captured["assets"] = {
                path.name: hashlib.sha256(path.read_bytes()).hexdigest()
                for path in assets
            }
            captured["notes"] = notes_file.read_text(encoding="utf-8")
            return "release created"

        run = {
            "workflowName": auto_release.WORKFLOW_NAME,
            "conclusion": "success",
            "event": "push",
            "headBranch": "main",
            "headSha": HEAD_SHA,
            "url": f"https://github.com/{REPO}/actions/runs/{self.RUN_ID}",
        }
        with mock.patch.object(
            auto_release, "fetch_run_info", return_value=run
        ), mock.patch.object(
            auto_release, "fetch_pubspec", return_value="version: 1.0.1+2\n"
        ), mock.patch.object(
            auto_release, "release_exists", return_value=False
        ), mock.patch.object(
            auto_release, "tag_exists", return_value=False
        ), mock.patch.object(
            auto_release, "list_artifacts", return_value=[{"name": "artifact"}]
        ), mock.patch.object(
            auto_release, "download_artifacts", side_effect=fake_download
        ), mock.patch.object(
            auto_release, "collect_changes", return_value=["修复若干问题"]
        ), mock.patch.object(
            auto_release,
            "run_command",
            return_value=subprocess.CompletedProcess(
                ["gh"], 0, stdout="v1.0.0\n", stderr=""
            ),
        ), mock.patch.object(
            auto_release, "create_release", side_effect=fake_create_release
        ):
            result = auto_release.release(
                REPO, self.RUN_ID, extra_run_id=extra_run_id
            )
        return result, captured

    def test_额外运行的已公证_macOS_覆盖未签名产物(self):
        (tag, count, verification), captured = self.run_release(self.EXTRA_RUN_ID)

        self.assertEqual(tag, "v1.0.1")
        self.assertEqual(count, 10)
        self.assertEqual(captured["downloads"], [self.RUN_ID, self.EXTRA_RUN_ID])
        self.assertNotEqual(self.signed_digest, self.unsigned_digest)
        self.assertEqual(
            captured["assets"]["legado-cross-macos-universal.zip"], self.signed_digest
        )
        self.assertEqual(
            captured["assets"]["legado-cross-macos-universal-1.0.1.zip"],
            self.signed_digest,
        )
        self.assertIn("Developer ID 签名并公证", captured["notes"])
        self.assertNotIn("**macOS 安装包（未签名）**", captured["notes"])
        self.assertIn("四端", verification)

    def test_不传额外运行时沿用未签名_macOS_产物(self):
        (tag, count, verification), captured = self.run_release(None)

        self.assertEqual(tag, "v1.0.1")
        self.assertEqual(count, 10)
        self.assertEqual(captured["downloads"], [self.RUN_ID])
        self.assertEqual(
            captured["assets"]["legado-cross-macos-universal.zip"],
            self.unsigned_digest,
        )
        self.assertIn("**macOS 安装包（未签名）**", captured["notes"])
        self.assertIn("四端", verification)

    def test_额外运行的合并校验和与已公证产物不一致时报错(self):
        # 合并校验和仍记录未签名产物的摘要：verify_merged_checksum 必须报错且不发布。
        build_merged_checksums(
            self.extra, {**self.core, "macos": self.unsigned_digest}
        )
        with self.assertRaises(auto_release.ReleaseError) as caught:
            self.run_release(self.EXTRA_RUN_ID)
        self.assertIn("合并校验和与 macos 产物不一致", str(caught.exception))

    def test_合并分组只覆盖_macos_与合并校验和(self):
        base_groups = {
            "android": [Path("android-signed")],
            "windows": [],
            "linux": [],
            "macos": [Path("unsigned")],
            "ios": [],
            "checksums": [Path("base-checksums")],
        }
        extra_groups = {
            "android": [],
            "windows": [],
            "linux": [],
            "macos": [Path("signed")],
            "ios": [],
            "checksums": [Path("extra-checksums")],
        }
        merged = auto_release.merge_artifact_groups(base_groups, extra_groups)
        self.assertEqual(merged["macos"], [Path("signed")])
        self.assertEqual(merged["checksums"], [Path("extra-checksums")])
        self.assertEqual(merged["android"], [Path("android-signed")])
        # 额外运行没有对应分组时保留原分组，避免丢失「自动构建」的产物。
        kept = auto_release.merge_artifact_groups(
            base_groups, {"macos": [], "checksums": []}
        )
        self.assertEqual(kept["macos"], [Path("unsigned")])
        self.assertEqual(kept["checksums"], [Path("base-checksums")])


def make_ctx(**overrides) -> docs_sync.Ctx:
    defaults = dict(
        repo=REPO,
        semver=SEMVER,
        build="2",
        version_full=VERSION_FULL,
        tag=f"v{SEMVER}",
        release_id="123",
        release_url=f"https://github.com/{REPO}/releases/tag/v{SEMVER}",
        head_sha=HEAD_SHA,
        baseline_sha=HEAD_SHA[:8],
        run_id="1",
        run_url=f"https://github.com/{REPO}/actions/runs/1",
        date="2027-01-02",
        summary="摘要",
        prev_semver="1.0.0",
        prev_tag="v1.0.0",
    )
    defaults.update(overrides)
    return docs_sync.Ctx(**defaults)


class DocsSyncAssetsTest(unittest.TestCase):
    def test_parse_assets_包含_macos_与_ios(self):
        payload = {
            "assets": [
                {"name": "legado-cross-android.apk", "size": 10, "digest": "sha256:" + "1" * 64},
                {"name": "legado-cross-macos-universal.zip", "size": 20, "digest": "sha256:" + "2" * 64},
                {"name": "legado-cross-ios.ipa", "size": 30, "digest": "sha256:" + "3" * 64},
            ]
        }
        assets = docs_sync.parse_assets(payload)
        self.assertIn("legado-cross-macos-universal.zip", assets)
        self.assertIn("legado-cross-ios.ipa", assets)
        self.assertEqual(assets["legado-cross-ios.ipa"].sha256, "3" * 64)

    def test_readme_下载入口按资产存在追加_macos_与_ios(self):
        line = "**[下载 Android APK](https://old)**　**[下载 Windows x64 ZIP](https://old2)**"
        warnings: list[str] = []
        with_new = docs_sync.apply_readme(
            line, make_ctx(has_macos=True, has_ios=True), warnings
        )
        self.assertIn(
            f"{docs_sync_custom_base()}/legado-cross-macos-universal-{SEMVER}.zip",
            with_new,
        )
        self.assertIn(f"{docs_sync_custom_base()}/legado-cross-ios-{SEMVER}.ipa", with_new)
        self.assertIn("下载 Android APK", with_new)
        self.assertIn("下载 Windows x64 ZIP", with_new)

        without_new = docs_sync.apply_readme(line, make_ctx(), warnings)
        self.assertNotIn("macos", without_new)
        self.assertNotIn("ios.ipa", without_new)

    def test_版本索引文案含_macos_ios_副本名(self):
        row = (
            "| [icu-live-acceptance/README.md](icu-live-acceptance/README.md) | "
            "说明 |\n"
        )
        warnings: list[str] = []
        text = docs_sync.apply_versions_index(
            row, make_ctx(has_macos=True, has_ios=True), warnings
        )
        self.assertIn("十二资产", text)
        self.assertIn("六资产", text)
        self.assertIn("legado-cross-macos-universal-1.0.1.zip", text)
        self.assertIn("legado-cross-ios-1.0.1.ipa", text)

        legacy = docs_sync.apply_versions_index(row, make_ctx(), warnings)
        self.assertIn("八资产", legacy)
        self.assertIn("四资产", legacy)
        self.assertNotIn("macos", legacy)
        self.assertNotIn("ios.ipa", legacy)


def docs_sync_custom_base() -> str:
    return f"https://github.com/{REPO}/releases/download/v{SEMVER}"


class DocsSyncMergePrTest(unittest.TestCase):
    def make_args(self):
        return SimpleNamespace(base="main", merge_timeout=60, check_interval=1)

    def fake_run(self, command, *, check=True, cwd=None):
        text = " ".join(command)
        if "--auto" in command:
            return subprocess.CompletedProcess(
                command, 1, stdout="", stderr="auto-merge is not enabled"
            )
        if "pr" in command and "checks" in command:
            return subprocess.CompletedProcess(
                command,
                8,
                stdout=json.dumps([{"bucket": "fail", "name": "workflow file issue"}]),
                stderr="",
            )
        if "pr" in command and "view" in command:
            payload = {
                "headRefOid": HEAD_SHA,
                "files": [
                    {"path": "README.md"},
                    {"path": "updates/releases.json"},
                ],
            }
            return subprocess.CompletedProcess(
                command, 0, stdout=json.dumps(payload), stderr=""
            )
        if "pr" in command and "merge" in command:
            return subprocess.CompletedProcess(command, 0, stdout="merged", stderr="")
        raise AssertionError(f"unexpected gh call: {command}")

    def fake_gh_json(self, *args):
        joined = " ".join(args)
        if "actions/runs?" in joined:
            return {
                "workflow_runs": [
                    {
                        "id": 99,
                        "name": auto_release.WORKFLOW_NAME,
                        "conclusion": "failure",
                    }
                ]
            }
        if "/actions/runs/99/jobs" in joined:
            return {"total_count": 0, "jobs": []}
        raise AssertionError(f"unexpected gh api call: {joined}")

    def test_零_job_工作流失败且仅文档改动时忽略失败并合并(self):
        with mock.patch.object(
            docs_sync, "run_command", side_effect=self.fake_run
        ), mock.patch.object(
            docs_sync, "gh_json", side_effect=self.fake_gh_json
        ):
            result = docs_sync.merge_pr(
                make_ctx(),
                7,
                self.make_args(),
                ["README.md", "updates/releases.json"],
            )
        self.assertIn("已合并", result)

    def test_含代码改动时仍按原逻辑拒绝合并(self):
        with mock.patch.object(
            docs_sync, "run_command", side_effect=self.fake_run
        ), mock.patch.object(
            docs_sync, "gh_json", side_effect=self.fake_gh_json
        ):
            with self.assertRaises(docs_sync.SyncError):
                docs_sync.merge_pr(
                    make_ctx(),
                    7,
                    self.make_args(),
                    ["apps/reader/lib/main.dart"],
                )

    def test_存在真实失败_job_时仍拒绝合并(self):
        def failing_jobs(*args):
            joined = " ".join(args)
            if "actions/runs?" in joined:
                return {
                    "workflow_runs": [
                        {
                            "id": 99,
                            "name": auto_release.WORKFLOW_NAME,
                            "conclusion": "failure",
                        }
                    ]
                }
            if "/actions/runs/99/jobs" in joined:
                return {"total_count": 3, "jobs": [{}, {}, {}]}
            raise AssertionError(joined)

        with mock.patch.object(
            docs_sync, "run_command", side_effect=self.fake_run
        ), mock.patch.object(docs_sync, "gh_json", side_effect=failing_jobs):
            with self.assertRaises(docs_sync.SyncError):
                docs_sync.merge_pr(
                    make_ctx(),
                    7,
                    self.make_args(),
                    ["README.md"],
                )

    def test_检查全部通过时正常合并(self):
        def passing_run(command, *, check=True, cwd=None):
            text = " ".join(command)
            if "--auto" in command:
                return subprocess.CompletedProcess(
                    command, 1, stdout="", stderr="auto-merge is not enabled"
                )
            if "pr" in command and "checks" in command:
                return subprocess.CompletedProcess(
                    command,
                    0,
                    stdout=json.dumps([{"bucket": "pass", "name": "test"}]),
                    stderr="",
                )
            if "pr" in command and "merge" in command:
                return subprocess.CompletedProcess(command, 0, stdout="merged", stderr="")
            raise AssertionError(f"unexpected gh call: {command}")

        with mock.patch.object(
            docs_sync, "run_command", side_effect=passing_run
        ), mock.patch.object(
            docs_sync,
            "gh_json",
            side_effect=AssertionError("正常路径不应调用 gh_json"),
        ):
            result = docs_sync.merge_pr(
                make_ctx(), 7, self.make_args(), ["README.md"]
            )
        self.assertIn("已合并", result)


class ConstantsTest(unittest.TestCase):
    def test_脚本常量一致性(self):
        self.assertEqual(package_ios.ARCHIVE_NAME, auto_release.IOS_ASSET)
        self.assertEqual(package_ios.ARCHIVE_NAME, docs_sync.IOS_ASSET)
        self.assertEqual(auto_release.MACOS_ASSET, docs_sync.MACOS_ASSET)
        self.assertEqual(ci_restore_mtime.OLD_MTIME, 946684800)
        self.assertEqual(auto_release.CN_COUNT[3], "三")
        self.assertEqual(len(auto_release.ALL_PLATFORMS), 5)


def load_auto_release_fresh():
    spec = importlib.util.spec_from_file_location(
        "auto_release_under_test_latest", str(SCRIPTS / "auto_release.py")
    )
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class AutoReleaseLatestMainTests(unittest.TestCase):
    def test_latest_main_mismatch_skips_release(self):
        mod = load_auto_release_fresh()
        run = {
            "workflowName": "自动构建",
            "conclusion": "success",
            "event": "push",
            "headBranch": "main",
            "headSha": "a" * 40,
        }
        with mock.patch.object(mod, "fetch_run_info", return_value=run), \
             mock.patch.object(mod, "validate_run", return_value="a" * 40), \
             mock.patch.object(
                 mod, "gh_json", return_value={"commit": {"sha": "b" * 40}}
             ):
            with self.assertRaises(mod.SkipRelease):
                mod.release("o/r", "123", require_latest_main=True)

    def test_manual_release_without_flag_skips_latest_main_check(self):
        mod = load_auto_release_fresh()
        with mock.patch.object(mod, "fetch_run_info", return_value={}), \
             mock.patch.object(mod, "validate_run", return_value="a" * 40), \
             mock.patch.object(
                 mod, "fetch_pubspec", return_value="version: 1.2.3+4"
             ), \
             mock.patch.object(mod, "release_exists", return_value=True), \
             mock.patch.object(
                 mod, "gh_json", return_value={"assets": [], "body": ""}
             ) as gh:
            with self.assertRaises(mod.SkipRelease):
                mod.release("o/r", "123", require_latest_main=False)
            # Release 已存在时会读取 Release/产物判断能否补齐，但绝不查询 main 分支。
            for call in gh.call_args_list:
                self.assertNotIn(
                    "branches/main", " ".join(str(arg) for arg in call.args)
                )


class _PortableSignal:
    """缺少 SIGALRM 的平台把 alarm 当空操作，测试才能在非 POSIX 环境跑。"""

    def __init__(self, real):
        self._real = real
        self.SIGALRM = getattr(real, "SIGALRM", None)

    def signal(self, _signum, handler):
        if self.SIGALRM is None:
            return None
        return self._real.signal(self.SIGALRM, handler)

    def alarm(self, seconds):
        if self.SIGALRM is None:
            return 0
        return self._real.alarm(seconds)


class _FakeApkResponse(io.BytesIO):
    status = 200


class CompareAndroidSignersDownloadRetryTest(unittest.TestCase):
    """旧 APK 下载只在传输类失败时重试；SHA-256 不匹配必须立即失败且不重试。"""

    OLD_APK = b"synthetic old APK"
    ASSET_URL = (
        "https://github.com/Mr-cjf/legado-cross/releases/download/"
        "preview-123abcd/legado-cross-android.apk"
    )

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.destination = Path(temporary.name) / "legado-cross-android.apk"
        for patcher in (
            mock.patch.object(
                compare_android_signers, "signal", _PortableSignal(signal)
            ),
            mock.patch.object(compare_android_signers, "time"),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.time = compare_android_signers.time

    def make_asset(self, *, sha256=None):
        return compare_android_signers.ReleaseAsset(
            self.ASSET_URL,
            len(self.OLD_APK),
            hashlib.sha256(self.OLD_APK).hexdigest() if sha256 is None else sha256,
            "preview-123abcd",
        )

    def patch_opener(self, *results):
        queue = list(results)
        opener = mock.Mock()

        def fake_open(*_args, **_kwargs):
            item = queue.pop(0)
            if isinstance(item, BaseException):
                raise item
            return item

        opener.open.side_effect = fake_open
        patcher = mock.patch.object(
            compare_android_signers.urllib.request, "build_opener", return_value=opener
        )
        patcher.start()
        self.addCleanup(patcher.stop)
        return opener

    def test_首次传输失败后重试成功(self):
        opener = self.patch_opener(
            urllib.error.URLError("connection reset"),
            _FakeApkResponse(self.OLD_APK),
        )
        compare_android_signers.download_verified_apk(
            self.make_asset(), self.destination
        )
        self.assertEqual(self.destination.read_bytes(), self.OLD_APK)
        self.assertEqual(opener.open.call_count, 2)
        self.time.sleep.assert_called_once_with(
            compare_android_signers.DOWNLOAD_RETRY_DELAY_SECONDS
        )
        self.assertFalse(
            self.destination.with_name(self.destination.name + ".part").exists()
        )

    def test_一次成功时行为与原来一致(self):
        opener = self.patch_opener(_FakeApkResponse(self.OLD_APK))
        compare_android_signers.download_verified_apk(
            self.make_asset(), self.destination
        )
        self.assertEqual(self.destination.read_bytes(), self.OLD_APK)
        self.assertEqual(opener.open.call_count, 1)
        self.time.sleep.assert_not_called()

    def test_SHA256_不匹配时不重试(self):
        opener = self.patch_opener(_FakeApkResponse(self.OLD_APK))
        with self.assertRaises(compare_android_signers.VerificationError) as caught:
            compare_android_signers.download_verified_apk(
                self.make_asset(sha256="0" * 64), self.destination
            )
        self.assertIn("SHA-256 校验不符", str(caught.exception))
        self.assertEqual(opener.open.call_count, 1)
        self.time.sleep.assert_not_called()
        self.assertFalse(self.destination.exists())


class BackfillExtraAssetsTest(unittest.TestCase):
    """Release 已存在时用本次构建产物覆盖上传（--clobber），不重建 Release。"""

    RUN_ID = "12345"
    TAG = "v1.0.1"
    CORE_ASSET_NAMES = (
        "legado-cross-android.apk",
        "legado-cross-android-1.0.1.apk",
        "legado-cross-windows-x64.zip",
        "legado-cross-windows-x64-1.0.1.zip",
        "legado-cross-linux-x64.tar.gz",
        "legado-cross-linux-x64-1.0.1.tar.gz",
        "SHA256SUMS.txt",
        "SHA256SUMS-1.0.1.txt",
    )
    EXTRA_ASSET_NAMES = (
        "legado-cross-macos-universal.zip",
        "legado-cross-macos-universal-1.0.1.zip",
        "legado-cross-ios.ipa",
        "legado-cross-ios-1.0.1.ipa",
    )
    EXISTING_BODY = "# 映想 1.0.1\n\n已有说明正文\n"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.source = Path(temporary.name) / "downloaded"
        self.source.mkdir()
        self.digests = {
            **build_core_artifacts(self.source),
            **build_macos_ios_artifacts(self.source),
        }
        build_merged_checksums(self.source, self.digests)

    def fake_download(self, repo, run_id, destination):
        for child in self.source.iterdir():
            shutil.copytree(child, destination / child.name)

    def artifact_entries(self):
        return [
            {"name": path.name}
            for path in sorted(self.source.iterdir())
            if path.is_dir()
        ]

    def release_payload(self, names):
        return {
            "id": 1,
            "tag_name": self.TAG,
            "body": self.EXISTING_BODY,
            "assets": [{"name": name} for name in names],
        }

    def existing_sums_text(self):
        return auto_release.render_checksums(
            {
                "legado-cross-android.apk": self.digests["android"],
                "legado-cross-windows-x64.zip": self.digests["windows"],
                "legado-cross-linux-x64.tar.gz": self.digests["linux"],
            }
        )

    def upload_commands(self):
        return [
            command
            for command in self.commands
            if command[:3] == ["gh", "release", "upload"]
        ]

    def uploaded_names(self, command):
        return sorted(
            Path(argument).name for argument in command if os.path.isabs(argument)
        )

    def run_release(self, payload):
        self.commands = []
        self.uploaded_sums_text = None
        self.notes_edit_text = None

        def fake_run_command(command, *, check=True):
            self.commands.append(list(command))
            if command[:3] == ["gh", "release", "download"]:
                directory = Path(command[command.index("--dir") + 1])
                directory.mkdir(parents=True, exist_ok=True)
                (directory / "SHA256SUMS.txt").write_text(
                    self.existing_sums_text(), encoding="utf-8"
                )
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            if command[:3] == ["gh", "release", "upload"]:
                for argument in command:
                    path = Path(argument)
                    if path.name == "SHA256SUMS.txt" and path.is_file():
                        self.uploaded_sums_text = path.read_text(encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            if command[:3] == ["gh", "release", "edit"]:
                notes_file = Path(command[command.index("--notes-file") + 1])
                self.notes_edit_text = notes_file.read_text(encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            raise AssertionError(f"未预期的命令：{command}")

        def fake_gh_json(*args):
            query = " ".join(args)
            if "/releases/tags/" in query:
                return payload
            if query.endswith("/artifacts?per_page=100"):
                return {"artifacts": self.artifact_entries()}
            raise AssertionError(f"未预期的 gh_json：{query}")

        run = {
            "workflowName": auto_release.WORKFLOW_NAME,
            "conclusion": "success",
            "event": "push",
            "headBranch": "main",
            "headSha": HEAD_SHA,
            "url": f"https://github.com/{REPO}/actions/runs/{self.RUN_ID}",
        }
        self.download = mock.patch.object(
            auto_release, "download_artifacts", side_effect=self.fake_download
        )
        self.download_mock = self.download.start()
        self.addCleanup(self.download.stop)
        with mock.patch.object(
            auto_release, "fetch_run_info", return_value=run
        ), mock.patch.object(
            auto_release, "fetch_pubspec", return_value="version: 1.0.1+2\n"
        ), mock.patch.object(
            auto_release, "release_exists", return_value=True
        ), mock.patch.object(
            auto_release, "gh_json", side_effect=fake_gh_json
        ), mock.patch.object(
            auto_release, "run_command", side_effect=fake_run_command
        ):
            return auto_release.release(REPO, self.RUN_ID)

    def test_已存在_Release_时按本次产物覆盖上传并合并校验和(self):
        tag, count, verification = self.run_release(
            self.release_payload(self.CORE_ASSET_NAMES)
        )

        self.assertEqual(tag, self.TAG)
        self.assertEqual(count, 12)
        self.assertIn("五端", verification)
        self.assertFalse(
            any(
                command[:3] == ["gh", "release", "create"]
                for command in self.commands
            )
        )
        uploads = self.upload_commands()
        self.assertEqual(len(uploads), 1)
        upload = uploads[0]
        self.assertIn("--clobber", upload)
        self.assertEqual(
            self.uploaded_names(upload),
            sorted(
                [
                    "legado-cross-android.apk",
                    "legado-cross-android-1.0.1.apk",
                    "legado-cross-windows-x64.zip",
                    "legado-cross-windows-x64-1.0.1.zip",
                    "legado-cross-linux-x64.tar.gz",
                    "legado-cross-linux-x64-1.0.1.tar.gz",
                    "legado-cross-macos-universal.zip",
                    "legado-cross-macos-universal-1.0.1.zip",
                    "legado-cross-ios.ipa",
                    "legado-cross-ios-1.0.1.ipa",
                    "SHA256SUMS.txt",
                ]
            ),
        )
        merged = parse_checksum_text(self.uploaded_sums_text)
        self.assertEqual(len(merged), 10)
        self.assertEqual(merged["legado-cross-android.apk"], self.digests["android"])
        self.assertEqual(
            merged["legado-cross-macos-universal.zip"], self.digests["macos"]
        )
        self.assertEqual(merged["legado-cross-ios.ipa"], self.digests["ios"])
        edits = [
            command
            for command in self.commands
            if command[:3] == ["gh", "release", "edit"]
        ]
        self.assertEqual(len(edits), 1)
        self.assertIn(self.TAG, edits[0])
        self.assertIn("已有说明正文", self.notes_edit_text)
        self.assertIn("本次更新平台", self.notes_edit_text)
        self.assertIn("xattr -cr", self.notes_edit_text)
        self.assertIn("AltStore", self.notes_edit_text)


class SinglePlatformReleaseTest(unittest.TestCase):
    """单平台改动构建后只发布该平台；已存在 Release 时只覆盖该平台文件。"""

    RUN_ID = "12345"
    TAG = "v1.0.1"
    ANDROID_DIR = f"legado-cross-android-{VERSION_FULL}-{HEAD_SHA}-signed"
    TEST_ONLY_DIR = f"legado-cross-android-{VERSION_FULL}-{HEAD_SHA}-test-only"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def make_android_source(self, name: str, directory: str = "") -> tuple[Path, str]:
        source = self.root / name
        source.mkdir(parents=True, exist_ok=True)
        digest = write_artifact(
            source,
            directory or self.ANDROID_DIR,
            "legado-cross-android.apk",
            b"android-apk-bytes",
        )
        return source, digest

    def test_仅_android_signed_产物可单独选择(self):
        source, _ = self.make_android_source("android-only")
        groups = auto_release.scan_artifact_dirs(source)
        selected, missing = auto_release.select_release_artifacts(groups, VERSION_FULL)
        self.assertEqual(set(selected), {"android"})
        self.assertEqual(selected["android"].name, self.ANDROID_DIR)
        self.assertTrue(missing)  # 缺其它平台仅作提示，不再阻断发布

    def test_仅_windows_产物可单独选择(self):
        source = self.root / "windows-only"
        source.mkdir(parents=True)
        write_artifact(
            source,
            f"legado-cross-windows-{VERSION_FULL}-{HEAD_SHA}",
            "legado-cross-windows-x64.zip",
            b"windows-zip-bytes",
        )
        groups = auto_release.scan_artifact_dirs(source)
        selected, missing = auto_release.select_release_artifacts(groups, VERSION_FULL)
        self.assertEqual(set(selected), {"windows"})
        self.assertNotIn("android", selected)
        self.assertTrue(missing)

    def test_没有任何产物时选中为空且不报错(self):
        selected, missing = auto_release.select_release_artifacts({}, VERSION_FULL)
        self.assertEqual(selected, {})
        self.assertEqual(len(missing), 5)

    def test_仅有测试附件时不选_android(self):
        source, _ = self.make_android_source("test-only", self.TEST_ONLY_DIR)
        groups = auto_release.scan_artifact_dirs(source)
        selected, missing = auto_release.select_release_artifacts(groups, VERSION_FULL)
        self.assertEqual(selected, {})
        self.assertIn("Android", "；".join(missing))

    def test_render_notes_仅_android_时标注本次发布平台(self):
        notes = auto_release.render_notes(
            semver=SEMVER,
            version_full=VERSION_FULL,
            run_id="1",
            run_url=f"https://github.com/{REPO}/actions/runs/1",
            head_sha=HEAD_SHA,
            changes=["修复若干问题"],
            verification="已核对各端自带 SHA256SUMS.txt",
            selected_platforms=("android",),
        )
        self.assertIn("本次发布平台：**Android**", notes)
        self.assertIn("其余平台本次未改动、未重发（可通过对应已有版本获取）。", notes)
        self.assertIn("legado-cross-android.apk", notes)
        self.assertNotIn("legado-cross-windows-x64.zip", notes)
        self.assertNotIn("**macOS 安装包（未签名）**", notes)
        self.assertNotIn("**iOS 安装包（未签名 IPA，需重签安装）**", notes)
        self.assertNotIn("## 安装提示", notes)

    def run_partial_release(self, source: Path, payload: dict):
        commands: list[list[str]] = []
        captured: dict = {}

        def fake_download(repo, run_id, destination):
            for child in source.iterdir():
                shutil.copytree(child, destination / child.name)

        def fake_run_command(command, *, check=True):
            commands.append(list(command))
            if command[:3] == ["gh", "release", "download"]:
                directory = Path(command[command.index("--dir") + 1])
                directory.mkdir(parents=True, exist_ok=True)
                (directory / "SHA256SUMS.txt").write_text(
                    auto_release.render_checksums(
                        {
                            "legado-cross-windows-x64.zip": "b" * 64,
                            "legado-cross-linux-x64.tar.gz": "c" * 64,
                        }
                    ),
                    encoding="utf-8",
                )
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            if command[:3] == ["gh", "release", "upload"]:
                for argument in command:
                    path = Path(argument)
                    if path.name == "SHA256SUMS.txt" and path.is_file():
                        captured["sums"] = path.read_text(encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            if command[:3] == ["gh", "release", "edit"]:
                notes_file = Path(command[command.index("--notes-file") + 1])
                captured["notes"] = notes_file.read_text(encoding="utf-8")
                return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
            raise AssertionError(f"未预期的命令：{command}")

        def fake_gh_json(*args):
            query = " ".join(args)
            if "/releases/tags/" in query:
                return payload
            if query.endswith("/artifacts?per_page=100"):
                return {
                    "artifacts": [
                        {"name": path.name}
                        for path in sorted(source.iterdir())
                        if path.is_dir()
                    ]
                }
            raise AssertionError(f"未预期的 gh_json：{query}")

        run = {
            "workflowName": auto_release.WORKFLOW_NAME,
            "conclusion": "success",
            "event": "push",
            "headBranch": "main",
            "headSha": HEAD_SHA,
            "url": f"https://github.com/{REPO}/actions/runs/{self.RUN_ID}",
        }
        with mock.patch.object(
            auto_release, "fetch_run_info", return_value=run
        ), mock.patch.object(
            auto_release, "fetch_pubspec", return_value="version: 1.0.1+2\n"
        ), mock.patch.object(
            auto_release, "release_exists", return_value=True
        ), mock.patch.object(
            auto_release, "gh_json", side_effect=fake_gh_json
        ), mock.patch.object(
            auto_release, "download_artifacts", side_effect=fake_download
        ), mock.patch.object(
            auto_release, "run_command", side_effect=fake_run_command
        ):
            result = auto_release.release(REPO, self.RUN_ID)
        return result, commands, captured

    def test_已存在_Release_时只覆盖_android_资产(self):
        source, digest = self.make_android_source("android-only")
        payload = {
            "id": 1,
            "tag_name": self.TAG,
            "body": "# 映想 1.0.1\n\n已有说明正文\n",
            "assets": [
                {"name": "legado-cross-windows-x64.zip"},
                {"name": "legado-cross-linux-x64.tar.gz"},
            ],
        }
        (tag, _, _), commands, captured = self.run_partial_release(source, payload)

        self.assertEqual(tag, self.TAG)
        uploads = [
            command
            for command in commands
            if command[:3] == ["gh", "release", "upload"]
        ]
        self.assertEqual(len(uploads), 1)
        upload = uploads[0]
        self.assertIn("--clobber", upload)
        self.assertEqual(
            sorted(Path(argument).name for argument in upload if os.path.isabs(argument)),
            [
                "SHA256SUMS.txt",
                "legado-cross-android-1.0.1.apk",
                "legado-cross-android.apk",
            ],
        )
        self.assertNotIn("legado-cross-windows-x64.zip", upload)
        self.assertNotIn("legado-cross-linux-x64.tar.gz", upload)
        merged = parse_checksum_text(captured["sums"])
        self.assertEqual(merged["legado-cross-windows-x64.zip"], "b" * 64)
        self.assertEqual(merged["legado-cross-linux-x64.tar.gz"], "c" * 64)
        self.assertEqual(merged["legado-cross-android.apk"], digest)
        self.assertEqual(merged["legado-cross-android-1.0.1.apk"], digest)
        self.assertIn("本次更新平台：Android", captured["notes"])
        self.assertIn("已有说明正文", captured["notes"])

    def test_Release_已存在且本次无可更新平台时跳过(self):
        source, _ = self.make_android_source("test-only", self.TEST_ONLY_DIR)
        payload = {
            "id": 1,
            "tag_name": self.TAG,
            "body": "# 映想 1.0.1\n\n已有说明正文\n",
            "assets": [{"name": "legado-cross-windows-x64.zip"}],
        }
        with self.assertRaises(auto_release.SkipRelease) as caught:
            self.run_partial_release(source, payload)
        self.assertIn("本次无新构建平台可更新", str(caught.exception))


class ReleaseNotesUserFacingTest(unittest.TestCase):
    """发布说明的用户向筛选、去重、三级分组与上限。"""

    def render(self, changes):
        return auto_release.render_notes(
            semver=SEMVER,
            version_full=VERSION_FULL,
            run_id="1",
            run_url=f"https://github.com/{REPO}/actions/runs/1",
            head_sha=HEAD_SHA,
            changes=changes,
            verification="合并校验和 artifact 与三端产物逐条一致",
            selected_platforms=("android", "windows", "linux"),
        )

    def test_筛选只保留_feat_fix_perf_refactor_并去掉前缀与_scope(self):
        messages = [
            "feat(reader): 支持自定义阅读主题\n\n详情",
            "fix: 修复章节加载失败 (#12)",
            "perf: 提升长列表滚动帧率",
            "refactor(core)!: 重构缓存层",
            "chore: 更新依赖",
            "docs: 更新 README",
            "test: 补充测试",
            "ci: 调整工作流",
            "style: 格式化代码",
            "build: 升级构建脚本",
            "release: 1.0.43",
            "1.0.43",
            "Merge pull request #144 from Mr-cjf/release/1.0.43\n\nfeat: 被合并进来的标题",
            "Merge branch 'main' into dev",
            "无前缀的普通提交标题",
        ]
        kept = [
            entry
            for entry in (auto_release.parse_user_change(m) for m in messages)
            if entry is not None
        ]
        self.assertEqual(
            [(entry.kind, entry.text, entry.pr) for entry in kept],
            [
                ("feat", "支持自定义阅读主题", ""),
                ("fix", "修复章节加载失败", "12"),
                ("perf", "提升长列表滚动帧率", ""),
                ("refactor", "重构缓存层", ""),
            ],
        )

    def test_单条标题限长(self):
        entry = auto_release.parse_user_change("feat: " + "超长标题" * 40)
        self.assertIsNotNone(entry)
        self.assertEqual(len(entry.text), auto_release.MAX_CHANGE_TITLE_LENGTH)
        self.assertTrue(entry.text.endswith("…"))

    def test_collect_changes_按_PR_编号与标题去重并限量追加链接(self):
        messages = [
            "feat(reader): 新功能 A (#11)",
            "feat: 新功能 A",
            "fix: 修复 B (#12)",
            "fix!: 修复 B (#13)",
            "perf: 更快 C (#12)",
            "refactor: 更稳 D",
            "chore: 杂务",
            "docs: 文档",
            "Merge pull request #20 from x/y\n\nfeat: 不应出现",
        ]
        compare = {
            "total_commits": len(messages),
            "commits": [{"commit": {"message": message}} for message in messages],
        }
        with mock.patch.object(
            auto_release,
            "run_command",
            return_value=subprocess.CompletedProcess(
                ["gh"], 0, stdout="v1.0.0\n", stderr=""
            ),
        ), mock.patch.object(auto_release, "gh_json", return_value=compare):
            entries = auto_release.collect_changes(REPO, HEAD_SHA, SEMVER)
            limited = auto_release.collect_changes(
                REPO, HEAD_SHA, SEMVER, max_entries=2
            )

        self.assertEqual(
            [(entry.kind, entry.text, entry.pr) for entry in entries],
            [
                ("feat", "新功能 A", "11"),
                ("fix", "修复 B", "12"),
                ("refactor", "更稳 D", ""),
            ],
        )
        self.assertEqual(
            [(entry.kind, entry.text) for entry in limited[:2]],
            [("feat", "新功能 A"), ("fix", "修复 B")],
        )
        self.assertEqual(limited[2].kind, "more")
        self.assertIn(
            f"https://github.com/{REPO}/compare/v1.0.0...{HEAD_SHA}",
            limited[2].text,
        )

    def test_collect_changes_提交列表被_API_截断时追加链接(self):
        compare = {
            "total_commits": 150,
            "commits": [{"commit": {"message": "feat: 新功能 A"}}],
        }
        with mock.patch.object(
            auto_release,
            "run_command",
            return_value=subprocess.CompletedProcess(
                ["gh"], 0, stdout="v1.0.0\n", stderr=""
            ),
        ), mock.patch.object(auto_release, "gh_json", return_value=compare):
            entries = auto_release.collect_changes(REPO, HEAD_SHA, SEMVER)
        self.assertEqual([entry.kind for entry in entries], ["feat", "more"])
        self.assertIn("其余提交见 [提交历史]", entries[1].text)

    def test_三级小节_亮点取_feat_前三条且与更新内容不重复(self):
        changes = [
            auto_release.ChangeEntry("feat", "亮点一"),
            auto_release.ChangeEntry("feat", "亮点二"),
            auto_release.ChangeEntry("fix", "修复一"),
            auto_release.ChangeEntry("feat", "亮点三"),
            auto_release.ChangeEntry("feat", "普通更新一"),
            auto_release.ChangeEntry("perf", "性能提升"),
            auto_release.ChangeEntry("refactor", "内部重构"),
            auto_release.ChangeEntry("fix", "修复二"),
        ]
        notes = self.render(changes)
        self.assertIn("## 本版更新", notes)
        self.assertIn("### 亮点\n\n- 亮点一\n- 亮点二\n- 亮点三\n", notes)
        self.assertIn(
            "### 更新内容\n\n- 普通更新一\n- 性能提升\n- 内部重构\n", notes
        )
        self.assertIn("### 修复\n\n- 修复一\n- 修复二\n", notes)
        self.assertEqual(notes.count("- 亮点一"), 1)
        self.assertLess(notes.index("### 亮点"), notes.index("### 更新内容"))
        self.assertLess(notes.index("### 更新内容"), notes.index("### 修复"))
        self.assertLess(notes.index("### 修复"), notes.index("## 下载资产"))

    def test_无_feat_时省略亮点小节且旧字符串调用兼容(self):
        notes = self.render(
            [
                "修复若干问题",
                "fix: 修复崩溃 (#5)",
                "perf: 更快",
                "chore: 升级依赖",
                "docs: 更新文档",
                "Merge pull request #9 from a/b",
            ]
        )
        self.assertNotIn("### 亮点", notes)
        self.assertNotIn("feat:", notes)
        self.assertNotIn("(#5)", notes)
        self.assertNotIn("升级依赖", notes)
        self.assertNotIn("更新文档", notes)
        self.assertNotIn("Merge pull request", notes)
        self.assertIn("### 更新内容\n\n- 修复若干问题\n- 更快\n", notes)
        self.assertIn("### 修复\n\n- 修复崩溃\n", notes)

    def test_分组上限_亮点3_更新内容3_修复5_并保留截断链接(self):
        changes = [auto_release.ChangeEntry("feat", f"功能{i}") for i in range(1, 6)]
        changes += [auto_release.ChangeEntry("perf", f"性能{i}") for i in range(1, 4)]
        changes += [auto_release.ChangeEntry("fix", f"修复{i}") for i in range(1, 8)]
        changes += [
            auto_release.ChangeEntry("more", "其余提交见 [提交历史](https://example.com)")
        ]
        notes = self.render(changes)
        for item in ("功能1", "功能2", "功能3", "功能4", "功能5", "性能1", "修复1", "修复5"):
            self.assertIn(f"- {item}\n", notes)
        for item in ("性能2", "性能3", "修复6", "修复7"):
            self.assertNotIn(f"- {item}\n", notes)
        self.assertIn("- 其余提交见 [提交历史](https://example.com)\n", notes)
        self.assertLess(notes.index("### 修复"), notes.index("- 其余提交见"))

    def test_空变更保留兜底说明且不输出三级小节(self):
        notes = self.render([])
        self.assertIn("## 本版更新\n\n- 本次发布的提交列表见构建运行链接。\n", notes)
        self.assertNotIn("### 亮点", notes)
        self.assertNotIn("### 更新内容", notes)
        self.assertNotIn("### 修复", notes)

    def test_生成的说明可被_docs_sync_摘要优先取亮点(self):
        notes = self.render(
            [
                auto_release.ChangeEntry("feat", "亮点一"),
                auto_release.ChangeEntry("feat", "亮点二"),
                auto_release.ChangeEntry("feat", "亮点三"),
                auto_release.ChangeEntry("fix", "修复一"),
            ]
        )
        self.assertEqual(docs_sync.extract_summary(notes), "亮点一；亮点二")


if __name__ == "__main__":
    unittest.main()
