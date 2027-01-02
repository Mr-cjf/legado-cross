#!/usr/bin/env python3
"""在「自动发布」创建正式版 Release 后，自动同步仓库文档并建 PR 自动合并。

由 .github/workflows/release-auto.yml 的 docs-sync 任务调用：

    python3 scripts/docs_sync.py --repo Mr-cjf/legado-cross --run-id <自动构建运行 ID>

流程：校验该运行是成功的 main push 构建 → 读取该提交 apps/reader/pubspec.yaml
版本（X.Y.Z+B → tag vX.Y.Z）→ Release 不存在（无新正式版）则跳过 → 从 Release API
读取 8 个资产大小与 SHA-256 → 更新 README.md、docs/windows-install.md、
docs/versions/app-self-update/README.md、docs/versions/icu-live-acceptance/README.md、
docs/versions/README.md，并生成/更新 App 更新检查的两份清单：静态主源
updates/releases.json 与回退清单 updates/preview.json（同为最新正式版条目）→
git commit → 推分支 docs/release-<版本>-auto → gh pr create --base main →
自动合并（--auto；仓库未启用 auto-merge 时轮询 gh pr checks 通过后 --merge）。

幂等：文档已同步该版本且两份更新清单内容未变化则不做任何改动（文档已同步但清单
缺失或过期时只补清单）；不改 AGENTS.md。
任何失败只打印警告并返回退出码 0（不阻塞已创建的 Release）。
"""

from __future__ import annotations

import argparse
import datetime as dt
import difflib
import json
import re
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

APP_NAME = "映想"
WORKFLOW_NAME = "自动构建"

README = "README.md"
WINDOWS_DOC = "docs/windows-install.md"
SELF_UPDATE_DOC = "docs/versions/app-self-update/README.md"
ICU_DOC = "docs/versions/icu-live-acceptance/README.md"
VERSIONS_INDEX = "docs/versions/README.md"
DOC_FILES = (README, WINDOWS_DOC, SELF_UPDATE_DOC, ICU_DOC, VERSIONS_INDEX)
RELEASES_MANIFEST = "updates/releases.json"
PREVIEW_MANIFEST = "updates/preview.json"
MANIFEST_FILES = (RELEASES_MANIFEST, PREVIEW_MANIFEST)
# 回退清单沿用历史条目字段（GitHub Releases 数组的公开子集），数据与静态主源同源。
PREVIEW_ENTRY_FIELDS = ("tag_name", "name", "body", "draft", "prerelease", "assets")

ASSET_ORDER = (
    "legado-cross-android.apk",
    "legado-cross-windows-x64.zip",
    "legado-cross-linux-x64.tar.gz",
    "SHA256SUMS.txt",
)
MACOS_ASSET = "legado-cross-macos-universal.zip"
IOS_ASSET = "legado-cross-ios.ipa"
# 可选平台资产：老 Release 没有它们，仅在资产存在时才要求补齐 SHA-256。
EXTRA_ASSETS = (MACOS_ASSET, IOS_ASSET)
# 核心平台资产：老调用未提供资产清单时按「存在」处理（兼容旧行为）。
CORE_ASSETS = (
    "legado-cross-android.apk",
    "legado-cross-windows-x64.zip",
    "legado-cross-linux-x64.tar.gz",
    "SHA256SUMS.txt",
)
# README 下载入口行里每个平台链接的资产名与锚点文案。
DOWNLOAD_LINKS = (
    ("legado-cross-android.apk", "下载 Android APK"),
    ("legado-cross-windows-x64.zip", "下载 Windows x64 ZIP"),
    (MACOS_ASSET, "下载 macOS Universal ZIP"),
    (IOS_ASSET, "下载 iOS IPA"),
)
COPY_SUFFIXES = (
    ("legado-cross-android.apk", "legado-cross-android-{v}.apk"),
    ("legado-cross-windows-x64.zip", "legado-cross-windows-x64-{v}.zip"),
    ("legado-cross-linux-x64.tar.gz", "legado-cross-linux-x64-{v}.tar.gz"),
    ("legado-cross-macos-universal.zip", "legado-cross-macos-universal-{v}.zip"),
    ("legado-cross-ios.ipa", "legado-cross-ios-{v}.ipa"),
    ("SHA256SUMS.txt", "SHA256SUMS-{v}.txt"),
)

VERSION_TAG = re.compile(r"^v([0-9]+)\.([0-9]+)\.([0-9]+)$")
RUN_ID_PATTERN = re.compile(r"^[1-9][0-9]*$")
SHA_PATTERN = re.compile(r"^[0-9a-f]{40}$")
VERSION_LINE = re.compile(
    r"^version:[ \t]*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?[ \t]*$", re.MULTILINE
)
CURRENT_RELEASE_LINE = re.compile(r"^当前正式版为 ([0-9]+\.[0-9]+\.[0-9]+)（`(v[^`]+)`）")
ICU_RECORD_HEADING = re.compile(r"^### .*发布记录（[0-9]+\.[0-9]+\.[0-9]+ 正式版 / v[0-9.]+）")
VERSION_NUMBER = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
MANIFEST_TAG_SEMVER = re.compile(r"^v([0-9]+)\.([0-9]+)\.([0-9]+)$")
MANIFEST_BODY_MARKER = re.compile(
    r"<!--\s*legado-cross-version:\s*([0-9]+)\.([0-9]+)\.([0-9]+)(?:\+[0-9]+)?\s*-->"
)


class SyncError(RuntimeError):
    """同步失败：报告错误但退出码仍为 0（不阻塞 Release）。"""


class SkipSync(RuntimeError):
    """不满足自动同步条件：跳过（退出码 0）。"""


@dataclass(frozen=True)
class Asset:
    name: str
    size: int
    sha256: str


@dataclass(frozen=True)
class Ctx:
    repo: str
    semver: str
    build: str
    version_full: str
    tag: str
    release_id: str
    release_url: str
    head_sha: str
    baseline_sha: str
    run_id: str
    run_url: str
    date: str
    summary: str
    prev_semver: str
    prev_tag: str
    assets: dict[str, Asset] = field(default_factory=dict)
    job_summary: str = ""
    has_macos: bool = False
    has_ios: bool = False
    release_entry: dict = field(default_factory=dict)
    docs_already_synced: bool = False

    @property
    def release_base(self) -> str:
        return f"https://github.com/{self.repo}/releases/download/{self.tag}"

    @property
    def release_page(self) -> str:
        return f"https://github.com/{self.repo}/releases/tag/{self.tag}"

    def copy_name(self, old_name: str) -> str:
        for old, template in COPY_SUFFIXES:
            if old == old_name:
                return template.format(v=self.semver)
        raise SyncError(f"未知资产：{old_name}")

    def asset(self, name: str) -> Asset:
        asset = self.assets.get(name)
        if asset is None or not asset.sha256:
            raise SyncError(f"Release {self.tag} 缺少资产或其 SHA-256：{name}")
        return asset

    def has_asset(self, name: str) -> bool:
        """本次 Release 是否含该资产。

        资产清单为空（旧调用/单测未填）时回退到旧口径：核心资产视为存在，
        macOS/iOS 由 `has_macos` / `has_ios` 决定。单平台 Release 只含部分资产时
        严格按实际资产判断，避免生成失效链接。
        """
        if self.assets:
            return name in self.assets
        if name == MACOS_ASSET:
            return self.has_macos
        if name == IOS_ASSET:
            return self.has_ios
        return name in CORE_ASSETS


# ---------------------------------------------------------------------------
# 命令与 GitHub 数据读取
# ---------------------------------------------------------------------------


def run_command(command: list[str], *, check: bool = True, cwd: str | None = None):
    result = subprocess.run(command, text=True, capture_output=True, check=False, cwd=cwd)
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise SyncError(f"命令失败（退出码 {result.returncode}）：{' '.join(command)}\n{detail}")
    return result


def gh_json(*args: str):
    result = run_command(["gh", *args])
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise SyncError(f"无法解析 gh 输出 JSON：{' '.join(args)}\n{result.stdout[:2000]}") from error


def fetch_run_info(repo: str, run_id: str) -> dict:
    return gh_json(
        "run",
        "view",
        run_id,
        "--repo",
        repo,
        "--json",
        "headSha,headBranch,event,status,conclusion,workflowName,url",
    )


def validate_run(run_id: str, run: dict) -> str:
    """只接受「自动构建」在 main 上成功完成的 push 或手动 dispatch 构建；返回 head SHA。"""
    workflow_name = run.get("workflowName")
    if workflow_name != WORKFLOW_NAME:
        raise SyncError(
            f"运行 {run_id} 不属于「{WORKFLOW_NAME}」工作流（{workflow_name!r}），不同步文档。"
        )
    if run.get("conclusion") != "success":
        raise SyncError(
            f"运行 {run_id} 未成功完成（conclusion={run.get('conclusion')!r}），不同步文档。"
        )
    if run.get("event") not in {"push", "workflow_dispatch"} or run.get("headBranch") != "main":
        raise SyncError(
            f"运行 {run_id} 不是 main 分支 push 或手动 dispatch 构建"
            f"（event={run.get('event')!r}，分支={run.get('headBranch')!r}），不同步文档。"
        )
    head_sha = str(run.get("headSha") or "")
    if SHA_PATTERN.fullmatch(head_sha) is None:
        raise SyncError(f"运行 {run_id} 的 headSha 无效：{head_sha!r}")
    return head_sha


def summarize_jobs(repo: str, run_id: str) -> str:
    try:
        payload = gh_json("api", f"repos/{repo}/actions/runs/{run_id}/jobs?per_page=100")
    except SyncError as error:
        print(f"::warning::无法读取运行 {run_id} 的 job 列表：{error}")
        return "job 明细见运行页"
    counts: dict[str, int] = {}
    total = 0
    for job in payload.get("jobs") or []:
        total += 1
        key = str(job.get("conclusion") or "unknown")
        counts[key] = counts.get(key, 0) + 1
    if not total:
        return "job 明细见运行页"
    order = ["success", "failure", "cancelled", "skipped", "neutral", "timed_out"]
    def sort_key(item: tuple[str, int]) -> tuple[int, str]:
        name = item[0]
        return (order.index(name) if name in order else len(order), name)

    parts = " / ".join(f"{count} {name}" for name, count in sorted(counts.items(), key=sort_key))
    return f"{total} job：{parts}"


def fetch_pubspec(repo: str, ref: str) -> str:
    import base64

    result = run_command(
        ["gh", "api", f"repos/{repo}/contents/apps/reader/pubspec.yaml?ref={ref}", "--jq", ".content"]
    )
    try:
        return base64.b64decode(result.stdout).decode("utf-8")
    except (ValueError, UnicodeDecodeError) as error:
        raise SyncError(f"无法解码 {ref} 的 apps/reader/pubspec.yaml：{error}") from error


def parse_version(pubspec_text: str) -> tuple[str, str, str]:
    """从 pubspec.yaml 读取版本，返回 (X.Y.Z, X.Y.Z+B, B)。"""
    matches = VERSION_LINE.findall(pubspec_text)
    if not matches:
        raise SyncError("pubspec.yaml 中找不到 `version: X.Y.Z+B` 行。")
    semver, build = matches[0]
    if not build:
        raise SyncError(f"pubspec.yaml 的版本缺少构建号（需要 X.Y.Z+B）：{semver}")
    return semver, f"{semver}+{build}", build


def fetch_release(repo: str, tag: str) -> dict | None:
    result = run_command(
        ["gh", "api", f"repos/{repo}/releases/tags/{tag}"], check=False
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        if "not found" in detail.lower() or "404" in detail:
            return None
        raise SyncError(f"读取 Release {tag} 失败（退出码 {result.returncode}）：{detail}")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise SyncError(f"无法解析 Release {tag} 的 JSON：{error}") from error


def parse_assets(payload: dict) -> dict[str, Asset]:
    assets: dict[str, Asset] = {}
    for item in payload.get("assets") or []:
        name = str(item.get("name") or "")
        if not name:
            continue
        digest = str(item.get("digest") or "")
        sha256 = digest.split(":", 1)[1] if digest.startswith("sha256:") else ""
        assets[name] = Asset(name=name, size=int(item.get("size") or 0), sha256=sha256)
    return assets


def fill_missing_sha256(repo: str, tag: str, semver: str, assets: dict[str, Asset]) -> None:
    """资产 API 没有 digest 时，下载两个小校验和文件补齐 SHA-256。"""
    names = (
        [a for a in ASSET_ORDER]
        + list(EXTRA_ASSETS)
        + [template.format(v=semver) for _, template in COPY_SUFFIXES]
    )
    missing = [name for name in names if name in assets and not assets[name].sha256]
    if not missing:
        return
    print(f"::notice::资产 API 未提供 digest，改为下载校验和文件补齐：{', '.join(missing)}")
    with tempfile.TemporaryDirectory(prefix="legado-docs-sync-") as work:
        for sums_name in ("SHA256SUMS.txt", f"SHA256SUMS-{semver}.txt"):
            result = run_command(
                [
                    "gh",
                    "release",
                    "download",
                    tag,
                    "--repo",
                    repo,
                    "--pattern",
                    sums_name,
                    "--dir",
                    work,
                    "--clobber",
                ],
                check=False,
            )
            if result.returncode != 0:
                continue
            path = Path(work) / sums_name
            text = path.read_text(encoding="utf-8-sig")
            entries: dict[str, str] = {}
            for line in text.splitlines():
                match = re.match(r"^([0-9a-fA-F]{64})  (.+)$", line.strip())
                if match:
                    entries[match.group(2)] = match.group(1).lower()
            for name, digest in entries.items():
                if name in assets and not assets[name].sha256:
                    assets[name] = Asset(name=name, size=assets[name].size, sha256=digest)
            import hashlib

            own = hashlib.sha256(path.read_bytes()).hexdigest()
            if sums_name in assets and not assets[sums_name].sha256:
                assets[sums_name] = Asset(name=sums_name, size=assets[sums_name].size, sha256=own)
    still_missing = [name for name in names if name in assets and not assets[name].sha256]
    if still_missing:
        raise SyncError("无法确定以下资产的 SHA-256：" + ", ".join(still_missing))


def extract_section(body: str, heading: str) -> str | None:
    """提取 heading 到下一个同级或更高级标题之间的正文（三级小节不会越界吞并）。"""
    lines = body.splitlines()
    start = None
    for index, line in enumerate(lines):
        if line.strip() == heading:
            start = index + 1
            break
    if start is None:
        return None
    level = len(heading) - len(heading.lstrip("#"))
    collected: list[str] = []
    for line in lines[start:]:
        stripped = line.lstrip()
        if stripped.startswith("#"):
            marker = len(stripped) - len(stripped.lstrip("#"))
            following = stripped[marker : marker + 1]
            if marker <= level and (following == "" or following.isspace()):
                break
        collected.append(line)
    return "\n".join(collected)


def extract_summary(body: str) -> str:
    """从 Release 说明提取本版内容摘要。

    优先取「### 亮点」，其次「### 更新内容」，再回退旧格式「## 本版更新」/「## 本次改进」。
    """
    for heading in ("### 亮点", "### 更新内容", "## 本版更新", "## 本次改进"):
        section = extract_section(body, heading)
        if section is None:
            continue
        items: list[str] = []
        for raw in section.splitlines():
            match = re.match(r"^\s*(?:[-*]|\d+[.)])\s+(.*)$", raw)
            if match is None:
                continue
            text = match.group(1).strip()
            text = re.sub(
                r"^(feat|fix|docs|chore|refactor|perf|test|ci|build)(\([^)]*\))?:\s*", "", text
            )
            text = text.rstrip("。.;；")
            if len(text) > 90:
                text = text[:90] + "…"
            if text:
                items.append(text)
            if len(items) >= 2:
                break
        if items:
            return "；".join(items)
    return "内容见 Release 说明"


def _semver_tuple(text: str) -> tuple[int, int, int]:
    parts = text.split(".")
    if len(parts) != 3 or not all(part.isdigit() for part in parts):
        raise SyncError(f"无法解析版本号：{text!r}")
    return int(parts[0]), int(parts[1]), int(parts[2])


def build_release_entry(
    repo: str,
    tag: str,
    payload: dict,
    assets: dict[str, Asset],
) -> dict:
    """把 Release API 数据裁剪为 `updates/releases.json` 条目（App 更新检查用）。

    结构 = GitHub Releases API 数组条目的裁剪版：
    `{tag_name,name,html_url,published_at,body,prerelease,draft,assets:[{name,size,
    state,browser_download_url,digest}]}`。资产 `digest` 优先取 Release API 的
    `digest`，缺失时用已补齐的 SHA-256（`sha256:<hex>`）回填，App 端无需再下载
    SHA256SUMS.txt。资产按名称排序，保证同一 Release 生成内容稳定（幂等）。
    """
    base = f"https://github.com/{repo}/releases/download/{tag}"
    manifest_assets: list[dict] = []
    for item in payload.get("assets") or []:
        name = str(item.get("name") or "")
        if not name:
            continue
        digest = str(item.get("digest") or "")
        asset = assets.get(name)
        if not digest and asset is not None and asset.sha256:
            digest = f"sha256:{asset.sha256}"
        manifest_assets.append(
            {
                "name": name,
                "size": int(item.get("size") or 0),
                "state": str(item.get("state") or "uploaded"),
                "browser_download_url": str(item.get("browser_download_url") or f"{base}/{name}"),
                "digest": digest,
            }
        )
    manifest_assets.sort(key=lambda entry: entry["name"])
    return {
        "tag_name": tag,
        "name": str(payload.get("name") or tag),
        "html_url": str(
            payload.get("html_url") or f"https://github.com/{repo}/releases/tag/{tag}"
        ),
        "published_at": str(payload.get("published_at") or ""),
        "body": str(payload.get("body") or ""),
        "prerelease": bool(payload.get("prerelease")),
        "draft": bool(payload.get("draft")),
        "assets": manifest_assets,
    }


def _manifest_entry_semver(entry: object) -> tuple[int, int, int] | None:
    if not isinstance(entry, dict):
        return None
    tag = entry.get("tag_name")
    if isinstance(tag, str):
        match = MANIFEST_TAG_SEMVER.match(tag)
        if match:
            return int(match.group(1)), int(match.group(2)), int(match.group(3))
    body = entry.get("body")
    if isinstance(body, str):
        match = MANIFEST_BODY_MARKER.search(body)
        if match:
            return int(match.group(1)), int(match.group(2)), int(match.group(3))
    return None


def read_manifest(root: Path, relative: str) -> str:
    path = root / relative
    return path.read_text(encoding="utf-8") if path.is_file() else ""


def _manifest_has_higher(existing: str, semver: str) -> bool:
    """现有清单是否已含更高版本条目（补发旧版本时不降级覆盖）。"""
    if not existing:
        return False
    try:
        decoded = json.loads(existing)
    except json.JSONDecodeError:
        return False
    if not isinstance(decoded, list):
        return False
    highest: tuple[int, int, int] | None = None
    for item in decoded:
        entry_semver = _manifest_entry_semver(item)
        if entry_semver is not None and (highest is None or entry_semver > highest):
            highest = entry_semver
    return highest is not None and highest > _semver_tuple(semver)


def build_preview_entry(entry: dict) -> dict:
    """把静态清单条目裁剪为回退清单 `updates/preview.json` 的条目。

    回退清单沿用历史字段集合（`tag_name` / `name` / `body` / `draft` /
    `prerelease` / `assets`），数据与 `updates/releases.json` 的最新正式版条目同源；
    App 端对两者走同一套版本识别、资产与 SHA-256 校验规则。
    """
    return {key: entry[key] for key in PREVIEW_ENTRY_FIELDS if key in entry}


def render_releases_manifest(ctx: Ctx, existing: str) -> str:
    """生成 `updates/releases.json` 文本（只含最新正式版条目）。

    幂等：内容与现有文本一致时返回原文，调用方据此跳过写入。若现有清单已有更高
    版本的正式版条目（补发旧版本场景），保持原文不降级覆盖。
    """
    entry = ctx.release_entry
    if not entry:
        raise SyncError("缺少 Release 条目数据，无法生成更新清单。")
    if _manifest_has_higher(existing, ctx.semver):
        return existing
    return json.dumps([entry], ensure_ascii=False, indent=2) + "\n"


def render_preview_manifest(ctx: Ctx, existing: str) -> str:
    """生成 `updates/preview.json` 文本：与静态主源同一份最新正式版条目。

    幂等与不降级覆盖规则同 `render_releases_manifest`，条目字段裁剪为回退清单的
    历史字段集合。
    """
    entry = ctx.release_entry
    if not entry:
        raise SyncError("缺少 Release 条目数据，无法生成更新清单。")
    if _manifest_has_higher(existing, ctx.semver):
        return existing
    return json.dumps([build_preview_entry(entry)], ensure_ascii=False, indent=2) + "\n"


MANIFEST_RENDERERS = {
    RELEASES_MANIFEST: render_releases_manifest,
    PREVIEW_MANIFEST: render_preview_manifest,
}


def render_manifest(relative: str, ctx: Ctx, existing: str) -> str:
    """按清单路径渲染对应文本；未知路径视为错误。"""
    renderer = MANIFEST_RENDERERS.get(relative)
    if renderer is None:
        raise SyncError(f"未知更新清单：{relative}")
    return renderer(ctx, existing)


def sync_update_manifests(
    root: Path,
    ctx: Ctx,
    changed: list[str],
    diffs: dict[str, tuple[str, str]],
) -> None:
    """内容变化时才写 `updates/releases.json` 与 `updates/preview.json`（幂等）。

    两份清单共用同一份最新正式版条目：静态主源供新版 App 直接读取（不消耗 GitHub
    API 额度），回退清单供旧版 App 在 API 403/429/超时/连接失败时兜底。

    `updates/preview.json` 是 App 内单 APK 更新清单：仅当本次 Release 含 Android
    安装包时才更新它，否则保持原样（单平台改动不会把 App 内更新入口指向别的平台）。
    """
    for relative in MANIFEST_FILES:
        if relative == PREVIEW_MANIFEST and not ctx.has_asset("legado-cross-android.apk"):
            continue
        path = root / relative
        before = read_manifest(root, relative)
        after = render_manifest(relative, ctx, before)
        if after == before:
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(after, encoding="utf-8")
        changed.append(relative)
        diffs[relative] = (before, after)


def build_context(
    repo: str,
    run_id: str,
    *,
    root: Path,
    date: str,
    summary: str | None,
    baseline_len: int,
    metadata: dict | None = None,
) -> tuple[Ctx, dict]:
    """汇总同步所需的全部事实；返回 (Ctx, 元数据)。"""
    if metadata is not None:
        run = metadata
    else:
        run = fetch_run_info(repo, run_id)
    head_sha = validate_run(run_id, run)
    run_url = str(run.get("url") or f"https://github.com/{repo}/actions/runs/{run_id}")

    if metadata is not None and metadata.get("semver"):
        semver = str(metadata["semver"])
        build = str(metadata.get("build") or "0")
        version_full = str(metadata.get("version_full") or f"{semver}+{build}")
    else:
        pubspec = fetch_pubspec(repo, head_sha)
        semver, version_full, build = parse_version(pubspec)
    tag = f"v{semver}"

    if metadata is not None and metadata.get("release"):
        payload = metadata["release"]
    else:
        payload = fetch_release(repo, tag)
    if payload is None:
        raise SkipSync(f"Release {tag} 不存在（本次构建未创建新正式版）。")

    release_id = str(payload.get("id") or "")
    release_url = str(payload.get("html_url") or payload.get("url") or "")
    if not release_id or not release_url:
        raise SyncError(f"Release {tag} 缺少 id 或 URL：{payload.get('id')!r} {payload.get('url')!r}")
    body = str(payload.get("body") or "")
    assets = parse_assets(payload)
    fill_missing_sha256(repo, tag, semver, assets)

    job_summary = (
        str(metadata.get("job_summary"))
        if metadata is not None and metadata.get("job_summary")
        else summarize_jobs(repo, run_id)
    )
    if metadata is not None and metadata.get("job_summary") is None and metadata.get("jobs"):
        job_summary = str(metadata["jobs"])

    readme_path = root / README
    if not readme_path.is_file():
        raise SyncError(f"找不到 {README}（docs-sync 需在仓库根目录运行）。")
    readme_text = readme_path.read_text(encoding="utf-8")
    current = None
    for line in readme_text.splitlines():
        match = CURRENT_RELEASE_LINE.match(line)
        if match:
            current = (match.group(1), match.group(2))
            break
    if current is None:
        raise SyncError("无法从 README.md 解析「当前正式版为 X.Y.Z（`vX.Y.Z`）」行。")
    prev_semver, prev_tag = current
    docs_already_synced = _semver_tuple(prev_semver) >= _semver_tuple(semver)

    resolved_summary = summary.strip() if summary else extract_summary(body)
    ctx = Ctx(
        repo=repo,
        semver=semver,
        build=build,
        version_full=version_full,
        tag=tag,
        release_id=release_id,
        release_url=release_url,
        head_sha=head_sha,
        baseline_sha=head_sha[:baseline_len],
        run_id=run_id,
        run_url=run_url,
        date=date,
        summary=resolved_summary,
        prev_semver=prev_semver,
        prev_tag=prev_tag,
        assets=assets,
        job_summary=job_summary,
        has_macos=MACOS_ASSET in assets,
        has_ios=IOS_ASSET in assets,
        release_entry=build_release_entry(repo, tag, payload, assets),
        docs_already_synced=docs_already_synced,
    )
    if docs_already_synced:
        manifests_synced = all(
            render_manifest(relative, ctx, read_manifest(root, relative))
            == read_manifest(root, relative)
            for relative in MANIFEST_FILES
        )
        if manifests_synced:
            raise SkipSync(
                f"README.md 当前正式版已是 {prev_semver}（不低于 {semver}），"
                "文档与更新清单均已同步，跳过。"
            )
    meta = {
        "repo": repo,
        "run_id": run_id,
        "head_sha": head_sha,
        "run_url": run_url,
        "semver": semver,
        "build": build,
        "version_full": version_full,
        "tag": tag,
        "release_id": release_id,
        "release_url": release_url,
        "date": date,
        "summary": resolved_summary,
        "prev_semver": prev_semver,
        "prev_tag": prev_tag,
        "job_summary": job_summary,
        "has_macos": ctx.has_macos,
        "has_ios": ctx.has_ios,
        "assets": {name: {"size": a.size, "sha256": a.sha256} for name, a in assets.items()},
    }
    return ctx, meta


# ---------------------------------------------------------------------------
# 文档改写（每处都是「锚点命中才替换」，未命中只警告不报错）
# ---------------------------------------------------------------------------


def replace_line(text: str, predicate, transform, warnings: list[str], label: str) -> str:
    lines = text.split("\n")
    hits = 0
    for index, line in enumerate(lines):
        if not predicate(line):
            continue
        new_line = transform(line)
        if new_line != line:
            lines[index] = new_line
            hits += 1
    if hits == 0:
        warnings.append(f"{label}：未找到可替换的锚点行，跳过该处。")
    return "\n".join(lines)


def apply_readme(text: str, ctx: Ctx, warnings: list[str]) -> str:
    def is_download(line: str) -> bool:
        return line.startswith("**[下载 Android APK]")

    def fix_download(line: str) -> str:
        appended: list[str] = []
        for asset_name, label in DOWNLOAD_LINKS:
            if not ctx.has_asset(asset_name):
                # 本次 Release 未含该平台：保留原有链接，绝不生成失效链接。
                continue
            url = f"{ctx.release_base}/{ctx.copy_name(asset_name)}"
            pattern = re.compile(
                r"(\*\*\[" + re.escape(label) + r"\]\()([^)]*)(\)\*\*)"
            )
            if pattern.search(line):
                line = pattern.sub(
                    lambda match, value=url: f"{match.group(1)}{value}{match.group(3)}",
                    line,
                    count=1,
                )
            else:
                appended.append(f"**[{label}]({url})**")
        if appended:
            line = "　".join([line, *appended]) if line else "　".join(appended)
        return line

    text = replace_line(text, is_download, fix_download, warnings, "README 下载入口")

    def is_versions(line: str) -> bool:
        return line.startswith("[版本说明](") and "SHA-256 校验和" in line

    def fix_versions(line: str) -> str:
        return (
            f"[版本说明]({ctx.release_page}) · "
            f"[SHA-256 校验和]({ctx.release_base}/SHA256SUMS-{ctx.semver}.txt)"
        )

    text = replace_line(text, is_versions, fix_versions, warnings, "README 版本说明行")

    def is_current(line: str) -> bool:
        return line.startswith("当前正式版为 ")

    def fix_current(line: str) -> str:
        marker = "Android 7.0 及以上"
        index = line.find(marker)
        if index < 0:
            warnings.append("README 当前正式版行：找不到「Android 7.0 及以上」锚点，整行未改。")
            return line
        head = f"当前正式版为 {ctx.semver}（`{ctx.tag}`）。本版{ctx.summary}。"
        rest = line[index:]
        upgrade = f"已安装 `{ctx.prev_tag}`（{ctx.prev_semver}）可直接覆盖升级。"
        if upgrade not in rest:
            rest = rest.rstrip() + upgrade
        return head + rest

    text = replace_line(text, is_current, fix_current, warnings, "README 当前正式版行")

    def is_windows(line: str) -> bool:
        return line.startswith("Windows x64：")

    def fix_windows(line: str) -> str:
        return re.sub(
            r"（本版（`v[^`]+`）为平铺结构", f"（本版（`{ctx.tag}`）为平铺结构", line, count=1
        )

    text = replace_line(text, is_windows, fix_windows, warnings, "README Windows 行")

    def is_limits(line: str) -> bool:
        return line.startswith("已知限制：") and "当前正式版（`v" in line

    def fix_limits(line: str) -> str:
        line = re.sub(
            r"当前正式版（`v[^`]+` / [0-9.]+）",
            f"当前正式版（`{ctx.tag}` / {ctx.semver}）",
            line,
            count=1,
        )
        line = re.sub(
            r"legado-cross-android-[0-9.]+\.apk",
            f"legado-cross-android-{ctx.semver}.apk",
            line,
        )
        line = re.sub(
            r"legado-cross-windows-x64-[0-9.]+\.zip",
            f"legado-cross-windows-x64-{ctx.semver}.zip",
            line,
        )
        line = re.sub(
            r"legado-cross-linux-x64-[0-9.]+\.tar\.gz",
            f"legado-cross-linux-x64-{ctx.semver}.tar.gz",
            line,
        )
        line = re.sub(r"SHA256SUMS-[0-9.]+\.txt", f"SHA256SUMS-{ctx.semver}.txt", line)
        return line

    return replace_line(text, is_limits, fix_limits, warnings, "README 已知限制段")


def apply_windows_install(text: str, ctx: Ctx, warnings: list[str]) -> str:
    def is_scope(line: str) -> bool:
        return line.startswith("> 适用范围为公开正式版 ")

    def fix_scope(line: str) -> str:
        line = re.sub(r"公开正式版 `v[^`]+`", f"公开正式版 `{ctx.tag}`", line, count=1)
        line = re.sub(
            r"`legado-cross-windows-x64-[0-9.]+\.zip`",
            f"`legado-cross-windows-x64-{ctx.semver}.zip`",
            line,
            count=1,
        )
        line = re.sub(
            r"代码基线 `[0-9a-f]{7,40}`", f"代码基线 `{ctx.baseline_sha}`", line, count=1
        )
        line = re.sub(
            r"\[SHA256SUMS-[0-9.]+\.txt\]\(https://[^)]+\)",
            f"[SHA256SUMS-{ctx.semver}.txt]({ctx.release_base}/SHA256SUMS-{ctx.semver}.txt)",
            line,
            count=1,
        )
        line = re.sub(
            r"\[v[0-9.]+\]\(https://[^)]*/releases/tag/v[0-9.]+\)",
            f"[{ctx.tag}]({ctx.release_page})",
            line,
            count=1,
        )
        return line

    return replace_line(text, is_scope, fix_scope, warnings, "windows-install 适用范围行")


def apply_self_update(text: str, ctx: Ctx, warnings: list[str]) -> str:
    def is_behavior(line: str) -> bool:
        return line.startswith("- **正式版 `v") and "的检查更新行为**" in line

    def fix_behavior(line: str) -> str:
        return line.replace(ctx.prev_tag, ctx.tag)

    text = replace_line(text, is_behavior, fix_behavior, warnings, "app-self-update 检查更新行为行")

    def is_preview(line: str) -> bool:
        return line.startswith("- **`updates/preview.json` 仍为") and "看不到" in line

    def fix_preview(line: str) -> str:
        return re.sub(r"看不到 `v[^`]+`", f"看不到 `{ctx.tag}`", line, count=1)

    text = replace_line(text, is_preview, fix_preview, warnings, "app-self-update 回退源行")

    def is_marker(line: str) -> bool:
        return line.startswith("- **正式版发布说明仍用独占一行版本标记**")

    def fix_marker(line: str) -> str:
        line = re.sub(
            r"legado-cross-version: [0-9.]+\+<build>",
            f"legado-cross-version: {ctx.semver}+<build>",
            line,
            count=1,
        )
        line = re.sub(r"按 tag（`v[^`]+`", f"按 tag（`{ctx.tag}`", line, count=1)
        return line

    return replace_line(text, is_marker, fix_marker, warnings, "app-self-update 版本标记行")


def icu_record_block(ctx: Ctx) -> str:
    macos_note = (
        "本版另含 macOS 发行包" if ctx.has_macos else "本版未上传 macOS 发行包"
    )
    present_extra = [name for name in EXTRA_ASSETS if name in ctx.assets]
    present_assets = list(ASSET_ORDER) + present_extra
    count_text = {4: "四", 5: "五", 6: "六"}.get(
        len(present_assets), str(len(present_assets))
    )
    lines = [
        f"### {ctx.date} 发布记录（{ctx.semver} 正式版 / {ctx.tag}）",
        "",
        (
            f"- 正式版 [{ctx.tag}]({ctx.release_url})（`{APP_NAME} {ctx.semver}`，Latest Release，"
            f"Release id `{ctx.release_id}`）已创建，代码基线 `{ctx.baseline_sha}`"
            f"（{ctx.head_sha}）；构建 CI run [`{ctx.run_id}`]({ctx.run_url}) success"
            f"（{ctx.job_summary}）。"
        ),
        f"- {count_text}资产 sha256（与 Release 上传的 `SHA256SUMS.txt` 一致；{macos_note}）：",
    ]
    for name in present_assets:
        asset = ctx.asset(name)
        lines.append(f"  - `{name}`（{asset.size} B）：`{asset.sha256}`")
    copy_sums = ctx.asset(f"SHA256SUMS-{ctx.semver}.txt")
    copy_parts = [
        f"`legado-cross-android-{ctx.semver}.apk`",
        f"`legado-cross-windows-x64-{ctx.semver}.zip`",
        f"`legado-cross-linux-x64-{ctx.semver}.tar.gz`",
    ]
    if MACOS_ASSET in present_extra:
        copy_parts.append(f"`legado-cross-macos-universal-{ctx.semver}.zip`")
    if IOS_ASSET in present_extra:
        copy_parts.append(f"`legado-cross-ios-{ctx.semver}.ipa`")
    lines.append(
        f"- 另提供带版本号副本（{len(copy_parts) + 1} 个，与旧名资产逐字节一致）："
        + "、".join(copy_parts)
        + "、"
        + f"`SHA256SUMS-{ctx.semver}.txt`（{copy_sums.size} B，sha256 `{copy_sums.sha256}`）；"
        "旧名资产保留供 App 内更新。"
    )
    lines.append(
        f"- 本版内容与验证：{ctx.summary}；构建来源 CI run `{ctx.run_id}` success"
        "（本地 `flutter analyze` 明细见 CI 日志与 Release 说明，自动同步未写入）。"
    )
    lines.append(
        "- 发版后回写已同步："
        f"`README.md`（下载入口 / 版本说明 / 校验和链接切到 `{ctx.tag}`，"
        f"当前正式版标注 {ctx.semver}，补 `{ctx.prev_tag}`（{ctx.prev_semver}）可直接覆盖升级，"
        f"{count_text}资产与带版本号副本表述）、"
        f"`docs/windows-install.md`（适用范围、代码基线 `{ctx.baseline_sha}` 与 SHA256SUMS 链接）、"
        "`docs/versions/app-self-update/README.md`（正式版检查更新边界）、"
        "`docs/versions/icu-live-acceptance/README.md`（发布记录与需求状态）、"
        "`docs/versions/README.md` 本需求索引状态；"
        "`updates/releases.json` 与 `updates/preview.json` 同步为同一份最新正式版条目。"
    )
    lines.append(
        "- 入口：下载见 [README](../../../README.md) 顶部；校验见 "
        f"[SHA256SUMS.txt]({ctx.release_base}/SHA256SUMS.txt)；"
        "Windows 说明见 [windows-install.md](../../windows-install.md)；"
        "证据入口见 [docs/evidence/icu-live-acceptance/README.md](../../evidence/icu-live-acceptance/README.md)。"
    )
    lines.append("- 真机验收仍未做（Android 真机与真实 API 模型未验证），未勾选验收项保持未勾选。")
    return "\n".join(lines)


def apply_icu(text: str, ctx: Ctx, warnings: list[str]) -> str:
    if any(ICU_RECORD_HEADING.match(line) and ctx.tag in line for line in text.splitlines()):
        warnings.append(f"icu 文档已有 {ctx.tag} 的发布记录，跳过该文档。")
        return text

    present_assets = len(ASSET_ORDER) + sum(
        1 for name in EXTRA_ASSETS if name in ctx.assets
    )
    count_text = {4: "四", 5: "五", 6: "六"}.get(present_assets, str(present_assets))

    def is_status(line: str) -> bool:
        return line.startswith("| 需求状态 |") and "真机验收未做" in line

    def fix_status(line: str) -> str:
        marker = f"、随 {ctx.semver} 正式版发布 `{ctx.tag}`"
        if marker in line:
            return line
        entry = (
            f"、随 {ctx.semver} 正式版发布 `{ctx.tag}`"
            f"（Release id `{ctx.release_id}`，CI run `{ctx.run_id}` success）"
        )
        anchor = "；真机验收未做"
        index = line.find(anchor)
        if index < 0:
            warnings.append("icu 需求状态行：找不到「；真机验收未做」锚点，整行未改。")
            return line
        return line[:index] + entry + line[index:]

    text = replace_line(text, is_status, fix_status, warnings, "icu 需求状态行")

    def is_updated(line: str) -> bool:
        return line.startswith("| 更新日期 |")

    def fix_updated(line: str) -> str:
        marker = f"{ctx.semver} 正式版（`{ctx.tag}`）发布记录回写"
        if marker in line:
            return line
        suffix = "） |"
        if not line.endswith(suffix):
            warnings.append("icu 更新日期行：结尾不是「） |」，整行未改。")
            return line
        return line[: -len(suffix)] + f"、{marker}" + suffix

    text = replace_line(text, is_updated, fix_updated, warnings, "icu 更新日期行")

    def is_retro(line: str) -> bool:
        return line.startswith("- 真机验收按授权与发布流程另行执行")

    def fix_retro(line: str) -> str:
        marker = f"`{ctx.semver}` 正式版已发布 `{ctx.tag}`"
        if marker in line:
            return line
        anchor = "，均已完成发版后回写"
        index = line.find(anchor)
        if index < 0:
            warnings.append("icu 发布状态行：找不到「，均已完成发版后回写」锚点，整行未改。")
            return line
        return line[:index] + f"、`{ctx.semver}` 正式版已发布 `{ctx.tag}`" + line[index:]

    text = replace_line(text, is_retro, fix_retro, warnings, "icu 依赖与待确认行")

    block = icu_record_block(ctx)
    lines = text.split("\n")
    anchor_index = None
    for index, line in enumerate(lines):
        if line.strip() == "## 复核优化（第二轮）":
            anchor_index = index
            break
    if anchor_index is not None:
        lines[anchor_index:anchor_index] = block.split("\n") + [""]
    else:
        last_retro = None
        for index, line in enumerate(lines):
            if line.startswith("- 真机验收仍未做"):
                last_retro = index
        if last_retro is None:
            warnings.append("icu 发布记录：找不到插入锚点（## 复核优化 或 - 真机验收仍未做），未插入。")
        else:
            lines[last_retro + 1:last_retro + 1] = [""] + block.split("\n")
    text = "\n".join(lines)

    record_row = (
        f"| {ctx.date} | 自动同步 {ctx.semver} 正式版发布信息与下载入口 | "
        f"原「`{ctx.prev_semver}` 正式版已发布 `{ctx.prev_tag}`」 → "
        f"`{ctx.semver}` 正式版已发布 `{ctx.tag}`（Release id `{ctx.release_id}`，"
        f"CI run `{ctx.run_id}` success，代码基线 `{ctx.baseline_sha}`），"
        f"补录{count_text}资产与带版本号副本 sha256 与已同步清单（`updates/releases.json` 与 `updates/preview.json` 同为最新正式版条目） | "
        "`README.md`、`docs/windows-install.md`、`docs/versions/app-self-update/README.md`、"
        "本文档、[版本与功能分支规范](../README.md) 需求索引 | "
        "由 `scripts/docs_sync.py` 自动同步下载入口 / 校验链接 / 索引状态并补发布记录；"
        "未改代码、版本号与 workflows；真机验收仍未做 |"
    )
    lines = text.split("\n")
    last_table = None
    for index, line in enumerate(lines):
        if line.startswith("| "):
            last_table = index
    if last_table is None:
        warnings.append("icu 变更记录表：找不到表格行，未追加。")
    else:
        lines.insert(last_table + 1, record_row)
    return "\n".join(lines)


def apply_versions_index(text: str, ctx: Ctx, warnings: list[str]) -> str:
    copy_names = [
        f"`legado-cross-android-{ctx.semver}.apk`",
        f"`legado-cross-windows-x64-{ctx.semver}.zip`",
        f"`legado-cross-linux-x64-{ctx.semver}.tar.gz`",
    ]
    if ctx.has_macos:
        copy_names.append(f"`legado-cross-macos-universal-{ctx.semver}.zip`")
    if ctx.has_ios:
        copy_names.append(f"`legado-cross-ios-{ctx.semver}.ipa`")
    copy_names.append(f"`SHA256SUMS-{ctx.semver}.txt`")
    fixed_count = 4 + int(ctx.has_macos) + int(ctx.has_ios)
    total_count = fixed_count + len(copy_names)
    numbers = {4: "四", 5: "五", 6: "六", 8: "八", 10: "十", 12: "十二"}
    total_text = numbers.get(total_count, str(total_count))
    fixed_text = numbers.get(fixed_count, str(fixed_count))
    entry = (
        f"；{ctx.semver} 正式版已发布 `{ctx.tag}`（Release id `{ctx.release_id}`；"
        f"CI run `{ctx.run_id}` success；{total_text}资产 sha256 核对一致——{fixed_text}资产与带版本号副本"
        f"（{'、'.join(copy_names)}，"
        "旧名保留供 App 内更新）；`README.md`、`docs/windows-install.md`、"
        "`docs/versions/app-self-update/README.md`、`docs/versions/icu-live-acceptance/README.md`、"
        "`docs/versions/README.md` 已同步，`updates/releases.json` 与 `updates/preview.json` 同步为最新正式版条目）"
    )

    def is_icu_row(line: str) -> bool:
        return line.startswith("| [icu-live-acceptance/README.md](icu-live-acceptance/README.md) |")

    def fix_icu_row(line: str) -> str:
        marker = f"`{ctx.semver}` 正式版已发布 `{ctx.tag}`"
        if marker in line:
            return line
        suffix = " |"
        if not line.endswith(suffix):
            warnings.append("版本索引 icu 行：结尾不是「 |」，整行未改。")
            return line
        return line[: -len(suffix)] + entry + suffix

    return replace_line(text, is_icu_row, fix_icu_row, warnings, "版本索引 icu 行")


APPLIERS = {
    README: apply_readme,
    WINDOWS_DOC: apply_windows_install,
    SELF_UPDATE_DOC: apply_self_update,
    ICU_DOC: apply_icu,
    VERSIONS_INDEX: apply_versions_index,
}


def sync_docs(root: Path, ctx: Ctx) -> tuple[list[str], dict[str, tuple[str, str]], list[str]]:
    """改写 5 个文档并维护更新清单；返回 (改动文件列表, {文件: (旧文本, 新文本)}, 警告)。"""
    warnings: list[str] = []
    changed: list[str] = []
    diffs: dict[str, tuple[str, str]] = {}
    if not ctx.docs_already_synced:
        for relative in DOC_FILES:
            path = root / relative
            if not path.is_file():
                warnings.append(f"找不到 {relative}，跳过。")
                continue
            before = path.read_text(encoding="utf-8")
            after = APPLIERS[relative](before, ctx, warnings)
            if after != before:
                path.write_text(after, encoding="utf-8")
                changed.append(relative)
                diffs[relative] = (before, after)
    sync_update_manifests(root, ctx, changed, diffs)
    return changed, diffs, warnings


def print_diff_summary(diffs: dict[str, tuple[str, str]]) -> None:
    for relative, (before, after) in diffs.items():
        diff = difflib.unified_diff(
            before.splitlines(),
            after.splitlines(),
            fromfile=f"a/{relative}",
            tofile=f"b/{relative}",
            lineterm="",
            n=0,
        )
        print(f"\n=== diff {relative} ===")
        for line in diff:
            print(line[:400])


# ---------------------------------------------------------------------------
# Git / PR / 自动合并
# ---------------------------------------------------------------------------


def git(*args: str, cwd: Path, check: bool = True):
    return run_command(["git", *args], check=check, cwd=str(cwd))


def remote_branch_exists(root: Path, branch: str) -> bool:
    result = git("ls-remote", "--heads", "origin", branch, cwd=root, check=False)
    return bool(result.stdout.strip())


def publish(ctx: Ctx, root: Path, changed: list[str], args) -> str:
    """提交、推送、建 PR 并尝试自动合并；返回结果描述。"""
    base_branch = args.base
    branch = args.branch or f"docs/release-{ctx.semver}-auto"
    if remote_branch_exists(root, branch):
        branch = f"{branch}-{int(time.time())}"
        print(f"::notice::远端已存在同名分支，改用 {branch}")

    current = git("rev-parse", "--abbrev-ref", "HEAD", cwd=root).stdout.strip()
    if current != branch:
        checkout = git("checkout", "-B", branch, cwd=root, check=False)
        if checkout.returncode != 0:
            raise SyncError(f"创建分支 {branch} 失败：{(checkout.stderr or checkout.stdout).strip()}")

    git("add", "--", *changed, cwd=root)
    status = git("status", "--porcelain", cwd=root).stdout.strip()
    if not status:
        raise SkipSync("没有可提交的文档改动（可能已同步）。")
    message = f"docs: 同步 {ctx.semver} 正式版发布信息、下载入口与更新清单"
    commit = git("commit", "-m", message, cwd=root, check=False)
    if commit.returncode != 0:
        raise SyncError(f"提交失败：{(commit.stderr or commit.stdout).strip()}")
    push = git("push", "-u", "origin", branch, cwd=root, check=False)
    if push.returncode != 0:
        raise SyncError(f"推送分支 {branch} 失败：{(push.stderr or push.stdout).strip()}")
    print(f"已推送分支 {branch}（提交：{message}）")

    number = create_or_get_pr(ctx, branch, args, root, changed)
    if number is None:
        return "PR 创建失败，分支已推送，需人工处理"
    return merge_pr(ctx, number, args, changed)


def render_pr_body(ctx: Ctx, changed: list[str]) -> str:
    rows = "\n".join(f"- `{path}`" for path in changed)
    return (
        f"自动同步 {ctx.semver} 正式版发布信息与下载入口。\n\n"
        f"- Release：[{ctx.tag}]({ctx.release_url})（id `{ctx.release_id}`）\n"
        f"- 构建运行：[{ctx.run_id}]({ctx.run_url})（{ctx.job_summary}）\n"
        f"- 代码基线：`{ctx.baseline_sha}`（`{ctx.head_sha}`）\n"
        f"- 版本：`{ctx.version_full}`，tag `{ctx.tag}`\n\n"
        "改动文件：\n"
        f"{rows}\n\n"
        "由 `.github/workflows/release-auto.yml` 的 docs-sync 任务调用 `scripts/docs_sync.py` 自动生成；"
        "不改 `AGENTS.md`；`updates/releases.json` 是 App 更新检查的静态清单主源"
        "（不消耗 GitHub API 额度），`updates/preview.json` 是 API 403/429/超时/连接失败时的"
        "回退清单；两份清单同为最新正式版条目，随本 PR 自动维护。\n"
    )


def create_or_get_pr(ctx: Ctx, branch: str, args, root: Path, changed: list[str]) -> int | None:
    existing = run_command(
        [
            "gh",
            "pr",
            "list",
            "--repo",
            ctx.repo,
            "--head",
            branch,
            "--state",
            "open",
            "--json",
            "number",
        ],
        check=False,
    )
    if existing.returncode == 0 and existing.stdout.strip():
        try:
            rows = json.loads(existing.stdout)
        except json.JSONDecodeError:
            rows = []
        if rows:
            number = int(rows[0]["number"])
            print(f"已有打开的 PR #{number}，直接复用它。")
            return number

    title = f"docs: 同步 {ctx.semver} 正式版发布信息、下载入口与更新清单"
    body = render_pr_body(ctx, changed)
    create = run_command(
        [
            "gh",
            "pr",
            "create",
            "--repo",
            ctx.repo,
            "--base",
            args.base,
            "--head",
            branch,
            "--title",
            title,
            "--body",
            body,
        ],
        check=False,
    )
    if create.returncode != 0:
        raise SyncError(f"创建 PR 失败：{(create.stderr or create.stdout).strip()}")
    url = (create.stdout or "").strip().splitlines()[-1] if create.stdout else ""
    match = re.search(r"/pull/([0-9]+)", url)
    if match is None:
        view = run_command(
            ["gh", "pr", "view", branch, "--repo", ctx.repo, "--json", "number"], check=False
        )
        if view.returncode != 0:
            raise SyncError(f"无法获取新建 PR 的编号：{url}")
        try:
            number = int(json.loads(view.stdout)["number"])
        except (json.JSONDecodeError, KeyError, ValueError) as error:
            raise SyncError(f"无法解析 PR 编号：{view.stdout}") from error
    else:
        number = int(match.group(1))
    print(f"已创建 PR #{number}：{url}")
    return number


def docs_only_paths(paths: list[str]) -> bool:
    """改动是否仅限文档与更新清单（不含代码）。"""
    allowed = set(DOC_FILES) | set(MANIFEST_FILES)
    if not paths:
        return False
    for path in paths:
        if path in allowed or path.startswith("docs/") or path.startswith("updates/"):
            continue
        return False
    return True


def zero_job_workflow_failure(ctx: Ctx, head_sha: str) -> bool:
    """确认该提交的「自动构建」运行是 0 个 job 的 workflow 文件启动错误。"""
    try:
        runs = gh_json(
            "api",
            f"repos/{ctx.repo}/actions/runs?event=pull_request&head_sha={head_sha}&per_page=10",
        )
        for run in runs.get("workflow_runs") or []:
            name = str(run.get("name") or "")
            if name and name != WORKFLOW_NAME:
                continue
            conclusion = str(run.get("conclusion") or "")
            if conclusion not in {"failure", "startup_failure"}:
                continue
            run_id = run.get("id")
            if run_id is None:
                continue
            jobs = gh_json(
                "api", f"repos/{ctx.repo}/actions/runs/{run_id}/jobs?per_page=1"
            )
            total = jobs.get("total_count")
            if total is None:
                total = len(jobs.get("jobs") or [])
            if int(total) == 0:
                return True
    except (SyncError, ValueError, TypeError) as error:
        print(f"::notice::无法确认检查失败是否来自 0-job 工作流启动错误：{error}")
    return False


def workflow_file_issue_ignorable(
    ctx: Ctx, number: int, changed: list[str] | None
) -> bool:
    """检查失败是否仅由 0-job workflow 文件启动错误引起且 PR 只改文档/清单。"""
    view = run_command(
        ["gh", "pr", "view", str(number), "--repo", ctx.repo, "--json", "headRefOid,files"],
        check=False,
    )
    if view.returncode != 0:
        return False
    try:
        payload = json.loads(view.stdout)
    except json.JSONDecodeError:
        return False
    head_sha = str(payload.get("headRefOid") or "")
    files = [
        str(item.get("path") or "")
        for item in payload.get("files") or []
        if isinstance(item, dict) and item.get("path")
    ]
    paths = list(changed) if changed else files
    if not head_sha or not docs_only_paths(paths):
        return False
    return zero_job_workflow_failure(ctx, head_sha)


def merge_pr(ctx: Ctx, number: int, args, changed: list[str] | None = None) -> str:
    auto = run_command(
        ["gh", "pr", "merge", str(number), "--repo", ctx.repo, "--merge", "--auto"], check=False
    )
    if auto.returncode == 0:
        return f"PR #{number} 已启用自动合并（--auto）"
    print(
        "::notice::--auto 自动合并不可用（仓库可能未启用 auto-merge），改为轮询检查后直接合并："
        f"{(auto.stderr or auto.stdout).strip()}"
    )

    deadline = time.monotonic() + args.merge_timeout
    interval = args.check_interval
    while True:
        checks = run_command(
            ["gh", "pr", "checks", str(number), "--repo", ctx.repo, "--json", "bucket,name"],
            check=False,
        )
        detail = (checks.stderr or checks.stdout).strip()
        if checks.returncode != 0 and "no checks" in detail.lower():
            print("::notice::该 PR 没有检查项，直接合并。")
            break
        if checks.returncode == 0 or checks.stdout.strip():
            try:
                rows = json.loads(checks.stdout) if checks.stdout.strip() else []
            except json.JSONDecodeError:
                rows = []
            buckets = {str(row.get("bucket")) for row in rows}
            if buckets and buckets <= {"pass", "skipping"}:
                print(f"PR #{number} 的 {len(rows)} 个检查全部通过，开始合并。")
                break
            if "fail" in buckets or "cancel" in buckets:
                if workflow_file_issue_ignorable(ctx, number, changed):
                    print(
                        f"::warning::PR #{number} 的检查失败来自 0 个 job 的 workflow 文件启动错误"
                        "（改动仅文档与更新清单），忽略该失败继续合并。"
                    )
                    break
                raise SyncError(
                    f"PR #{number} 的检查未通过（{sorted(buckets)}），不自动合并：{detail}"
                )
        if time.monotonic() >= deadline:
            if workflow_file_issue_ignorable(ctx, number, changed):
                print(
                    f"::warning::PR #{number} 的检查因 0 个 job 的 workflow 文件启动错误未通过"
                    "（改动仅文档与更新清单），忽略并继续合并。"
                )
                break
            raise SyncError(
                f"等待 PR #{number} 的检查超时（{args.merge_timeout}s），不自动合并，PR 保留待人工合并。"
            )
        print(f"等待 PR #{number} 的检查通过（剩余 {int(deadline - time.monotonic())}s）…")
        time.sleep(interval)

    merge = run_command(
        ["gh", "pr", "merge", str(number), "--repo", ctx.repo, "--merge"], check=False
    )
    if merge.returncode != 0:
        raise SyncError(f"合并 PR #{number} 失败：{(merge.stderr or merge.stdout).strip()}")
    return f"PR #{number} 已合并到 {args.base}"


# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------


def write_step_summary(markdown: str) -> None:
    import os

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as handle:
            handle.write(markdown)
    except OSError as error:
        print(f"::warning::无法写入 GITHUB_STEP_SUMMARY：{error}")


def sync(args) -> tuple[str, list[str], dict[str, tuple[str, str]], list[str], Ctx]:
    root = Path(args.docs_root).resolve()
    metadata = None
    if args.metadata_file:
        metadata = json.loads(Path(args.metadata_file).read_text(encoding="utf-8"))
    date = args.date or dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d")
    ctx, meta = build_context(
        args.repo,
        args.run_id,
        root=root,
        date=date,
        summary=args.summary,
        baseline_len=args.baseline_len,
        metadata=metadata,
    )
    changed, diffs, warnings = sync_docs(root, ctx)
    for warning in warnings:
        print(f"::warning::{warning}")
    if args.dry_run:
        print_diff_summary(diffs)
        print("\n=== 元数据（供排查） ===")
        print(json.dumps(meta, ensure_ascii=False, indent=2)[:4000])
        if not changed:
            return "dry-run：文档与更新清单无需改动（已同步）", changed, diffs, warnings, ctx
        return f"dry-run：将改动 {len(changed)} 个文件（未提交、未推送）", changed, diffs, warnings, ctx
    if not changed:
        return "文档与更新清单无需改动（已同步）", changed, diffs, warnings, ctx
    result = publish(ctx, root, changed, args)
    return result, changed, diffs, warnings, ctx


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="owner/repo，如 Mr-cjf/legado-cross")
    parser.add_argument("--run-id", required=True, help="「自动构建」成功运行的 ID")
    parser.add_argument("--docs-root", default=".", help="仓库根目录（默认当前目录）")
    parser.add_argument("--date", default="", help="发布记录日期 YYYY-MM-DD（默认 UTC 今天）")
    parser.add_argument("--summary", default="", help="本版内容摘要（默认从 Release 说明提取）")
    parser.add_argument("--base", default="main", help="PR 目标分支（默认 main）")
    parser.add_argument("--branch", default="", help="PR 分支名（默认 docs/release-<版本>-auto）")
    parser.add_argument("--baseline-len", type=int, default=8, help="基线 sha 缩写长度（默认 8）")
    parser.add_argument("--dry-run", action="store_true", help="只改文件并打印 diff，不提交/推送/建 PR")
    parser.add_argument("--metadata-file", default="", help="离线元数据 JSON（dry-run/测试用）")
    parser.add_argument(
        "--merge-timeout", type=int, default=480, help="等待 PR 检查通过的秒数（默认 480）"
    )
    parser.add_argument("--check-interval", type=int, default=30, help="轮询检查间隔秒数（默认 30）")
    args = parser.parse_args(argv)

    run_id = str(args.run_id).strip()
    if RUN_ID_PATTERN.fullmatch(run_id) is None:
        print(f"::warning::--run-id 必须为正整数：{run_id!r}", file=sys.stderr)
        return 0
    args.run_id = run_id

    try:
        message, changed, diffs, warnings, ctx = sync(args)
    except SkipSync as skip:
        print(f"文档同步跳过：{skip}")
        write_step_summary(f"### 文档同步\n\n⏭️ 跳过：{skip}\n")
        return 0
    except SyncError as error:
        detail = str(error)
        print(f"::warning::文档同步失败（不影响已创建的 Release）：{detail.splitlines()[0]}")
        if "\n" in detail:
            print(detail, file=sys.stderr)
        write_step_summary(f"### 文档同步\n\n⚠️ 失败（不影响 Release）：{detail}\n")
        return 0
    except Exception as error:  # noqa: BLE001 - 任何异常都不阻塞 Release
        import traceback

        traceback.print_exc()
        print(f"::warning::文档同步异常（不影响已创建的 Release）：{error}")
        write_step_summary(f"### 文档同步\n\n⚠️ 异常（不影响 Release）：{error}\n")
        return 0

    print(message)
    write_step_summary(
        f"### 文档同步\n\n✅ {message}\n\n"
        f"- 版本：`{ctx.version_full}`，tag `{ctx.tag}`\n"
        f"- Release：[{ctx.tag}]({ctx.release_url})\n"
        f"- 改动文件：{', '.join(changed) if changed else '无'}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
