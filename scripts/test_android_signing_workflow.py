"""离线契约测试：正式签名工作流（动态证书指纹、Secret 映射与迁移警告）。

只读取工作流文本并执行其中的步骤脚本，用 PATH 替身代替 apksigner / python3 / zipalign，
不联网、不读取真实签名材料、不调用真实 apksigner，也不访问 GitHub。
"""

import collections
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parent.parent
SIGNING = REPO / ".github" / "workflows" / "android-signing.yml"
CI = REPO / ".github" / "workflows" / "ci.yml"
RELEASE_AUTO = REPO / ".github" / "workflows" / "release-auto.yml"
SECRET_NAMES = (
    "LEGADO_ANDROID_KEYSTORE_BASE64",
    "LEGADO_ANDROID_STORE_PASSWORD",
    "LEGADO_ANDROID_KEY_ALIAS",
    "LEGADO_ANDROID_KEY_PASSWORD",
)
CONFIG_NAMES = (
    "EXPECTED_SIGNER_SHA256",
    "LEGADO_ANDROID_CERT_SHA256",
    "MIGRATION_FROM",
    "APK_WORK_DIR",
    "RUNNER_TEMP",
)
GH_FILE_NAMES = ("GITHUB_OUTPUT", "GITHUB_STEP_SUMMARY", "GITHUB_ENV")
LEGACY_DEBUG_SHA256 = "b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1"
VALID_SIGNER_SHA256 = "ab" * 32
MIGRATION_OUTPUT = "首次正式签名迁移：旧试用版无法直接覆盖更新。"
MATCH_OUTPUT = "签名匹配：新旧 APK 的 1 个 signer 证书 SHA-256 一致。覆盖安装仍需设备验证。"
STEP_SIGN = "使用发布证书重签 APK"
STEP_VERIFY = "校验正式签名与旧版兼容性"
STEP_UPLOAD = "上传正式签名附件"

APKSIGNER_STUB = """
out=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
printf 'signed' > "$out"
exit "${STUB_APKSIGNER_STATUS:-0}"
"""

PYTHON3_STUB = """
script="$1"
shift
case "$script" in
  *compare_android_signers.py)
    if [[ -n "${STUB_ARGV_LOG:-}" ]]; then printf '%s\\n' "$@" > "$STUB_ARGV_LOG"; fi
    printf '%s\\n' "${STUB_COMPARE_OUTPUT:-}"
    exit "${STUB_COMPARE_STATUS:-0}"
    ;;
  *check_android_artifact.py)
    if [[ -n "${STUB_CHECK_ARGV_LOG:-}" ]]; then printf '%s\\n' "$@" > "$STUB_CHECK_ARGV_LOG"; fi
    exit "${STUB_CHECK_STATUS:-0}"
    ;;
esac
printf 'python3 替身收到未预期脚本：%s\\n' "$script" >&2
exit 97
"""

RunResult = collections.namedtuple("RunResult", "result output env summary")
VerifyRun = collections.namedtuple("VerifyRun", "run compare_argv check_argv")


def step_run(text, name):
    """从工作流文本中取出指定步骤的 run 脚本（去公共缩进）。"""
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if line.strip() == f"- name: {name}":
            break
    else:
        raise AssertionError(f"未找到步骤：{name}")
    block = []
    indent = None
    for line in lines[index + 1:]:
        if line.strip() and not line.lstrip().startswith("#") and \
                len(line) - len(line.lstrip()) <= len(lines[index]) - len(lines[index].lstrip()) + 2 \
                and line.lstrip().startswith("- "):
            break
        stripped = line.lstrip()
        if indent is None:
            if stripped.startswith("run:"):
                indent = len(line) - len(stripped)
                continue
            continue
        if stripped and len(line) - len(stripped) <= indent:
            break
        block.append(line[indent + 2:] if line.strip() else "")
    if not block:
        raise AssertionError(f"步骤没有 run 脚本：{name}")
    return textwrap.dedent("\n".join(block))


def write_bash_stub(directory, name, body):
    """写一个 bash 替身可执行文件并返回其路径（显式 LF，避免 Windows CRLF 破坏 shebang）。"""
    path = directory / name
    path.write_text("#!/usr/bin/env bash\n" + textwrap.dedent(body).lstrip("\n"),
                    encoding="utf-8", newline="\n")
    path.chmod(0o700)
    return path


GIT_BASH_CANDIDATES = (
    "C:/Program Files/Git/bin/bash.exe",
    "C:/Program Files/Git/usr/bin/bash.exe",
    "C:/Program Files (x86)/Git/bin/bash.exe",
    "C:/Program Files (x86)/Git/usr/bin/bash.exe",
)


def shell_path(path):
    """Windows 路径转正斜杠，便于 Git Bash 使用；非 Windows 保持原样。"""
    return str(path).replace("\\", "/") if os.name == "nt" else str(path)


def find_bash():
    """返回可用的 bash 可执行文件；Windows 下优先 Git Bash（可用 LEGADO_TEST_BASH 覆盖）。"""
    override = os.environ.get("LEGADO_TEST_BASH")
    if override:
        return override
    if os.name != "nt":
        return "bash"
    for candidate in GIT_BASH_CANDIDATES:
        if os.path.isfile(candidate):
            return candidate
    return "bash"


def git_tool_dirs():
    """Windows 下 Git Bash 的工具目录（base64 / mktemp / tr 等）；非 Windows 或非 Git Bash 返回空列表。"""
    if os.name != "nt":
        return []
    bash_path = Path(find_bash().replace("\\", "/"))
    if bash_path.name.lower() != "bash.exe":
        return []
    root = bash_path.parent.parent if bash_path.parent.name.lower() == "bin" else bash_path.parent
    if root.name.lower() == "usr":
        root = root.parent
    dirs = []
    for candidate in (root / "bin", root / "usr" / "bin", root / "mingw64" / "bin"):
        if candidate.is_dir():
            text = shell_path(candidate)
            if text not in dirs:
                dirs.append(text)
    return dirs


def test_path_value(bin_dir=None):
    """组合子进程 PATH：优先测试替身目录，其次 Git Bash 工具目录，最后保留原 PATH。"""
    parts = []
    if bin_dir is not None:
        parts.append(shell_path(bin_dir))
    parts.extend(git_tool_dirs())
    base = os.environ.get("PATH") or os.environ.get("Path") or ""
    if base:
        parts.append(base)
    return os.pathsep.join(parts)


class SigningWorkflowContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.signing_text = SIGNING.read_text(encoding="utf-8")
        cls.ci_text = CI.read_text(encoding="utf-8")
        cls.sign_script = step_run(cls.signing_text, STEP_SIGN)
        cls.verify_script = step_run(cls.signing_text, STEP_VERIFY)

    # ---- 执行辅助 ----

    def _run(self, script, env_values, prepare=None):
        """在与 GitHub Actions bash shell 相近的 -e -o pipefail 下执行步骤脚本。"""
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        output = root / "github_output"
        output.write_text("", encoding="utf-8", newline="\n")
        env_file = root / "github_env"
        env_file.write_text("", encoding="utf-8", newline="\n")
        summary = root / "summary"
        summary.write_text("", encoding="utf-8", newline="\n")
        env = {key: value for key, value in os.environ.items()
               if not key.startswith("STUB_")
               and key not in SECRET_NAMES
               and key not in CONFIG_NAMES
               and key not in GH_FILE_NAMES}
        if prepare is not None:
            env.update(prepare(root))
        env.update(env_values)
        env["GITHUB_OUTPUT"] = shell_path(output)
        env["GITHUB_STEP_SUMMARY"] = shell_path(summary)
        env["GITHUB_ENV"] = shell_path(env_file)
        env.setdefault("RUNNER_TEMP", shell_path(root))
        result = subprocess.run(
            [find_bash(), "-e", "-o", "pipefail", "-c", script],
            env=env, capture_output=True, encoding="utf-8", errors="replace", check=False,
        )
        return RunResult(
            result,
            output.read_text(encoding="utf-8"),
            env_file.read_text(encoding="utf-8"),
            summary.read_text(encoding="utf-8"),
        )

    def run_sign(self, env_values=None, secrets=None, prepare=None):
        """在合成的 GitHub 环境中执行签名步骤脚本。"""
        combined = dict(env_values or {})
        combined.update(secrets or {})
        return self._run(self.sign_script, combined, prepare=prepare)

    def run_verify(self, *, compare_status=0, compare_output=MATCH_OUTPUT,
                   check_status=0, migration_from="", signer=VALID_SIGNER_SHA256):
        """用替身 python3 / zipalign 执行兼容性校验步骤脚本。"""
        logs = {}

        def prepare(root):
            work = root / "work"
            work.mkdir()
            (work / "signed.apk").write_bytes(b"synthetic-signed-apk")
            bin_dir = root / "bin"
            bin_dir.mkdir()
            write_bash_stub(bin_dir, "zipalign", "exit 0\n")
            write_bash_stub(bin_dir, "python3", PYTHON3_STUB)
            logs["compare"] = root / "compare_argv"
            logs["check"] = root / "check_argv"
            return {
                "PATH": test_path_value(bin_dir),
                "APK_WORK_DIR": shell_path(work),
                "STUB_COMPARE_STATUS": str(compare_status),
                "STUB_COMPARE_OUTPUT": compare_output,
                "STUB_CHECK_STATUS": str(check_status),
                "STUB_ARGV_LOG": shell_path(logs["compare"]),
                "STUB_CHECK_ARGV_LOG": shell_path(logs["check"]),
            }

        run = self._run(
            self.verify_script,
            {"EXPECTED_SIGNER_SHA256": signer, "MIGRATION_FROM": migration_from},
            prepare=prepare,
        )
        compare_argv = logs["compare"].read_text(encoding="utf-8") if logs["compare"].exists() else ""
        check_argv = logs["check"].read_text(encoding="utf-8") if logs["check"].exists() else ""
        return VerifyRun(run, compare_argv, check_argv)

    def prepare_signing_work(self, root):
        """准备可成功重签的最小工作目录与 apksigner 替身。"""
        work = root / "work"
        work.mkdir()
        (work / "aligned.apk").write_bytes(b"synthetic-apk")
        bin_dir = root / "bin"
        bin_dir.mkdir()
        write_bash_stub(bin_dir, "apksigner", APKSIGNER_STUB)
        return {
            "PATH": test_path_value(bin_dir),
            "APK_WORK_DIR": shell_path(work),
        }

    def signed_secrets(self):
        secrets = {name: "synthetic-value" for name in SECRET_NAMES}
        secrets["LEGADO_ANDROID_KEYSTORE_BASE64"] = "c3ludGhldGlj"
        return secrets

    # ---- 既有有效断言（保留） ----

    def test_environment_is_android_signing(self):
        self.assertIn("environment: android-signing", self.signing_text)

    def test_missing_all_secrets_fails_explicitly(self):
        run = self.run_sign({}, {})
        combined = run.result.stdout + run.result.stderr
        self.assertNotEqual(run.result.returncode, 0, combined)
        self.assertIn("::error::android-signing 缺少签名配置", combined)
        for name in SECRET_NAMES:
            self.assertIn(name, combined)
        self.assertNotIn("signed=true", run.output)

    def test_missing_single_secret_fails_and_names_it(self):
        secrets = {name: "synthetic-value" for name in SECRET_NAMES}
        del secrets["LEGADO_ANDROID_KEY_PASSWORD"]
        run = self.run_sign({}, secrets)
        self.assertNotEqual(run.result.returncode, 0)
        self.assertIn("LEGADO_ANDROID_KEY_PASSWORD", run.result.stdout + run.result.stderr)
        self.assertNotIn("signed=true", run.output)

    def test_no_skip_notice_for_unconfigured_secrets(self):
        self.assertNotIn("跳过正式签名", self.signing_text)
        self.assertNotIn("未配置签名密钥", self.signing_text)

    def test_complete_secrets_produce_signed_output(self):
        run = self.run_sign(
            {"EXPECTED_SIGNER_SHA256": VALID_SIGNER_SHA256},
            self.signed_secrets(),
            prepare=self.prepare_signing_work,
        )
        combined = run.result.stdout + run.result.stderr
        self.assertEqual(run.result.returncode, 0, combined)
        self.assertIn("signed=true", run.output)

    def test_upload_is_gated_by_signed_output(self):
        upload = self.signing_text.split(f"- name: {STEP_UPLOAD}", 1)[1]
        self.assertIn("if: steps.sign.outputs.signed == 'true'", upload)

    def test_only_main_and_non_pr_callers(self):
        self.assertIn("github.ref == 'refs/heads/main'", self.ci_text)
        selector = self.ci_text.split("select-targets:", 1)[1].split("build-android-test-artifact:", 1)[0]
        self.assertIn("if: ${{ github.event_name == 'push' || github.event_name == 'workflow_dispatch' }}", selector)
        self.assertNotIn("github.ref == 'refs/heads/main' && (github.event_name", selector)
        self.assertIn("uses: ./.github/workflows/android-signing.yml", self.ci_text)
        caller = self.ci_text.split("sign-android:", 1)[1].split("build-windows-release:", 1)[0]
        self.assertNotIn("pull_request", caller)
        self.assertNotIn("analyze-test", caller)
        self.assertNotIn("test-shards", caller)
        self.assertIn("needs.build-android-test-artifact.result == 'success'", caller)

    # ---- 动态指纹与 Secret 声明（替换旧调试指纹硬断言） ----

    def test_ci_maps_all_signing_secrets(self):
        caller = self.ci_text.split("sign-android:", 1)[1].split("build-windows-release:", 1)[0]
        for name in SECRET_NAMES:
            self.assertIn(f"{name}: ${{{{ secrets.{name} }}}}", caller)

    def test_workflow_declares_required_secrets(self):
        declared = self.signing_text.split("    secrets:", 1)[1].split("permissions:", 1)[0]
        for name in SECRET_NAMES:
            self.assertRegex(declared, rf"{re.escape(name)}:\s*\n\s+required: true")

    def test_signing_uses_dynamic_cert_fingerprint(self):
        self.assertIn("vars.LEGADO_ANDROID_CERT_SHA256", self.signing_text)
        self.assertIn("EXPECTED_SIGNER_SHA256", self.sign_script)
        self.assertIn('>> "$GITHUB_ENV"', self.sign_script)
        # 旧调试指纹只允许出现在签名步骤的拒绝逻辑中，不得在校验步骤硬编码
        self.assertIn("legacy_debug_sha256", self.sign_script)
        self.assertIn(LEGACY_DEBUG_SHA256, self.sign_script)
        self.assertNotIn(LEGACY_DEBUG_SHA256, self.verify_script)
        self.assertIn("--expected-signer-sha256", self.verify_script)
        self.assertIn('"$EXPECTED_SIGNER_SHA256"', self.verify_script)

    def test_migration_hook_references_vars(self):
        self.assertIn("vars.LEGADO_ANDROID_MIGRATION_FROM", self.signing_text)
        self.assertIn("MIGRATION_FROM", self.verify_script)
        self.assertIn("--allow-debug-migration-from=$MIGRATION_FROM", self.verify_script)
        self.assertIn("3:*首次正式签名迁移：*", self.verify_script)
        self.assertIn("首次正式签名迁移：", self.verify_script)
        self.assertIn("GITHUB_STEP_SUMMARY", self.verify_script)
        self.assertIn("scripts/compare_android_signers.py", self.verify_script)

    # ---- 签名步骤：指纹配置行为 ----

    def test_missing_cert_variable_fails(self):
        for env_values in ({}, {"EXPECTED_SIGNER_SHA256": ""}):
            with self.subTest(env_values=env_values):
                run = self.run_sign(env_values, self.signed_secrets())
                combined = run.result.stdout + run.result.stderr
                self.assertNotEqual(run.result.returncode, 0, combined)
                self.assertIn("::error::", combined)
                self.assertIn("LEGADO_ANDROID_CERT_SHA256", combined)
                self.assertNotIn("signed=true", run.output)

    def test_invalid_cert_variable_fails(self):
        invalid_values = (
            "zz" * 32,
            VALID_SIGNER_SHA256[:-1],
            VALID_SIGNER_SHA256 + "0",
        )
        for value in invalid_values:
            with self.subTest(value=value[:8]):
                run = self.run_sign(
                    {"EXPECTED_SIGNER_SHA256": value}, self.signed_secrets()
                )
                combined = run.result.stdout + run.result.stderr
                self.assertNotEqual(run.result.returncode, 0, combined)
                self.assertIn("::error::", combined)
                self.assertIn("格式无效", combined)
                self.assertNotIn("signed=true", run.output)

    def test_legacy_debug_fingerprint_rejected(self):
        legacy = ":".join(
            LEGACY_DEBUG_SHA256[i:i + 2] for i in range(0, 64, 2)
        ).upper()
        run = self.run_sign(
            {"EXPECTED_SIGNER_SHA256": legacy}, self.signed_secrets(),
            prepare=self.prepare_signing_work,
        )
        combined = run.result.stdout + run.result.stderr
        self.assertNotEqual(run.result.returncode, 0, combined)
        self.assertIn("旧调试证书指纹", combined)
        self.assertNotIn("signed=true", run.output)

    def test_cert_fingerprint_normalized_to_github_env(self):
        spaced = ":".join(
            VALID_SIGNER_SHA256[i:i + 2] for i in range(0, 64, 2)
        ).upper()
        run = self.run_sign(
            {"EXPECTED_SIGNER_SHA256": spaced},
            self.signed_secrets(),
            prepare=self.prepare_signing_work,
        )
        self.assertEqual(run.result.returncode, 0, run.result.stdout + run.result.stderr)
        self.assertIn(f"EXPECTED_SIGNER_SHA256={VALID_SIGNER_SHA256}", run.env)
        self.assertNotIn(spaced, run.env)

    # ---- 兼容性校验步骤：迁移警告、失败与参数 ----

    def test_matching_signers_passes(self):
        verify = self.run_verify(compare_status=0, compare_output=MATCH_OUTPUT)
        self.assertEqual(verify.run.result.returncode, 0,
                         verify.run.result.stdout + verify.run.result.stderr)
        self.assertIn("签名匹配：", verify.run.result.stdout)
        self.assertIn("签名证书匹配", verify.run.summary)

    def test_migration_warning_allowed(self):
        verify = self.run_verify(
            compare_status=3,
            compare_output=MIGRATION_OUTPUT,
            migration_from="preview-db15d36",
        )
        self.assertEqual(verify.run.result.returncode, 0,
                         verify.run.result.stdout + verify.run.result.stderr)
        self.assertIn("::warning::首次正式签名迁移：", verify.run.result.stdout)
        for keyword in ("首次正式签名迁移", "备份", "卸载", "手动安装", "preview-db15d36"):
            self.assertIn(keyword, verify.run.summary)

    def test_unexpected_compare_status_fails(self):
        cases = (
            (3, "旧试用版无法直接覆盖更新。", "缺少迁移标识"),
            (1, "不兼容：新旧 APK 签名证书 SHA-256 集合不同。", "签名不兼容"),
            (2, "不可验证：旧 APK 下载失败（OSError）", "无法确认"),
            (7, "unexpected", "意外结果"),
        )
        for status, output, expected in cases:
            with self.subTest(status=status):
                verify = self.run_verify(compare_status=status, compare_output=output)
                combined = verify.run.result.stdout + verify.run.result.stderr
                self.assertNotEqual(verify.run.result.returncode, 0, combined)
                self.assertIn("::error::", combined)
                self.assertIn(expected, combined)
                self.assertNotIn("::warning::首次正式签名迁移：", verify.run.result.stdout)

    def test_migration_flag_passed_only_when_set(self):
        verify = self.run_verify(
            compare_status=3,
            compare_output=MIGRATION_OUTPUT,
            migration_from="preview-db15d36",
        )
        self.assertEqual(verify.run.result.returncode, 0,
                         verify.run.result.stdout + verify.run.result.stderr)
        self.assertIn("--allow-debug-migration-from=preview-db15d36", verify.compare_argv)

        verify_empty = self.run_verify(compare_status=0, compare_output=MATCH_OUTPUT)
        self.assertEqual(verify_empty.run.result.returncode, 0,
                         verify_empty.run.result.stdout + verify_empty.run.result.stderr)
        self.assertNotIn("--allow-debug-migration-from", verify_empty.compare_argv)
        self.assertIn("--manifest", verify_empty.compare_argv)

    def test_artifact_check_uses_expected_signer_and_blocks_upload(self):
        verify = self.run_verify(check_status=1)
        combined = verify.run.result.stdout + verify.run.result.stderr
        self.assertNotEqual(verify.run.result.returncode, 0, combined)
        self.assertIn("--expected-signer-sha256", verify.check_argv)
        self.assertIn(VALID_SIGNER_SHA256, verify.check_argv)
        # 校验失败后比较步骤不会再执行，后续上传步骤也不满足签名门控
        self.assertEqual(verify.compare_argv, "")
        self.assertNotIn("signed=true", verify.run.output)
        upload = self.signing_text.split(f"- name: {STEP_UPLOAD}", 1)[1]
        self.assertIn("if: steps.sign.outputs.signed == 'true'", upload)

    def test_failure_paths_never_upload(self):
        verify_block = self.signing_text.split(f"- name: {STEP_VERIFY}", 1)[1] \
            .split(f"- name: {STEP_UPLOAD}", 1)[0]
        upload = self.signing_text.split(f"- name: {STEP_UPLOAD}", 1)[1]
        self.assertIn("if: steps.sign.outputs.signed == 'true'", verify_block)
        self.assertIn("if: steps.sign.outputs.signed == 'true'", upload)
        # signed=true 只能写在 apksigner 重签之后
        self.assertLess(self.sign_script.index("apksigner sign"),
                        self.sign_script.index("signed=true"))

        secrets = self.signed_secrets()
        failure_envs = (
            {},
            {"EXPECTED_SIGNER_SHA256": "zz" * 32},
            {"EXPECTED_SIGNER_SHA256": LEGACY_DEBUG_SHA256},
        )
        for env_values in failure_envs:
            with self.subTest(env_values=env_values.get("EXPECTED_SIGNER_SHA256")):
                run = self.run_sign(env_values, secrets)
                self.assertNotEqual(run.result.returncode, 0)
                self.assertNotIn("signed=true", run.output)

        # apksigner 失败同样不写 signed=true
        def prepare_failing_apksigner(root):
            env = self.prepare_signing_work(root)
            env["STUB_APKSIGNER_STATUS"] = "1"
            return env

        failing = self.run_sign(
            {"EXPECTED_SIGNER_SHA256": VALID_SIGNER_SHA256},
            secrets,
            prepare=prepare_failing_apksigner,
        )
        self.assertNotEqual(failing.result.returncode, 0)
        self.assertIn("::error::apksigner 重签 APK 失败。", failing.result.stdout + failing.result.stderr)
        self.assertNotIn("signed=true", failing.output)

    # ---- CI 构建加速契约：构建摘要 needs/占位符与预装 Python 版本 ----

    def _job_blocks(self):
        """按两空格缩进的顶层 job 键切分 ci.yml 的 jobs 段。"""
        jobs = self.ci_text.split("\njobs:\n", 1)[1]
        matches = list(re.finditer(r"(?m)^  ([a-z0-9-]+):\n", jobs))
        blocks = {}
        for index, match in enumerate(matches):
            end = matches[index + 1].start() if index + 1 < len(matches) else len(jobs)
            blocks[match.group(1)] = jobs[match.start():end]
        return blocks

    def test_build_summary_needs_and_failure_placeholders(self):
        blocks = self._job_blocks()
        for removed in ("test-shards", "analyze-test", "pr-targets", "merge-checksums"):
            self.assertNotIn(removed, blocks)
        summary = blocks["build-summary"]
        needs = summary.split("needs:", 1)[1].split("if:", 1)[0]
        expected_needs = (
            "select-targets",
            "build-android-test-artifact",
            "sign-android",
            "build-windows-release",
            "build-linux-release",
            "build-macos-release",
            "build-ios-release",
        )
        self.assertEqual(
            re.findall(r"(?m)^      - ([a-z0-9-]+)$", needs),
            list(expected_needs),
        )
        self.assertIn("timeout-minutes: 15", summary)
        self.assertIn("if: ${{ !cancelled() }}", summary)
        template = re.search(r"format\('失败项汇总([^']*)'", summary)
        self.assertIsNotNone(template)
        placeholders = re.findall(r"\{\d+\}", template.group(1))
        arguments = re.findall(
            r"\(needs\.[a-z0-9-]+\.result == 'failure' \|\| needs\.[a-z0-9-]+\.result == 'abandoned'\) && '[^']*' \|\| ''",
            summary,
        )
        self.assertEqual(len(placeholders), 8)
        # 第 8 项为合并后的发行校验和阶段保留槽；job 级 name 不能读取 steps 上下文，只列 7 个 needs 失败项。
        self.assertEqual(len(arguments), 7)
        self.assertIn("contains(needs.*.result, 'abandoned')", summary)
        self.assertNotIn("needs.merge-checksums", self.ci_text)
        for removed in ("test-shards", "analyze-test", "pr-targets", "E_DEBUG_"):
            self.assertNotIn(removed, summary)

    def test_flutter_test_shards_removed(self):
        # 2027-01-02 用户要求：Flutter 测试代码已删除，不再运行 flutter test（原 test-shards job 已移除）。
        blocks = self._job_blocks()
        self.assertNotIn("test-shards", blocks)
        self.assertNotIn("analyze-test", blocks)
        self.assertNotIn("- run: flutter test", self.ci_text)
        self.assertNotIn("--total-shards", self.ci_text)
        self.assertNotIn("--shard-index", self.ci_text)
        self.assertNotIn("flutter test", self.ci_text)
        self.assertNotIn("flutter analyze", self.ci_text)
        summary = blocks["build-summary"]
        needs = summary.split("needs:", 1)[1].split("if:", 1)[0]
        self.assertNotIn("- test-shards", needs)
        self.assertNotIn("test-shards", summary)
        self.assertNotIn("R_TEST_SHARDS", summary)
        self.assertNotIn("Flutter 单元测试", summary)

    def test_ci_python_version_uses_preinstalled_312(self):
        self.assertNotIn("python-version: '3.10'", self.ci_text)
        for version in re.findall(r"python-version: '([^']*)'", self.ci_text):
            self.assertEqual(version, "3.12")

    def test_windows_parallel_compile_flags(self):
        cmake = (REPO / "apps" / "reader" / "windows" / "CMakeLists.txt").read_text(
            encoding="utf-8"
        )
        parallel = "add_compile_options(/MP)"
        self.assertIn(parallel, cmake)
        self.assertLess(cmake.index("project("), cmake.index(parallel))
        self.assertLess(
            cmake.index(parallel),
            cmake.index("include(flutter/generated_plugins.cmake)"),
        )
        self.assertIn("CMAKE_BUILD_PARALLEL_LEVEL", self.ci_text)
        blocks = self._job_blocks()
        self.assertIn("build-windows-release", blocks)
        self.assertIn(
            "scripts/build.ps1 -Platform windows -Mode release",
            blocks["build-windows-release"],
        )

    def test_sign_android_gated_by_android_test_artifact(self):
        caller = self.ci_text.split("sign-android:", 1)[1].split("build-windows-release:", 1)[0]
        self.assertIn("needs: [build-android-test-artifact]", caller)
        self.assertIn("needs.build-android-test-artifact.result == 'success'", caller)
        self.assertNotIn("analyze-test", caller)
        self.assertNotIn("test-shards", caller)
        self.assertNotIn("pull_request", caller)
        summary = self._job_blocks()["build-summary"]
        android_sign_env = summary.split("E_ANDROID_SIGN:", 1)[1].splitlines()[0]
        self.assertIn("needs.build-android-test-artifact.result == 'success'", android_sign_env)
        self.assertIn("github.repository == 'Mr-cjf/legado-cross'", android_sign_env)
        self.assertNotIn("needs.analyze-test", android_sign_env)
        self.assertNotIn("needs.test-shards", android_sign_env)
        self.assertIn(
            "(needs.sign-android.result == 'success') != (github.repository == 'Mr-cjf/legado-cross' "
            "&& needs.select-targets.outputs.android == 'true' "
            "&& needs.build-android-test-artifact.result == 'success')",
            summary,
        )

    def test_cache_keys_and_macos_intermediates(self):
        blocks = self._job_blocks()
        self.assertIn("timeout-minutes: 5", blocks["select-targets"])
        release = blocks["build-macos-release"]
        self.assertNotIn("缓存 macOS 编译中间产物", release)
        self.assertNotIn("xcode-macos-", release)
        self.assertNotIn("Intermediates.noindex", release)
        self.assertNotIn("ci_restore_mtime", release)
        # main 新增 ci_restore_mtime.py（Windows 增量缓存使用）；本分支 macOS 仍不使用它。
        self.assertTrue((REPO / "scripts" / "ci_restore_mtime.py").is_file())
        for name in ("build-macos-release", "build-ios-release"):
            block = blocks[name]
            self.assertNotIn("缓存 Swift Package Manager 依赖", block, name)
            self.assertNotIn("org.swift.swiftpm", block, name)

    def test_macos_release_is_unsigned_only_and_notarized_in_release_auto(self):
        """macOS 签名/公证已迁到 release-auto.yml：自动构建只出 unsigned 产物。"""
        blocks = self._job_blocks()
        release = blocks["build-macos-release"]
        for keyword in (
            "codesign",
            "notarytool",
            "stapler",
            "spctl",
            "签名与公证",
            "id: sign",
            "outputs:",
        ):
            self.assertNotIn(keyword, release)
        self.assertIn(
            "name: legado-cross-macos-${{ steps.package.outputs.version }}-"
            "${{ github.sha }}-unsigned",
            release,
        )
        self.assertIn("python3 scripts/package_macos.py --release-dir", release)
        self.assertNotIn("needs.build-macos-release.outputs.unsigned", self.ci_text)
        merge = blocks["build-summary"]
        self.assertIn(
            "name: legado-cross-macos-${{ steps.meta.outputs.version }}-"
            "${{ github.sha }}-unsigned",
            merge,
        )
        release_auto = RELEASE_AUTO.read_text(encoding="utf-8")
        self.assertIn("notarize-macos:", release_auto)
        self.assertIn("needs: [notarize-macos]", release_auto)
        self.assertIn("--extra-run-id", release_auto)
        for keyword in (
            "codesign --force --deep --options runtime --timestamp",
            "xcrun notarytool submit",
            "--wait --timeout 30m",
            "xcrun stapler staple",
            "xcrun stapler validate",
            "spctl --assess --type execute",
            "codesign --verify --deep --strict",
        ):
            self.assertIn(keyword, release_auto)

    def test_ios_release_contract(self):
        blocks = self._job_blocks()
        self.assertIn("build-ios-release", blocks)
        self.assertNotIn("pr-targets", blocks)
        self.assertLess(
            self.ci_text.index("  build-macos-release:\n"),
            self.ci_text.index("  build-ios-release:\n"),
        )
        self.assertLess(
            self.ci_text.index("  build-ios-release:\n"),
            self.ci_text.index("  build-summary:\n"),
        )
        release = blocks["build-ios-release"]
        self.assertIn(
            "python3 scripts/package_ios.py --app-dir apps/reader/build/ios/iphoneos/Runner.app --output build/ios-artifact --unsigned",
            release,
        )
        self.assertIn(
            'python3 scripts/package_ios.py --ipa "$ipa_path" --output build/ios-artifact',
            release,
        )
        self.assertNotIn("python-version: '3.10'", release)
        selector = self.ci_text.split("select-targets:", 1)[1].split("build-android-test-artifact:", 1)[0]
        self.assertIn("ios: ${{ steps.push.outputs.ios || steps.manual.outputs.ios }}", selector)
        self.assertIn("ios=true", selector)
        summary = blocks["build-summary"]
        self.assertIn("needs.build-ios-release.result", summary)
        self.assertIn("E_IOS_RELEASE", summary)
        self.assertIn("row 'iOS 安装包' \"$R_IOS_RELEASE\" \"${E_IOS_RELEASE:-false}\"", summary)
        self.assertIn("build-ios-release", summary)
        self.assertIn("needs.build-ios-release.result != 'failure'", summary)
        self.assertIn("build-ios-release", summary.split("needs:", 1)[1].split("if:", 1)[0])

    # ---- 按平台路径选端与单平台发版契约 ----

    def test_platform_selective_release_contract(self):
        selector = self.ci_text.split("select-targets:", 1)[1].split("build-android-test-artifact:", 1)[0]
        # push 选端直接消费脚本输出，不再内联覆写强制五端全选。
        self.assertIn(
            'python3 scripts/ci_changed_targets.py "$BEFORE" "$AFTER" >> "$GITHUB_OUTPUT"',
            selector,
        )
        self.assertNotIn("push_targets.txt", selector)
        self.assertNotIn("any(", selector)
        self.assertNotIn("ios_changed", selector)
        for name in ("android", "windows", "linux", "macos", "ios"):
            self.assertIn(
                f"{name}: ${{{{ steps.push.outputs.{name} || steps.manual.outputs.{name} }}}}",
                selector,
            )
        summary = self._job_blocks()["build-summary"]
        # 汇总表按 select-targets 的逐端结果判定，未选中平台显示“已按条件跳过”。
        for name in (
            "E_ANDROID_TEST",
            "E_WINDOWS_RELEASE",
            "E_LINUX_RELEASE",
            "E_MACOS_RELEASE",
            "E_IOS_RELEASE",
        ):
            self.assertIn(f'"${{{name}:-false}}"', summary)
        self.assertIn("row 'Android 正式签名' \"$R_ANDROID_SIGN\" \"$E_ANDROID_SIGN\"", summary)
        self.assertIn("row '发行校验和合并' \"$R_MERGE\" \"$E_MERGE\"", summary)
        self.assertIn("E_ANDROID_SIGN: ${{", summary)
        self.assertIn("E_MERGE: ${{", summary)
        # 合并校验和按实际成功平台动态收集 SHA256SUMS.txt，无硬编码多端清单。
        self.assertIn(
            "mapfile -t sums < <(find build/release-artifacts -mindepth 2 "
            "-maxdepth 2 -name SHA256SUMS.txt | sort)",
            summary,
        )
        for name in (
            "sign-android",
            "build-windows-release",
            "build-linux-release",
            "build-macos-release",
            "build-ios-release",
        ):
            self.assertIn(f"needs.{name}.result == 'success'", summary)

    def test_build_summary_merges_merge_checksums_with_gating(self):
        blocks = self._job_blocks()
        self.assertNotIn("merge-checksums", blocks)
        self.assertNotIn("  merge-checksums:\n", self.ci_text)
        self.assertNotIn("needs.merge-checksums", self.ci_text)
        summary = blocks["build-summary"]
        self.assertIn(
            "permissions:\n      contents: read",
            summary,
        )
        self.assertIn(
            "defaults:\n      run:\n        working-directory: .\n        shell: bash",
            summary,
        )
        chunks = re.split(r"(?m)^      - ", summary.split("    steps:\n", 1)[1])[1:]
        expected_steps = [
            "uses: actions/checkout@v4",
            "name: 读取应用版本",
            "name: 下载 Android 正式签名附件",
            "name: 下载 Windows release 附件",
            "name: 下载 Linux release 附件",
            "name: 下载 macOS release 附件",
            "name: 下载 iOS 安装包附件",
            "name: 合并并逐条校验发行校验和",
            "name: 回显合并后的 SHA256SUMS.txt",
            "name: 上传合并后的发行校验和",
            "name: 生成结果汇总表",
        ]
        self.assertEqual([chunk.splitlines()[0] for chunk in chunks], expected_steps)
        by_prefix = {chunk.splitlines()[0]: chunk for chunk in chunks}
        gate_terms = (
            "success() && !cancelled()",
            "needs.select-targets.result == 'success'",
            "needs.sign-android.result != 'failure'",
            "needs.sign-android.result != 'cancelled'",
            "needs.build-windows-release.result != 'failure'",
            "needs.build-windows-release.result != 'cancelled'",
            "needs.build-linux-release.result != 'failure'",
            "needs.build-linux-release.result != 'cancelled'",
            "needs.build-macos-release.result != 'failure'",
            "needs.build-macos-release.result != 'cancelled'",
            "needs.build-ios-release.result != 'failure'",
            "needs.build-ios-release.result != 'cancelled'",
            "(needs.sign-android.result == 'success' ||",
        )
        downloads = {
            "name: 下载 Android 正式签名附件": "sign-android",
            "name: 下载 Windows release 附件": "build-windows-release",
            "name: 下载 Linux release 附件": "build-linux-release",
            "name: 下载 macOS release 附件": "build-macos-release",
            "name: 下载 iOS 安装包附件": "build-ios-release",
        }
        for chunk in chunks[:-1]:
            key = chunk.splitlines()[0]
            for term in gate_terms:
                self.assertIn(term, chunk, key)
        for key, platform in downloads.items():
            self.assertIn(
                f") &&\n          needs.{platform}.result == 'success'\n",
                by_prefix[key],
                key,
            )
        merge = by_prefix["name: 合并并逐条校验发行校验和"]
        self.assertIn("id: merge_checksums", merge)
        self.assertIn(
            'python3 scripts/merge_checksums.py --output build/release-checksums/SHA256SUMS.txt "${sums[@]}"',
            summary,
        )
        for key in ("name: 回显合并后的 SHA256SUMS.txt", "name: 上传合并后的发行校验和"):
            self.assertIn(
                "steps.merge_checksums.outcome == 'success'",
                by_prefix[key],
                key,
            )
        upload = by_prefix["name: 上传合并后的发行校验和"]
        self.assertIn("uses: actions/upload-artifact@v4", upload)
        self.assertIn(
            "name: legado-cross-release-checksums-${{ steps.meta.outputs.version }}-${{ github.sha }}",
            upload,
        )
        self.assertIn("path: build/release-checksums/SHA256SUMS.txt", upload)
        self.assertIn("if-no-files-found: error", upload)
        summary_step = by_prefix["name: 生成结果汇总表"]
        self.assertIn("if: ${{ !cancelled() }}", summary_step)
        self.assertIn("R_MERGE: ${{ steps.merge_checksums.outcome }}", summary_step)
        self.assertIn("E_MERGE: ${{ needs.select-targets.result == 'success' &&", summary_step)
        self.assertIn(
            "M_MERGE_MISMATCH: ${{ (steps.merge_checksums.outcome == 'success') != (needs.select-targets.result == 'success' &&",
            summary_step,
        )
        self.assertIn("row '发行校验和合并' \"$R_MERGE\" \"$E_MERGE\"", summary_step)
        self.assertIn('if [[ "$M_MERGE_MISMATCH" == true ]]; then', summary_step)

    def test_xcode_compilation_cache_for_ios_and_macos(self):
        blocks = self._job_blocks()
        expectations = {
            "build-ios-release": {
                "prefix": "ios-xcode-compilation-cache-",
                "prepare": "准备 iOS Xcode 编译缓存目录",
                "cache": "缓存 iOS Xcode 编译缓存",
                "build": "构建 iOS release（无证书凭据时不签名）",
                "hash_inputs": (
                    "apps/reader/ios/Podfile.lock",
                    "apps/reader/pubspec.lock",
                    "apps/reader/ios/Runner.xcodeproj/project.pbxproj",
                ),
            },
            "build-macos-release": {
                "prefix": "macos-xcode-compilation-cache-",
                "prepare": "准备 macOS Xcode 编译缓存目录",
                "cache": "缓存 macOS Xcode 编译缓存",
                "build": "构建 macOS release",
                "hash_inputs": (
                    "apps/reader/macos/Podfile.lock",
                    "apps/reader/pubspec.lock",
                    "apps/reader/macos/Runner.xcodeproj/project.pbxproj",
                ),
            },
        }
        for job, expected in expectations.items():
            block = blocks[job]
            self.assertIn(f"- name: {expected['prepare']}", block)
            self.assertIn('run: mkdir -p "$RUNNER_TEMP/xcode-compilation-cache"', block)
            self.assertIn(f"- name: {expected['cache']}", block)
            self.assertIn("uses: actions/cache@v4", block)
            self.assertIn("path: ${{ runner.temp }}/xcode-compilation-cache", block)
            self.assertIn(
                f"key: {expected['prefix']}${{{{ runner.os }}}}-${{{{ hashFiles(",
                block,
            )
            self.assertIn("}}-${{ github.run_id }}", block)
            for pattern in expected["hash_inputs"]:
                self.assertIn(f"'{pattern}'", block)
            self.assertIn(
                f"restore-keys: |\n            {expected['prefix']}${{{{ runner.os }}}}-",
                block,
            )
            self.assertIn("FLUTTER_XCODE_COMPILATION_CACHE_ENABLE_CACHING: 'YES'", block)
            self.assertIn(
                "FLUTTER_XCODE_COMPILATION_CACHE_CAS_PATH: ${{ runner.temp }}/xcode-compilation-cache",
                block,
            )
            self.assertNotIn("\n          COMPILATION_CACHE_ENABLE_CACHING:", block)
            self.assertNotIn("\n          COMPILATION_CACHE_CAS_PATH:", block)
            self.assertIn("github.run_id", block)
            self.assertIn("回退方法", block)
            self.assertLess(
                block.index(f"- name: {expected['prepare']}"),
                block.index(f"- name: {expected['cache']}"),
            )
            self.assertLess(
                block.index(f"- name: {expected['cache']}"),
                block.index(f"- name: {expected['build']}"),
            )

    def test_summary_reports_abandoned_job_as_failure(self):
        summary = self._job_blocks()["build-summary"]
        self.assertIn("abandoned:*) label='🚫 已放弃（未获 runner）'; failed=1 ;;", summary)
        self.assertIn("abandoned:*)", summary.split("*) label='❔ 未知'; failed=1 ;;", 1)[0])
        summary_script = step_run(self.ci_text, "生成结果汇总表")
        env = {
            "R_SELECT": "success",
            "R_ANDROID_TEST": "success",
            "R_ANDROID_SIGN": "success",
            "R_WINDOWS_RELEASE": "success",
            "R_LINUX_RELEASE": "skipped",
            "R_MACOS_RELEASE": "success",
            "R_IOS_RELEASE": "abandoned",
            "R_MERGE": "success",
            "E_SELECT": "true",
            "E_ANDROID_TEST": "true",
            "E_ANDROID_SIGN": "true",
            "E_WINDOWS_RELEASE": "true",
            "E_LINUX_RELEASE": "false",
            "E_MACOS_RELEASE": "true",
            "E_IOS_RELEASE": "true",
            "E_MERGE": "true",
            "M_MERGE_MISMATCH": "false",
        }
        result = self._run(summary_script, env)
        self.assertEqual(result.result.returncode, 1, result.result.stderr)
        self.assertIn("| iOS 安装包 | 🚫 已放弃（未获 runner） |", result.summary)
        self.assertNotIn("❔ 未知", result.summary)
        self.assertIn("| 发行校验和合并 | ✅ 成功 |", result.summary)

    # ---- 构建时长压缩契约：并发、预装 Python、浅检出、Windows 增量缓存与签名超时 ----

    def test_concurrency_does_not_cancel_runs(self):
        # 本分支已删除 pull_request 触发：不再按事件取消旧 run，`cancel-in-progress` 固定为 false。
        blocks = self._job_blocks()
        header = self.ci_text.split("\njobs:\n", 1)[0]
        self.assertIn("group: ci-${{ github.event_name }}-${{ github.ref }}", header)
        self.assertIn("cancel-in-progress: false", header)
        self.assertNotIn("cancel-in-progress: ${{", header)
        self.assertNotIn("pull_request", header)
        self.assertNotIn("pull_request", self.ci_text)
        self.assertIn("sign-android", blocks)
        # 自动发版只发布 head 等于当前 main 最新提交的构建（main 保留 --require-latest-main 契约）。
        release_auto = (REPO / ".github" / "workflows" / "release-auto.yml").read_text(encoding="utf-8")
        self.assertIn("--require-latest-main", release_auto)

    def test_macos_jobs_use_preinstalled_python_and_shallow_checkout(self):
        blocks = self._job_blocks()
        for name in ("build-macos-release", "build-ios-release"):
            self.assertIn(name, blocks)
            self.assertNotIn("actions/setup-python", blocks[name], name)
            self.assertIn("python3", blocks[name], name)
        macos = blocks["build-macos-release"]
        self.assertIn("fetch-depth: 1", macos)
        self.assertNotIn("fetch-depth: 0", macos)
        self.assertNotIn("ci_restore_mtime", macos)

    def test_windows_release_caches_incremental_build_directory(self):
        windows = self._job_blocks()["build-windows-release"]
        self.assertIn("uses: actions/cache@v4", windows)
        self.assertIn("path: apps/reader/build/windows/x64", windows)
        self.assertIn("apps/reader/pubspec.lock", windows)
        self.assertIn("apps/reader/windows/**", windows)
        self.assertIn("restore-keys: |", windows)
        self.assertIn("windows-release-build-", windows)
        self.assertIn("回退方法", windows)
        self.assertIn("fetch-depth: 0", windows)
        self.assertIn(
            "python scripts/ci_restore_mtime.py --intermediates apps/reader/build/windows/x64",
            windows,
        )
        self.assertIn(
            "python scripts/ci_restore_mtime.py --intermediates apps/reader/build/windows/x64 --mark",
            windows,
        )
        for step_name in ("恢复未变更源文件的修改时间", "记录本次 Windows 构建快照"):
            step = windows.split(f"- name: {step_name}", 1)[1].split("- name:", 1)[0]
            self.assertIn("PYTHONUTF8: '1'", step, step_name)
        self.assertLess(
            windows.index("- name: 缓存 Windows 增量构建产物"),
            windows.index("- name: 恢复未变更源文件的修改时间"),
        )
        self.assertLess(
            windows.index("- name: 恢复未变更源文件的修改时间"),
            windows.index("- name: 构建 Windows release"),
        )
        self.assertLess(
            windows.index("- name: 构建 Windows release"),
            windows.index("- name: 记录本次 Windows 构建快照"),
        )

    def test_android_signing_job_has_timeout(self):
        signing_jobs = self.signing_text.split("\njobs:\n", 1)[1]
        self.assertIn("  sign-android:\n", signing_jobs)
        self.assertIn("    timeout-minutes: 20\n", signing_jobs)
        self.assertIn("    environment: android-signing\n", signing_jobs)


if __name__ == "__main__":
    unittest.main()
