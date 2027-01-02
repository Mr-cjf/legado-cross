"""scripts/docs_sync.py 的更新检查静态清单（updates/releases.json）生成测试。

仅标准库、不联网、不读写真实仓库文件（使用临时目录）。
"""

import json
import tempfile
import unittest
from pathlib import Path

try:
    from . import docs_sync
except ImportError:
    import docs_sync


REPO = "Mr-cjf/legado-cross"


def release_payload(semver: str = "1.0.24", *, build: str = "25", tag: str | None = None) -> dict:
    tag = tag or f"v{semver}"
    return {
        "id": 123,
        "tag_name": tag,
        "name": f"映想 {semver}",
        "html_url": f"https://github.com/{REPO}/releases/tag/{tag}",
        "published_at": "2027-01-02T03:04:05Z",
        "body": f"<!-- legado-cross-version: {semver}+{build} -->\n\n# 映想 {semver}",
        "prerelease": False,
        "draft": False,
        "assets": [
            {
                "name": "legado-cross-windows-x64.zip",
                "size": 200,
                "state": "uploaded",
                "digest": None,
                "browser_download_url": f"https://github.com/{REPO}/releases/download/{tag}/legado-cross-windows-x64.zip",
            },
            {
                "name": "legado-cross-android.apk",
                "size": 100,
                "state": "uploaded",
                "digest": "sha256:" + "b" * 64,
                "browser_download_url": f"https://github.com/{REPO}/releases/download/{tag}/legado-cross-android.apk",
            },
        ],
    }


def make_ctx(entry: dict | None = None, **overrides) -> docs_sync.Ctx:
    payload = release_payload()
    assets = {
        "legado-cross-android.apk": docs_sync.Asset(
            name="legado-cross-android.apk", size=100, sha256="b" * 64
        ),
        "legado-cross-windows-x64.zip": docs_sync.Asset(
            name="legado-cross-windows-x64.zip", size=200, sha256="c" * 64
        ),
        "legado-cross-linux-x64.tar.gz": docs_sync.Asset(
            name="legado-cross-linux-x64.tar.gz", size=300, sha256="d" * 64
        ),
        "SHA256SUMS.txt": docs_sync.Asset(
            name="SHA256SUMS.txt", size=10, sha256="e" * 64
        ),
        "SHA256SUMS-1.0.24.txt": docs_sync.Asset(
            name="SHA256SUMS-1.0.24.txt", size=10, sha256="f" * 64
        ),
    }
    defaults = {
        "repo": REPO,
        "semver": "1.0.24",
        "build": "25",
        "version_full": "1.0.24+25",
        "tag": "v1.0.24",
        "release_id": "123",
        "release_url": f"https://github.com/{REPO}/releases/tag/v1.0.24",
        "head_sha": "a" * 40,
        "baseline_sha": "a" * 8,
        "run_id": "1",
        "run_url": f"https://github.com/{REPO}/actions/runs/1",
        "date": "2027-01-02",
        "summary": "摘要",
        "prev_semver": "1.0.23",
        "prev_tag": "v1.0.23",
        "assets": assets,
        "job_summary": "12/12 成功",
        "has_macos": False,
        "release_entry": entry
        if entry is not None
        else docs_sync.build_release_entry(REPO, "v1.0.24", payload, assets),
        "docs_already_synced": False,
    }
    defaults.update(overrides)
    return docs_sync.Ctx(**defaults)


class BuildReleaseEntryTest(unittest.TestCase):
    def test_裁剪字段与资产排序_digest_回填(self) -> None:
        payload = release_payload()
        assets = {
            "legado-cross-android.apk": docs_sync.Asset(
                name="legado-cross-android.apk", size=100, sha256="b" * 64
            ),
            "legado-cross-windows-x64.zip": docs_sync.Asset(
                name="legado-cross-windows-x64.zip", size=200, sha256="c" * 64
            ),
        }
        entry = docs_sync.build_release_entry(REPO, "v1.0.24", payload, assets)

        self.assertEqual(
            list(entry.keys()),
            [
                "tag_name",
                "name",
                "html_url",
                "published_at",
                "body",
                "prerelease",
                "draft",
                "assets",
            ],
        )
        self.assertEqual(entry["tag_name"], "v1.0.24")
        self.assertEqual(entry["name"], "映想 1.0.24")
        self.assertEqual(entry["html_url"], f"https://github.com/{REPO}/releases/tag/v1.0.24")
        self.assertEqual(entry["published_at"], "2027-01-02T03:04:05Z")
        self.assertIn("<!-- legado-cross-version: 1.0.24+25 -->", entry["body"])
        self.assertFalse(entry["prerelease"])
        self.assertFalse(entry["draft"])

        names = [asset["name"] for asset in entry["assets"]]
        self.assertEqual(names, ["legado-cross-android.apk", "legado-cross-windows-x64.zip"])
        android, windows = entry["assets"]
        self.assertEqual(
            android,
            {
                "name": "legado-cross-android.apk",
                "size": 100,
                "state": "uploaded",
                "browser_download_url": (
                    f"https://github.com/{REPO}/releases/download/v1.0.24/legado-cross-android.apk"
                ),
                "digest": "sha256:" + "b" * 64,
            },
        )
        # payload 缺 digest 时用补齐后的 SHA-256 回填，App 端无需再下载校验和文件。
        self.assertEqual(windows["digest"], "sha256:" + "c" * 64)
        self.assertEqual(windows["browser_download_url"], payload["assets"][0]["browser_download_url"])

    def test_缺少_browser_download_url_时按官方地址构造(self) -> None:
        payload = release_payload()
        for asset in payload["assets"]:
            asset.pop("browser_download_url")
        entry = docs_sync.build_release_entry(
            REPO,
            "v1.0.24",
            payload,
            {"legado-cross-android.apk": docs_sync.Asset("legado-cross-android.apk", 100, "b" * 64)},
        )
        for asset in entry["assets"]:
            self.assertEqual(
                asset["browser_download_url"],
                f"https://github.com/{REPO}/releases/download/v1.0.24/{asset['name']}",
            )


class RenderManifestTest(unittest.TestCase):
    def test_渲染为单条正式版数组且幂等(self) -> None:
        ctx = make_ctx()
        first = docs_sync.render_releases_manifest(ctx, "")
        second = docs_sync.render_releases_manifest(ctx, first)

        self.assertEqual(first, second)
        decoded = json.loads(first)
        self.assertIsInstance(decoded, list)
        self.assertEqual(len(decoded), 1)
        self.assertEqual(decoded[0]["tag_name"], "v1.0.24")
        self.assertTrue(first.endswith("\n"))
        self.assertEqual(first, json.dumps(decoded, ensure_ascii=False, indent=2) + "\n")

    def test_现有清单为旧版本时替换(self) -> None:
        old = docs_sync.render_releases_manifest(
            make_ctx(
                semver="1.0.23",
                build="24",
                version_full="1.0.23+24",
                tag="v1.0.23",
                release_entry=docs_sync.build_release_entry(
                    REPO, "v1.0.23", release_payload("1.0.23", build="24"), {}
                ),
            ),
            "",
        )
        new = docs_sync.render_releases_manifest(make_ctx(), old)
        self.assertNotEqual(new, old)
        self.assertEqual(json.loads(new)[0]["tag_name"], "v1.0.24")

    def test_现有清单版本更高时不降级覆盖(self) -> None:
        newer = docs_sync.render_releases_manifest(
            make_ctx(
                semver="1.0.25",
                build="26",
                version_full="1.0.25+26",
                tag="v1.0.25",
                release_entry=docs_sync.build_release_entry(
                    REPO, "v1.0.25", release_payload("1.0.25", build="26"), {}
                ),
            ),
            "",
        )
        rendered = docs_sync.render_releases_manifest(make_ctx(), newer)
        self.assertEqual(rendered, newer)

    def test_现有清单损坏时按缺失处理并重写(self) -> None:
        ctx = make_ctx()
        rendered = docs_sync.render_releases_manifest(ctx, "not json")
        self.assertEqual(json.loads(rendered)[0]["tag_name"], "v1.0.24")

    def test_缺少_release_entry_时报错(self) -> None:
        ctx = make_ctx(release_entry={})
        with self.assertRaises(docs_sync.SyncError):
            docs_sync.render_releases_manifest(ctx, "")

    def test_回退清单沿用历史字段且数据与静态主源一致(self) -> None:
        ctx = make_ctx()
        first = docs_sync.render_preview_manifest(ctx, "")
        second = docs_sync.render_preview_manifest(ctx, first)

        self.assertEqual(first, second)
        preview_entry = json.loads(first)[0]
        releases_entry = json.loads(docs_sync.render_releases_manifest(ctx, ""))[0]
        self.assertEqual(
            list(preview_entry.keys()),
            ["tag_name", "name", "body", "draft", "prerelease", "assets"],
        )
        self.assertNotIn("html_url", preview_entry)
        self.assertNotIn("published_at", preview_entry)
        for key in docs_sync.PREVIEW_ENTRY_FIELDS:
            self.assertEqual(preview_entry[key], releases_entry[key])

    def test_回退清单现有版本更高时不降级覆盖(self) -> None:
        newer = docs_sync.render_preview_manifest(
            make_ctx(
                semver="1.0.25",
                build="26",
                version_full="1.0.25+26",
                tag="v1.0.25",
                release_entry=docs_sync.build_release_entry(
                    REPO, "v1.0.25", release_payload("1.0.25", build="26"), {}
                ),
            ),
            "",
        )
        rendered = docs_sync.render_preview_manifest(make_ctx(), newer)
        self.assertEqual(rendered, newer)

    def test_缺少_release_entry_时回退清单也报错(self) -> None:
        ctx = make_ctx(release_entry={})
        with self.assertRaises(docs_sync.SyncError):
            docs_sync.render_preview_manifest(ctx, "")

    def test_未知清单路径报错(self) -> None:
        ctx = make_ctx()
        with self.assertRaises(docs_sync.SyncError):
            docs_sync.render_manifest("updates/unknown.json", ctx, "")


class SyncManifestTest(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def test_内容不变时不写文件(self) -> None:
        ctx = make_ctx()
        changed: list[str] = []
        diffs: dict[str, tuple[str, str]] = {}
        docs_sync.sync_update_manifests(self.root, ctx, changed, diffs)
        self.assertEqual(
            changed, [docs_sync.RELEASES_MANIFEST, docs_sync.PREVIEW_MANIFEST]
        )
        first_texts = {}
        for relative in docs_sync.MANIFEST_FILES:
            self.assertTrue((self.root / relative).is_file())
            first_texts[relative] = (self.root / relative).read_text(encoding="utf-8")

        changed.clear()
        diffs.clear()
        docs_sync.sync_update_manifests(self.root, ctx, changed, diffs)
        self.assertEqual(changed, [])
        self.assertEqual(diffs, {})
        for relative in docs_sync.MANIFEST_FILES:
            self.assertEqual(
                (self.root / relative).read_text(encoding="utf-8"),
                first_texts[relative],
            )

    def test_sync_docs_文档已同步时只补清单(self) -> None:
        readme = self.root / docs_sync.README
        readme.write_text("当前正式版为 1.0.24（`v1.0.24`）\n", encoding="utf-8")
        before = readme.read_text(encoding="utf-8")
        ctx = make_ctx(docs_already_synced=True)

        changed, diffs, _warnings = docs_sync.sync_docs(self.root, ctx)

        self.assertEqual(
            changed, [docs_sync.RELEASES_MANIFEST, docs_sync.PREVIEW_MANIFEST]
        )
        self.assertIn(docs_sync.RELEASES_MANIFEST, diffs)
        self.assertIn(docs_sync.PREVIEW_MANIFEST, diffs)
        self.assertEqual(readme.read_text(encoding="utf-8"), before)

    def test_文档已同步且仅回退清单过期时只补回退清单(self) -> None:
        readme = self.root / docs_sync.README
        readme.write_text("当前正式版为 1.0.24（`v1.0.24`）\n", encoding="utf-8")
        ctx = make_ctx(docs_already_synced=True)
        releases_path = self.root / docs_sync.RELEASES_MANIFEST
        releases_path.parent.mkdir(parents=True, exist_ok=True)
        releases_path.write_text(
            docs_sync.render_releases_manifest(ctx, ""), encoding="utf-8"
        )
        old_preview = docs_sync.render_preview_manifest(
            make_ctx(
                semver="1.0.23",
                build="24",
                version_full="1.0.23+24",
                tag="v1.0.23",
                release_entry=docs_sync.build_release_entry(
                    REPO, "v1.0.23", release_payload("1.0.23", build="24"), {}
                ),
            ),
            "",
        )
        preview_path = self.root / docs_sync.PREVIEW_MANIFEST
        preview_path.parent.mkdir(parents=True, exist_ok=True)
        preview_path.write_text(old_preview, encoding="utf-8")

        changed, diffs, _warnings = docs_sync.sync_docs(self.root, ctx)

        self.assertEqual(changed, [docs_sync.PREVIEW_MANIFEST])
        self.assertIn(docs_sync.PREVIEW_MANIFEST, diffs)
        self.assertEqual(
            releases_path.read_text(encoding="utf-8"),
            docs_sync.render_releases_manifest(ctx, ""),
        )
        self.assertEqual(
            preview_path.read_text(encoding="utf-8"),
            docs_sync.render_preview_manifest(ctx, ""),
        )
        self.assertIn("v1.0.24", preview_path.read_text(encoding="utf-8"))

    def test_sync_docs_同时维护文档与清单(self) -> None:
        for relative in docs_sync.DOC_FILES:
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("", encoding="utf-8")
        ctx = make_ctx(docs_already_synced=False)

        changed, diffs, _warnings = docs_sync.sync_docs(self.root, ctx)

        self.assertEqual(
            changed, [docs_sync.RELEASES_MANIFEST, docs_sync.PREVIEW_MANIFEST]
        )
        self.assertIn(docs_sync.RELEASES_MANIFEST, diffs)
        self.assertIn(docs_sync.PREVIEW_MANIFEST, diffs)
        self.assertTrue((self.root / docs_sync.RELEASES_MANIFEST).is_file())
        self.assertTrue((self.root / docs_sync.PREVIEW_MANIFEST).is_file())


class ExtractSummaryTest(unittest.TestCase):
    def test_优先从三级亮点取两条摘要并去_conventional_前缀(self) -> None:
        body = "\n".join(
            [
                "## 本版更新",
                "",
                "### 亮点",
                "",
                "- feat: 亮点甲",
                "- 亮点乙",
                "- 亮点丙",
                "",
                "### 更新内容",
                "",
                "- 更新甲",
                "- 更新乙",
                "",
                "### 修复",
                "",
                "- 修复甲",
                "- 修复乙",
            ]
        )
        self.assertEqual(docs_sync.extract_summary(body), "亮点甲；亮点乙")

    def test_无亮点时回退更新内容且不串入修复(self) -> None:
        body = "\n".join(
            [
                "## 本版更新",
                "",
                "### 更新内容",
                "",
                "- 新功能甲",
                "- 新功能乙",
                "",
                "### 修复",
                "",
                "- 修复甲",
                "- 修复乙",
            ]
        )
        self.assertEqual(docs_sync.extract_summary(body), "新功能甲；新功能乙")

    def test_无三级小节时回退旧版本版更新列表(self) -> None:
        body = (
            "## 本版更新\n\n- 旧格式一\n- 旧格式二\n- 旧格式三\n\n"
            "## 下载资产\n\n- 忽略\n"
        )
        self.assertEqual(docs_sync.extract_summary(body), "旧格式一；旧格式二")

    def test_无任何小节时返回默认摘要(self) -> None:
        self.assertEqual(docs_sync.extract_summary("# 标题\n\n正文"), "内容见 Release 说明")


if __name__ == "__main__":
    unittest.main()
