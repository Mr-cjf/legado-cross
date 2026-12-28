"""check_apk.check_lock 的离线自测（不联网、不用设备/Flutter、不构建）。

覆盖：合成规范锁通过、仓库真实锁资产通过、产品约束拒绝（缺同版 sdk-minimal、
node-addon-* 原生包、dsh-* 同版不一致）、Dart schema/官方来源/SRI 结构拒绝。
运行：python -m unittest discover -s scripts/dsh/android_node -p 'test_check_apk.py' -v
"""
from __future__ import annotations

import base64
import copy
import hashlib
import importlib.util
import io
import json
import sys
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("check_apk", HERE / "check_apk.py")
assert _spec is not None and _spec.loader is not None
check_apk = importlib.util.module_from_spec(_spec)
sys.modules.setdefault("check_apk", check_apk)
_spec.loader.exec_module(check_apk)

GEN = SimpleNamespace(RELEASE_TAG="v24.24.0-0")
BASE_VERSION = "0.3.0-rc.3"
REPO_ROOT = HERE.parents[2]
REAL_LOCK = REPO_ROOT / "apps" / "reader" / "assets" / "dsh" / "android-dsh-lock.json"


def sri(label: str) -> str:
    return "sha512-" + base64.b64encode(hashlib.sha512(label.encode("utf-8")).digest()).decode("ascii")


def pkg(name: str, version: str | None = None, path: str | None = None) -> dict:
    version = version or BASE_VERSION
    unscoped = name.split("/", 1)[1] if name.startswith("@") else name
    return {
        "path": path or f"node_modules/{name}",
        "name": name,
        "version": version,
        "uri": f"https://registry.npmjs.org/{name}/-/{unscoped}-{version}.tgz",
        "integrity": sri(f"{name}@{version}"),
        "dependencies": {},
        "optionalDependencies": {},
        "peerDependencies": {},
    }


def valid_lock() -> dict:
    return {
        "schemaVersion": 1,
        "nodeVersion": "24.24.0",
        "baseline": {
            "version": BASE_VERSION,
            "integrity": sri("baseline"),
            "unpackedBytes": 10885572,
        },
        "entry": "lib/bin.js",
        "dependencies": {
            "@deepseek-ai/dsh": BASE_VERSION,
            "@deepseek-ai/dsh-http-proxy": BASE_VERSION,
            "@deepseek-ai/dsh-sdk-minimal": BASE_VERSION,
            "@deepseek-ai/dsh-web-app": BASE_VERSION,
            "@deepseek-ai/dsh-web-frontend": BASE_VERSION,
            "undici": "^7.16.0",
            "node-addon-require-builtin": "^0.1.10",
            "some-lib": "^1.0.0",
        },
        "optionalDependencies": {},
        "packages": [
            pkg("@deepseek-ai/dsh-base"),
            pkg("@deepseek-ai/dsh-http-proxy"),
            pkg("@deepseek-ai/dsh-sdk-minimal"),
            pkg("@deepseek-ai/dsh-web-app"),
            pkg("@deepseek-ai/dsh-web-frontend"),
            pkg("undici", version="7.16.0"),
            pkg("some-lib"),
        ],
    }


def run_check(doc: object, entry: str = check_apk.LOCK_ENTRY) -> tuple[list[str], list[str], list[str]]:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(entry, json.dumps(doc).encode("utf-8"))
    buf.seek(0)
    report = check_apk.Report()
    with zipfile.ZipFile(buf, "r") as zf:
        check_apk.check_lock(report, zf, set(zf.namelist()), GEN)
    fails = [m for s, _, m in report.items if s == "FAIL"]
    oks = [m for s, _, m in report.items if s == "OK"]
    infos = [m for s, _, m in report.items if s == "INFO"]
    return fails, oks, infos


def find_pkg(doc: dict, name: str) -> dict:
    return next(it for it in doc["packages"] if it["name"] == name)


class CheckLockAcceptsTests(unittest.TestCase):
    def test_synthetic_valid_lock_passes(self) -> None:
        fails, oks, _ = run_check(valid_lock())
        self.assertEqual(fails, [])
        self.assertEqual(len(oks), 1)

    def test_extra_metadata_and_nested_path_still_pass(self) -> None:
        doc = valid_lock()
        doc["note"] = "extra top-level metadata"
        find_pkg(doc, "@deepseek-ai/dsh-base")["extra"] = {"k": 1}
        nested = pkg("some-lib", path="node_modules/foo/node_modules/some-lib")
        nested["uri"] = pkg("some-lib")["uri"]
        doc["packages"].append(nested)
        fails, oks, _ = run_check(doc)
        self.assertEqual(fails, [])
        self.assertEqual(len(oks), 1)

    def test_package_count_not_hardcoded_to_baseline(self) -> None:
        doc = valid_lock()
        while len(doc["packages"]) < 84:
            doc["packages"].append(pkg(f"extra-{len(doc['packages']):02d}"))
        fails, oks, _ = run_check(doc)
        self.assertEqual(fails, [])
        self.assertEqual(len(oks), 1)
        doc["packages"].append(pkg("extra-more"))
        fails, oks, _ = run_check(doc)
        self.assertEqual(fails, [], "依赖总数不硬编码为 84，多出合法包仍应通过")

    def test_fallback_entry_location_passes(self) -> None:
        fails, oks, infos = run_check(valid_lock(), entry=check_apk.LOCK_ENTRY_FALLBACK)
        self.assertEqual(fails, [])
        self.assertEqual(len(oks), 1)
        self.assertTrue(any("非 Flutter 默认资产前缀" in m for m in infos))

    def test_real_repo_lock_asset_passes(self) -> None:
        # 直接使用仓库资产原文，不修改、不补字段：真实锁未落盘或不符合新格式时如实失败。
        self.assertTrue(REAL_LOCK.is_file(), f"缺少真实锁资产: {REAL_LOCK}")
        raw = REAL_LOCK.read_bytes()
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr(check_apk.LOCK_ENTRY, raw)
        buf.seek(0)
        report = check_apk.Report()
        with zipfile.ZipFile(buf, "r") as zf:
            check_apk.check_lock(report, zf, set(zf.namelist()), GEN)
        fails = [m for s, _, m in report.items if s == "FAIL"]
        self.assertEqual(fails, [], f"真实锁资产未通过检查（{REAL_LOCK}）")
        self.assertEqual(report.count("OK"), 1)


class CheckLockProductConstraintTests(unittest.TestCase):
    def test_missing_lock_entry_rejected(self) -> None:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("AndroidManifest.xml", b"x")
        buf.seek(0)
        report = check_apk.Report()
        with zipfile.ZipFile(buf, "r") as zf:
            check_apk.check_lock(report, zf, set(zf.namelist()), GEN)
        self.assertEqual(report.count("FAIL"), 1)
        self.assertEqual(report.count("OK"), 0)

    def test_missing_sdk_minimal_package_rejected(self) -> None:
        doc = valid_lock()
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "@deepseek-ai/dsh-sdk-minimal"]
        self.assertIn("@deepseek-ai/dsh-sdk-minimal", doc["dependencies"], "依赖声明仍在，不得误当已安装包")
        fails, _, _ = run_check(doc)
        self.assertTrue(any("缺少配置包 @deepseek-ai/dsh-sdk-minimal" in m for m in fails), fails)

    def test_missing_dsh_http_proxy_package_rejected_even_if_declared(self) -> None:
        doc = valid_lock()
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "@deepseek-ai/dsh-http-proxy"]
        self.assertIn("@deepseek-ai/dsh-http-proxy", doc["dependencies"], "依赖声明仍在，不得误当已安装包")
        fails, _, _ = run_check(doc)
        self.assertTrue(any("packages 缺少必需包 @deepseek-ai/dsh-http-proxy" in m for m in fails), fails)

    def test_missing_undici_package_rejected_even_if_declared(self) -> None:
        doc = valid_lock()
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "undici"]
        self.assertIn("undici", doc["dependencies"], "依赖声明仍在，不得误当已安装包")
        fails, _, _ = run_check(doc)
        self.assertTrue(any("packages 缺少必需包 undici" in m for m in fails), fails)

    def test_missing_web_app_package_rejected_even_if_declared(self) -> None:
        doc = valid_lock()
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "@deepseek-ai/dsh-web-app"]
        self.assertIn("@deepseek-ai/dsh-web-app", doc["dependencies"], "依赖声明仍在，不得误当已安装包")
        fails, _, _ = run_check(doc)
        self.assertTrue(any("packages 缺少必需包 @deepseek-ai/dsh-web-app" in m for m in fails), fails)

    def test_missing_web_frontend_package_rejected_even_if_declared(self) -> None:
        doc = valid_lock()
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "@deepseek-ai/dsh-web-frontend"]
        self.assertIn("@deepseek-ai/dsh-web-frontend", doc["dependencies"], "依赖声明仍在，不得误当已安装包")
        fails, _, _ = run_check(doc)
        self.assertTrue(any("packages 缺少必需包 @deepseek-ai/dsh-web-frontend" in m for m in fails), fails)

    def test_web_app_version_mismatch_rejected(self) -> None:
        doc = valid_lock()
        find_pkg(doc, "@deepseek-ai/dsh-web-app").update(
            pkg("@deepseek-ai/dsh-web-app", version="0.3.0-rc.2"))
        fails, _, _ = run_check(doc)
        self.assertTrue(any(
            "@deepseek-ai/dsh-web-app 必须以版本 0.3.0-rc.3 位于 node_modules/@deepseek-ai/dsh-web-app"
            in m for m in fails), fails)

    def test_web_frontend_wrong_path_rejected(self) -> None:
        doc = valid_lock()
        find_pkg(doc, "@deepseek-ai/dsh-web-frontend")["path"] = \
            "node_modules/foo/node_modules/@deepseek-ai/dsh-web-frontend"
        fails, _, _ = run_check(doc)
        self.assertTrue(any(
            "@deepseek-ai/dsh-web-frontend 必须以版本 0.3.0-rc.3 "
            "位于 node_modules/@deepseek-ai/dsh-web-frontend" in m for m in fails), fails)

    def test_sdk_minimal_version_mismatch_rejected(self) -> None:
        doc = valid_lock()
        entry = find_pkg(doc, "@deepseek-ai/dsh-sdk-minimal")
        entry.update(pkg("@deepseek-ai/dsh-sdk-minimal", version="0.3.0-rc.4"))
        fails, _, _ = run_check(doc)
        self.assertTrue(any("@deepseek-ai/dsh-sdk-minimal 必须以版本" in m for m in fails), fails)

    def test_sdk_minimal_wrong_path_rejected(self) -> None:
        doc = valid_lock()
        entry = find_pkg(doc, "@deepseek-ai/dsh-sdk-minimal")
        entry["path"] = "node_modules/foo/node_modules/@deepseek-ai/dsh-sdk-minimal"
        fails, _, _ = run_check(doc)
        self.assertTrue(any("@deepseek-ai/dsh-sdk-minimal 必须以版本" in m for m in fails), fails)

    def test_sdk_minimal_dependency_mismatch_rejected(self) -> None:
        doc = valid_lock()
        doc["dependencies"]["@deepseek-ai/dsh-sdk-minimal"] = "0.3.0-rc.4"
        fails, _, _ = run_check(doc)
        self.assertTrue(any("dependencies['@deepseek-ai/dsh-sdk-minimal']" in m for m in fails), fails)

    def test_node_addon_package_rejected(self) -> None:
        doc = valid_lock()
        doc["packages"].append(pkg("node-addon-builtin"))
        fails, _, _ = run_check(doc)
        self.assertTrue(any("不得包含原生包 node-addon-*" in m for m in fails), fails)

    def test_node_addon_parent_in_path_rejected(self) -> None:
        doc = valid_lock()
        nested = pkg("some-lib", path="node_modules/node-addon-foo/node_modules/some-lib")
        nested["uri"] = pkg("some-lib")["uri"]
        doc["packages"].append(nested)
        fails, _, _ = run_check(doc)
        self.assertTrue(any("path 不得包含 node-addon-* 原生包" in m for m in fails), fails)

    def test_dsh_package_version_mismatch_rejected(self) -> None:
        doc = valid_lock()
        find_pkg(doc, "@deepseek-ai/dsh-base").update(
            pkg("@deepseek-ai/dsh-base", version="0.3.0-rc.2"))
        fails, _, _ = run_check(doc)
        self.assertTrue(any("@deepseek-ai/dsh-base 版本 '0.3.0-rc.2' 必须与基线" in m for m in fails), fails)

    def test_dsh_dependency_version_mismatch_rejected(self) -> None:
        doc = valid_lock()
        doc["dependencies"]["@deepseek-ai/dsh-plugin-x"] = "^0.3.0-rc.3"
        fails, _, _ = run_check(doc)
        self.assertTrue(any("dependencies['@deepseek-ai/dsh-plugin-x']" in m for m in fails), fails)


class CheckLockPackageDependencyTablesTests(unittest.TestCase):
    def test_non_empty_tables_with_arbitrary_content_pass(self) -> None:
        doc = valid_lock()
        entry = find_pkg(doc, "@deepseek-ai/dsh-sdk-minimal")
        entry["dependencies"] = {"some-lib": "^1.0.0", "@deepseek-ai/dsh-base": "^0.0.1"}
        entry["optionalDependencies"] = {"opt-a": ">=1.2.3"}
        entry["peerDependencies"] = {"peer-x": "~2.0.0"}
        fails, oks, _ = run_check(doc)
        self.assertEqual(fails, [], "三张依赖表只查结构与键值类型，不查表内具体内容")
        self.assertEqual(len(oks), 1)

    def test_missing_dependency_table_rejected(self) -> None:
        for table in ("dependencies", "optionalDependencies", "peerDependencies"):
            with self.subTest(table=table):
                doc = valid_lock()
                del doc["packages"][0][table]
                fails, oks, _ = run_check(doc)
                self.assertEqual(oks, [])
                self.assertTrue(any(f"缺少依赖表 {table}" in m for m in fails), fails)

    def test_non_dict_dependency_table_rejected(self) -> None:
        for table in ("dependencies", "optionalDependencies", "peerDependencies"):
            for bad in (None, [], "x", 1):
                with self.subTest(table=table, bad=bad):
                    doc = valid_lock()
                    doc["packages"][0][table] = bad
                    fails, oks, _ = run_check(doc)
                    self.assertEqual(oks, [])
                    self.assertTrue(any(f"{table} 必须是对象" in m for m in fails), fails)

    def test_non_string_dependency_table_entries_rejected(self) -> None:
        for bad in ({"x": 1}, {"x": ""}, {"": "^1.0.0"}, {"x": None}, {"x": ["^1.0.0"]}):
            with self.subTest(bad=bad):
                doc = valid_lock()
                doc["packages"][1]["peerDependencies"] = bad
                fails, oks, _ = run_check(doc)
                self.assertEqual(oks, [])
                self.assertTrue(any("peerDependencies 键值必须是非空字符串" in m for m in fails), fails)


class CheckLockSchemaRejectTests(unittest.TestCase):
    def assert_rejected(self, doc: object, needle: str) -> None:
        fails, oks, _ = run_check(doc)
        self.assertEqual(oks, [])
        self.assertTrue(any(needle in m for m in fails), f"期望包含 {needle!r}，实际 {fails}")

    def test_top_level_fields(self) -> None:
        doc = valid_lock(); doc["schemaVersion"] = True
        self.assert_rejected(doc, "schemaVersion 应为 1")
        doc = valid_lock(); doc["schemaVersion"] = "1"
        self.assert_rejected(doc, "schemaVersion 应为 1")
        doc = valid_lock(); doc["nodeVersion"] = "24.24.1"
        self.assert_rejected(doc, "nodeVersion 应为 '24.24.0'")
        doc = valid_lock(); doc["entry"] = "../lib/bin.js"
        self.assert_rejected(doc, "entry 必须是安全的相对路径")
        doc = valid_lock(); doc["entry"] = "/lib/bin.js"
        self.assert_rejected(doc, "entry 必须是安全的相对路径")
        doc = valid_lock(); del doc["optionalDependencies"]
        self.assert_rejected(doc, "optionalDependencies 必须是对象")
        doc = valid_lock(); doc["optionalDependencies"] = {"x": ""}
        self.assert_rejected(doc, "optionalDependencies 条目必须为非空字符串键值")
        doc = valid_lock(); doc["dependencies"] = {}
        self.assert_rejected(doc, "dependencies 必须是非空对象")
        doc = valid_lock(); doc["packages"] = []
        self.assert_rejected(doc, "packages 必须是非空数组")

    def test_package_count_boundary(self) -> None:
        doc = valid_lock()
        while len(doc["packages"]) < 1024:
            doc["packages"].append(pkg(f"pkg-{len(doc['packages']):04d}"))
        fails, oks, _ = run_check(doc)
        self.assertEqual(fails, [])
        self.assertEqual(len(oks), 1)
        doc["packages"].append(pkg("pkg-extra"))
        self.assert_rejected(doc, "packages 条目过多（1025 > 1024）")

    def test_baseline_checks(self) -> None:
        doc = valid_lock(); doc["baseline"]["version"] = "0.3.0-rc.03"
        self.assert_rejected(doc, "baseline.version 必须是规范版本")
        doc = valid_lock(); doc["baseline"]["integrity"] = "sha512-abc=="
        self.assert_rejected(doc, "baseline.integrity 必须是规范 sha512")
        doc = valid_lock(); doc["baseline"]["unpackedBytes"] = 64 * 1024 * 1024 + 1
        self.assert_rejected(doc, "baseline.unpackedBytes 必须是")
        doc = valid_lock(); doc["baseline"]["unpackedBytes"] = True
        self.assert_rejected(doc, "baseline.unpackedBytes 必须是")
        doc = valid_lock(); del doc["baseline"]["unpackedBytes"]
        self.assert_rejected(doc, "baseline.unpackedBytes 必须是")
        doc = valid_lock(); doc["baseline"] = "0.3.0-rc.3"
        self.assert_rejected(doc, "baseline 必须是对象")

    def test_package_structure_checks(self) -> None:
        doc = valid_lock(); del doc["packages"][0]["uri"]
        self.assert_rejected(doc, "packages[0] 缺少或含非法字段: uri")
        doc = valid_lock(); doc["packages"][0] = "x"
        self.assert_rejected(doc, "packages[0] 必须是对象")
        doc = valid_lock(); doc["packages"].append(copy.deepcopy(doc["packages"][1]))
        self.assert_rejected(doc, "path 重复")
        doc = valid_lock(); doc["packages"][0]["version"] = "1.0"
        self.assert_rejected(doc, "version 必须是合法 semver")
        doc = valid_lock(); doc["packages"][0]["name"] = "Bad Name"
        doc["packages"][0]["path"] = "node_modules/Bad Name"
        self.assert_rejected(doc, "不是合法的 npm 包名")
        doc = valid_lock(); doc["packages"][0]["name"] = "@scope/pkg."
        self.assert_rejected(doc, "包名分段不得以 '.' 结尾")
        doc = valid_lock(); doc["packages"].append(pkg("con"))
        self.assert_rejected(doc, "Windows 保留名")

    def test_package_path_checks(self) -> None:
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "node_modules/../some-lib"
        self.assert_rejected(doc, "路径段不得为 '..'")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "node_modules/foo/some-lib"
        self.assert_rejected(doc, "path 的包名之间必须由 node_modules 交替")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "node_modules/foo"
        self.assert_rejected(doc, "与 name 'some-lib' 不一致")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "node_modules/@deepseek-ai/dsh"
        doc["packages"] = [it for it in doc["packages"] if it["name"] != "some-lib"]
        doc["packages"].append(pkg("@deepseek-ai/dsh", path="node_modules/@deepseek-ai/dsh"))
        self.assert_rejected(doc, "主包由安装器落位")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "other/some-lib"
        self.assert_rejected(doc, "path 必须以 node_modules/ 开头")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["path"] = "node_modules/some-lib/"
        self.assert_rejected(doc, "path 不得以 '/' 结尾")

    def test_uri_and_sri_checks(self) -> None:
        doc = valid_lock()
        find_pkg(doc, "some-lib")["uri"] = f"http://registry.npmjs.org/some-lib/-/some-lib-{BASE_VERSION}.tgz"
        self.assert_rejected(doc, "uri 必须是官方 npm tarball")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["uri"] = f"https://registry.npmjs.org.evil/some-lib/-/some-lib-{BASE_VERSION}.tgz"
        self.assert_rejected(doc, "uri 必须是官方 npm tarball")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["uri"] = f"https://registry.npmjs.org/some-lib/-/some-lib-{BASE_VERSION}.tgz?x=1"
        self.assert_rejected(doc, "uri 必须是官方 npm tarball")
        doc = valid_lock()
        bad = find_pkg(doc, "some-lib")
        bad["uri"] = "https://evil.example/some-lib/-/some-lib-0.0.0.tgz"
        bad["name"] = "Bad Name"
        bad["path"] = "node_modules/Bad Name"
        self.assert_rejected(doc, "uri 必须指向官方 npm registry")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["integrity"] = "sha512-abc=="
        self.assert_rejected(doc, "integrity 必须是规范 sha512")
        doc = valid_lock()
        good = find_pkg(doc, "some-lib")["integrity"]
        body = good[len("sha512-"):]
        replacement = "B" if body[-1] != "B" else "C"
        find_pkg(doc, "some-lib")["integrity"] = "sha512-" + body[:-1] + replacement
        self.assert_rejected(doc, "integrity 必须是规范 sha512")
        doc = valid_lock()
        find_pkg(doc, "some-lib")["integrity"] = "sha256-" + sri("x")[len("sha512-"):]
        self.assert_rejected(doc, "integrity 必须是规范 sha512")


if __name__ == "__main__":
    unittest.main()
