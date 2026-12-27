"""离线契约测试：正式签名工作流缺失 Secrets 必须显式失败且无法上传正式包。

只读取工作流文本并执行其中的签名步骤脚本，不联网、不读取真实签名材料。
"""

import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parent.parent
SIGNING = REPO / ".github" / "workflows" / "android-signing.yml"
CI = REPO / ".github" / "workflows" / "ci.yml"
SECRET_NAMES = (
    "LEGADO_ANDROID_KEYSTORE_BASE64",
    "LEGADO_ANDROID_STORE_PASSWORD",
    "LEGADO_ANDROID_KEY_ALIAS",
    "LEGADO_ANDROID_KEY_PASSWORD",
)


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


class SigningWorkflowContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.signing_text = SIGNING.read_text(encoding="utf-8")
        cls.ci_text = CI.read_text(encoding="utf-8")
        cls.sign_script = step_run(cls.signing_text, "使用发布证书重签 APK")

    def run_sign(self, env_values, secrets):
        """在合成的 GITHUB_OUTPUT 环境中执行签名步骤脚本。"""
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        output = root / "github_output"
        output.write_text("", encoding="utf-8")
        env = {key: value for key, value in os.environ.items()
               if key not in SECRET_NAMES and key not in {"GITHUB_OUTPUT", "GITHUB_STEP_SUMMARY"}}
        env.update(env_values)
        env.update(secrets)
        env["GITHUB_OUTPUT"] = str(output)
        env["GITHUB_STEP_SUMMARY"] = str(root / "summary")
        env["RUNNER_TEMP"] = str(root)
        result = subprocess.run(
            ["bash", "-c", self.sign_script], env=env, capture_output=True, text=True, check=False,
        )
        return result, output.read_text(encoding="utf-8")

    def test_environment_is_android_signing(self):
        self.assertIn("environment: android-signing", self.signing_text)

    def test_missing_all_secrets_fails_explicitly(self):
        result, output = self.run_sign({}, {})
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("::error::android-signing 缺少签名配置", result.stdout + result.stderr)
        for name in SECRET_NAMES:
            self.assertIn(name, result.stdout + result.stderr)
        self.assertNotIn("signed=true", output)

    def test_missing_single_secret_fails_and_names_it(self):
        secrets = {name: "synthetic-value" for name in SECRET_NAMES}
        del secrets["LEGADO_ANDROID_KEY_PASSWORD"]
        result, output = self.run_sign({}, secrets)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("LEGADO_ANDROID_KEY_PASSWORD", result.stdout + result.stderr)
        self.assertNotIn("signed=true", output)

    def test_no_skip_notice_for_unconfigured_secrets(self):
        self.assertNotIn("跳过正式签名", self.signing_text)
        self.assertNotIn("未配置签名密钥", self.signing_text)

    def test_complete_secrets_produce_signed_output(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        work = root / "work"
        work.mkdir()
        (work / "aligned.apk").write_bytes(b"synthetic-apk")
        stub = root / "apksigner"
        stub.write_text(
            f"#!{sys.executable}\nimport sys\nopen(sys.argv[sys.argv.index('--out') + 1], 'wb').write(b'signed')\n",
            encoding="utf-8",
        )
        stub.chmod(0o700)
        secrets = {name: "synthetic-value" for name in SECRET_NAMES}
        secrets["LEGADO_ANDROID_KEYSTORE_BASE64"] = "c3ludGhldGlj"
        result, output = self.run_sign(
            {"PATH": f"{root}{os.pathsep}{os.environ['PATH']}", "APK_WORK_DIR": str(work)},
            secrets,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("signed=true", output)

    def test_upload_is_gated_by_signed_output(self):
        upload = self.signing_text.split("- name: 上传正式签名附件", 1)[1]
        self.assertIn("if: steps.sign.outputs.signed == 'true'", upload)

    def test_only_main_and_non_pr_callers(self):
        self.assertIn("github.ref == 'refs/heads/main'", self.ci_text)
        selector = self.ci_text.split("select-targets:", 1)[1].split("analyze-test:", 1)[0]
        self.assertIn("if: ${{ github.event_name == 'push' || github.event_name == 'workflow_dispatch' }}", selector)
        self.assertNotIn("github.ref == 'refs/heads/main' && (github.event_name", selector)
        self.assertIn("uses: ./.github/workflows/android-signing.yml", self.ci_text)
        caller = self.ci_text.split("sign-android:", 1)[1].split("build-windows:", 1)[0]
        self.assertNotIn("pull_request", caller)
        self.assertIn("needs.analyze-test.result == 'success'", caller)
        self.assertIn("needs.build-android-test-artifact.result == 'success'", caller)

    def test_legacy_fingerprint_check_preserved(self):
        self.assertIn("b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1", self.signing_text)
        self.assertIn("scripts/compare_android_signers.py", self.signing_text)


if __name__ == "__main__":
    unittest.main()
