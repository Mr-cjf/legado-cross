#!/usr/bin/env python3
"""在「自动构建」成功后自动创建 GitHub 正式版 Release。

由 .github/workflows/release-auto.yml 调用：

    python3 scripts/auto_release.py --repo Mr-cjf/legado-cross --run-id <自动构建运行 ID>

流程：校验该运行是成功的 main push 构建 → 读取该提交的 apps/reader/pubspec.yaml 版本
（X.Y.Z+B → tag vX.Y.Z）→ Release/tag 已存在则跳过 → 下载该运行的 Actions 产物 →
只接受正式签名 Android 与三端齐全的产物 → 用实际 SHA-256 核对每端自带 SHA256SUMS.txt
与合并校验和 → 生成带版本号副本与合并校验和 → 生成本版说明 → gh release create。
任何校验失败都报错退出且不创建 Release；不修改仓库任何文件，不改 updates/preview.json。
脚本把 created=true/false（成功时附 version）写入 $GITHUB_OUTPUT，供 docs-sync job 判断是否同步文档。

可选的 `--extra-run-id` 指向「自动发布」自身运行：macOS 签名/公证已从「自动构建」迁到
release-auto.yml 的 notarize-macos job，该运行的产物里有已公证的 macOS 附件与更新后的
合并校验和。给出该参数时，额外运行的 macOS 与合并校验和分组会覆盖「自动构建」运行中的
同名分组；不给出时行为与之前完全一致。
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path

APP_NAME = "映想"
WORKFLOW_NAME = "自动构建"
CHECKSUM_NAME = "SHA256SUMS.txt"
CHECKSUM_LINE = re.compile(r"^([0-9a-fA-F]{64})  (.+)$")
VERSION_LINE = re.compile(
    r"^version:[ \t]*([0-9]+\.[0-9]+\.[0-9]+)(?:\+([0-9]+))?[ \t]*$", re.MULTILINE
)
VERSION_TAG = re.compile(r"^v([0-9]+)\.([0-9]+)\.([0-9]+)$")
PR_MERGE_TITLE = re.compile(r"^Merge pull request #([0-9]+) from (.+)$")
RUN_ID_PATTERN = re.compile(r"^[1-9][0-9]*$")
SHA_PATTERN = re.compile(r"^[0-9a-f]{40}$")
# 发布说明「## 本版更新」的用户向筛选与分组上限（可在调用处用关键字参数覆盖）。
USER_FACING_CHANGE_KINDS = ("feat", "fix", "perf", "refactor")
EXCLUDED_CHANGE_KINDS = frozenset(
    {
        "chore",
        "docs",
        "doc",
        "test",
        "tests",
        "ci",
        "style",
        "build",
        "release",
        "revert",
        "merge",
    }
)
MAX_CHANGE_ENTRIES = 10
MAX_HIGHLIGHT_ENTRIES = 3
MAX_UPDATE_ENTRIES = 3
MAX_FIX_ENTRIES = 5
MAX_CHANGE_TITLE_LENGTH = 80
CONVENTIONAL_CHANGE_TITLE = re.compile(
    r"^(?P<kind>[A-Za-z]+)(?:\((?P<scope>[^)]*)\))?(?P<breaking>!)?:\s*(?P<text>.+)$"
)
TRAILING_PR_REFERENCE = re.compile(r"\s*[（(](?:PR\s*)?#([0-9]+)[)）]\s*$")
MERGE_COMMIT_TITLE = re.compile(r"^Merge\s")
VERSION_TITLE = re.compile(r"^v?[0-9]+\.[0-9]+\.[0-9]+\b")


@dataclass(frozen=True)
class Platform:
    """随正式版发布的一个平台产物：固定旧名 + 带版本号副本。"""

    key: str
    asset: str
    copy_name: str
    artifact_prefix: str
    artifact_suffix: str = ""
    allow_unsigned: bool = False


PLATFORMS = (
    Platform(
        "android",
        "legado-cross-android.apk",
        "legado-cross-android-{version}.apk",
        "legado-cross-android-",
        "-signed",
    ),
    Platform(
        "windows",
        "legado-cross-windows-x64.zip",
        "legado-cross-windows-x64-{version}.zip",
        "legado-cross-windows-",
    ),
    Platform(
        "linux",
        "legado-cross-linux-x64.tar.gz",
        "legado-cross-linux-x64-{version}.tar.gz",
        "legado-cross-linux-",
    ),
)
MACOS_ASSET = "legado-cross-macos-universal.zip"
IOS_ASSET = "legado-cross-ios.ipa"
MACOS_PLATFORM = Platform(
    "macos",
    MACOS_ASSET,
    "legado-cross-macos-universal-{version}.zip",
    "legado-cross-macos-",
    "",
    True,
)
IOS_PLATFORM = Platform(
    "ios",
    IOS_ASSET,
    "legado-cross-ios-{version}.ipa",
    "legado-cross-ios-",
    "",
    True,
)
CORE_PLATFORMS = PLATFORMS
EXTRA_PLATFORMS = (MACOS_PLATFORM, IOS_PLATFORM)
ALL_PLATFORMS = CORE_PLATFORMS + EXTRA_PLATFORMS
PLATFORM_LABELS = {
    "android": "Android",
    "windows": "Windows",
    "linux": "Linux",
    "macos": "macOS",
    "ios": "iOS",
}
CN_COUNT = {
    1: "一",
    2: "二",
    3: "三",
    4: "四",
    5: "五",
    6: "六",
    7: "七",
    8: "八",
    9: "九",
    10: "十",
}
CHECKSUM_ARTIFACT_PREFIX = "legado-cross-release-checksums-"


class ReleaseError(RuntimeError):
    """发布失败：报告错误并且不创建 Release。"""


class SkipRelease(RuntimeError):
    """不满足自动发布条件：跳过本次发布（退出码 0）。"""


def run_command(command: list[str], *, check: bool = True) -> subprocess.CompletedProcess:
    result = subprocess.run(command, text=True, capture_output=True, check=False)
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise ReleaseError(
            f"命令失败（退出码 {result.returncode}）：{' '.join(command)}\n{detail}"
        )
    return result


def gh_json(*args: str):
    result = run_command(["gh", *args])
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ReleaseError(
            f"无法解析 gh 输出 JSON：{' '.join(args)}\n{result.stdout[:2000]}"
        ) from error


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
        raise ReleaseError(
            f"运行 {run_id} 不属于「{WORKFLOW_NAME}」工作流（{workflow_name!r}），不发布。"
        )
    if run.get("conclusion") != "success":
        raise ReleaseError(
            f"运行 {run_id} 未成功完成（conclusion={run.get('conclusion')!r}），不发布。"
        )
    if run.get("event") not in {"push", "workflow_dispatch"} or run.get("headBranch") != "main":
        raise ReleaseError(
            f"运行 {run_id} 不是 main 分支 push 或手动 dispatch 构建"
            f"（event={run.get('event')!r}，分支={run.get('headBranch')!r}），不发布。"
        )
    head_sha = str(run.get("headSha") or "")
    if SHA_PATTERN.fullmatch(head_sha) is None:
        raise ReleaseError(f"运行 {run_id} 的 headSha 无效：{head_sha!r}")
    return head_sha


def parse_version(pubspec_text: str) -> tuple[str, str]:
    """从 pubspec.yaml 读取版本，返回 (X.Y.Z, X.Y.Z+B)。"""
    matches = VERSION_LINE.findall(pubspec_text)
    if not matches:
        raise ReleaseError("pubspec.yaml 中找不到 `version: X.Y.Z+B` 行。")
    semver, build = matches[0]
    if not build:
        raise ReleaseError(f"pubspec.yaml 的版本缺少构建号（需要 X.Y.Z+B）：{semver}")
    return semver, f"{semver}+{build}"


def fetch_pubspec(repo: str, ref: str) -> str:
    result = run_command(
        [
            "gh",
            "api",
            f"repos/{repo}/contents/apps/reader/pubspec.yaml?ref={ref}",
            "--jq",
            ".content",
        ]
    )
    try:
        return base64.b64decode(result.stdout).decode("utf-8")
    except (ValueError, UnicodeDecodeError) as error:
        raise ReleaseError(f"无法解码 {ref} 的 apps/reader/pubspec.yaml：{error}") from error


def release_exists(repo: str, tag: str) -> bool:
    result = run_command(
        ["gh", "release", "view", tag, "--repo", repo, "--json", "tagName"], check=False
    )
    if result.returncode == 0:
        return True
    detail = (result.stderr or result.stdout).strip()
    if "not found" in detail.lower():
        return False
    raise ReleaseError(f"检查 Release {tag} 失败（退出码 {result.returncode}）：{detail}")


def tag_exists(repo: str, tag: str) -> bool:
    refs = gh_json("api", f"repos/{repo}/git/matching-refs/tags/{tag}")
    expected = f"refs/tags/{tag}"
    return any(str(entry.get("ref")) == expected for entry in refs)


def list_artifacts(repo: str, run_id: str) -> list[dict]:
    payload = gh_json("api", f"repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100")
    return payload.get("artifacts") or []


def download_artifacts(repo: str, run_id: str, destination: Path) -> None:
    result = run_command(
        ["gh", "run", "download", run_id, "--repo", repo, "--dir", str(destination)],
        check=False,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        if "no artifacts" in detail.lower():
            raise SkipRelease("该运行没有可下载的 Actions 产物。")
        raise ReleaseError(
            f"下载运行 {run_id} 的产物失败（退出码 {result.returncode}）：{detail}"
        )


def scan_artifact_dirs(download_root: Path) -> dict[str, list[Path]]:
    """按目录内的固定产物文件名分类 `gh run download` 解出的 artifact 目录。"""
    groups: dict[str, list[Path]] = {
        "android": [],
        "windows": [],
        "linux": [],
        "macos": [],
        "ios": [],
        "checksums": [],
    }
    for directory in sorted(path for path in download_root.iterdir() if path.is_dir()):
        files = {
            child.name
            for child in directory.iterdir()
            if child.is_file() and not child.is_symlink()
        }
        if "legado-cross-android.apk" in files:
            groups["android"].append(directory)
        elif "legado-cross-windows-x64.zip" in files:
            groups["windows"].append(directory)
        elif "legado-cross-linux-x64.tar.gz" in files:
            groups["linux"].append(directory)
        elif MACOS_ASSET in files:
            groups["macos"].append(directory)
        elif IOS_ASSET in files:
            groups["ios"].append(directory)
        elif CHECKSUM_NAME in files and directory.name.startswith(CHECKSUM_ARTIFACT_PREFIX):
            groups["checksums"].append(directory)
    return groups


EXTRA_OVERRIDE_KEYS = ("macos", "checksums")


def merge_artifact_groups(
    groups: dict[str, list[Path]], extra_groups: dict[str, list[Path]]
) -> dict[str, list[Path]]:
    """用额外运行（release-auto）的分组覆盖同名分组：macOS 产物与合并校验和。

    额外运行只产出已公证的 macOS 附件与重新生成的合并校验和，其它平台仍来自「自动构建」
    运行；额外运行没有对应分组时保留原分组，避免丢失产物。
    """
    merged = {key: list(value) for key, value in groups.items()}
    for key in EXTRA_OVERRIDE_KEYS:
        if extra_groups.get(key):
            merged[key] = list(extra_groups[key])
    return merged


def select_release_artifacts(
    groups: dict[str, list[Path]], version_full: str
) -> tuple[dict[str, Path], list[str]]:
    """挑选本次构建产出的正式产物目录；返回 (选中目录, 缺失原因)。

    有哪个平台就发哪个平台：`missing` 只用于提示，不再阻断发布（单平台改动构建
    也能发布正式版）。Android 只认正式签名产物，绝不用 test-only 测试附件。
    """
    selected: dict[str, Path] = {}
    missing: list[str] = []

    android_dirs = groups.get("android", [])
    signed = [directory for directory in android_dirs if directory.name.endswith("-signed")]
    test_only = [directory for directory in android_dirs if directory.name.endswith("-test-only")]
    if len(signed) > 1:
        raise ReleaseError(
            "找到多个 Android 正式签名产物目录：" + ", ".join(d.name for d in signed)
        )
    if signed:
        selected["android"] = signed[0]
    else:
        detail = "仅有调试签名测试附件，不发布" if test_only else "本次未构建"
        missing.append(f"Android：{detail}")

    for platform in ALL_PLATFORMS[1:]:
        candidates = groups.get(platform.key, [])
        if len(candidates) > 1:
            raise ReleaseError(
                f"找到多个 {platform.key} 产物目录：" + ", ".join(d.name for d in candidates)
            )
        if candidates:
            selected[platform.key] = candidates[0]
        else:
            missing.append(f"{platform.key}：缺少 {platform.asset}")

    for platform in ALL_PLATFORMS:
        directory = selected.get(platform.key)
        if directory is None:
            continue
        name = directory.name
        valid_suffix = name.endswith(platform.artifact_suffix) or (
            platform.allow_unsigned
            and name.endswith(f"{platform.artifact_suffix}-unsigned")
        )
        if not name.startswith(platform.artifact_prefix) or not valid_suffix:
            raise ReleaseError(f"无法识别的 {platform.key} 产物 artifact：{name}")
        if f"-{version_full}-" not in name:
            raise ReleaseError(
                f"{platform.key} 产物 artifact 与版本 {version_full} 不一致：{name}"
            )
    return selected, missing


def describe_skipped_platforms(
    groups: dict[str, list[Path]], selected: dict[str, Path]
) -> list[str]:
    """对未入选的 macOS/iOS 产物与未签名构建给出提示（不阻断发布）。"""
    notes: list[str] = []
    for platform in EXTRA_PLATFORMS:
        chosen = selected.get(platform.key)
        for directory in groups.get(platform.key, []):
            if chosen is not None and directory == chosen:
                if "-unsigned" in directory.name:
                    notes.append(
                        f"{platform.key} 使用未签名产物（{directory.name}），发布说明附安装提示。"
                    )
                continue
            notes.append(f"{platform.key} 产物（{directory.name}）未随本版发布。")
    return notes


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_checksums(text: str, source: str) -> dict[str, str]:
    entries: dict[str, str] = {}
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        match = CHECKSUM_LINE.match(line)
        if match is None:
            raise ReleaseError(f"{source}:{lineno}: 无法解析校验和行：{line!r}")
        digest = match.group(1).lower()
        name = match.group(2)
        previous = entries.get(name)
        if previous is not None and previous != digest:
            raise ReleaseError(f"{source}:{lineno}: {name} 出现冲突的 SHA-256")
        entries[name] = digest
    if not entries:
        raise ReleaseError(f"{source}: 校验和文件为空")
    return entries


def render_checksums(entries: dict[str, str]) -> str:
    """按资产名排序生成两空格分隔的 SHA256SUMS 文本（与 scripts/merge_checksums.py 一致）。"""
    return "".join(f"{entries[name]}  {name}\n" for name in sorted(entries))


def verify_platform_artifact(platform: Platform, directory: Path) -> str:
    """用实际 SHA-256 核对 artifact 自带的 SHA256SUMS.txt，返回实际摘要。"""
    asset = directory / platform.asset
    if not asset.is_file() or asset.is_symlink() or asset.stat().st_size == 0:
        raise ReleaseError(f"{platform.key} 产物缺失或为空：{asset}")
    actual = sha256_file(asset)
    sums = directory / CHECKSUM_NAME
    if not sums.is_file() or sums.is_symlink():
        raise ReleaseError(f"{platform.key} 产物缺少自带的 {CHECKSUM_NAME}：{directory.name}")
    entries = parse_checksums(sums.read_text(encoding="utf-8-sig"), str(sums))
    recorded = entries.get(platform.asset)
    if recorded is None:
        raise ReleaseError(f"{sums} 未包含 {platform.asset}")
    if recorded != actual:
        raise ReleaseError(
            f"{platform.key} 产物 SHA-256 与自带校验和不一致：{asset}"
            f"（记录 {recorded}，实际 {actual}）"
        )
    return actual


def verify_merged_checksum(
    groups: dict[str, list[Path]], digests: dict[str, str], version_full: str
) -> str:
    candidates = groups["checksums"]
    if not candidates:
        return "未找到合并校验和 artifact，已核对各端自带 SHA256SUMS.txt"
    if len(candidates) > 1:
        raise ReleaseError(
            "找到多个合并校验和 artifact：" + ", ".join(d.name for d in candidates)
        )
    directory = candidates[0]
    if f"-{version_full}-" not in directory.name:
        raise ReleaseError(
            f"合并校验和 artifact 与版本 {version_full} 不一致：{directory.name}"
        )
    sums = directory / CHECKSUM_NAME
    if not sums.is_file() or sums.is_symlink():
        raise ReleaseError(f"合并校验和 artifact 缺少 {CHECKSUM_NAME}：{directory.name}")
    entries = parse_checksums(sums.read_text(encoding="utf-8-sig"), str(sums))
    for platform in ALL_PLATFORMS:
        if platform.key not in digests:
            continue
        recorded = entries.get(platform.asset)
        if recorded is None:
            raise ReleaseError(f"合并校验和 {sums} 缺少 {platform.asset}")
        if recorded != digests[platform.key]:
            raise ReleaseError(
                f"合并校验和与 {platform.key} 产物不一致：{platform.asset}"
                f"（记录 {recorded}，实际 {digests[platform.key]}）"
            )
    count = CN_COUNT.get(len(digests), str(len(digests)))
    return f"合并校验和 artifact 与 {count}端产物逐条一致"


def stage_release_assets(
    output: Path,
    semver: str,
    selected: dict[str, Path],
    digests: dict[str, str],
) -> list[Path]:
    """复制各选中平台的旧名与带版本号副本，生成两份 SHA256SUMS。"""
    output.mkdir(parents=True, exist_ok=True)
    old_entries: dict[str, str] = {}
    copy_entries: dict[str, str] = {}
    staged: list[Path] = []
    platforms = [platform for platform in ALL_PLATFORMS if platform.key in selected]
    for platform in platforms:
        source = selected[platform.key] / platform.asset
        copy_name = platform.copy_name.format(version=semver)
        for name in (platform.asset, copy_name):
            destination = output / name
            shutil.copyfile(source, destination)
            if sha256_file(destination) != digests[platform.key]:
                raise ReleaseError(f"复制后的产物 SHA-256 发生变化：{destination}")
            staged.append(destination)
        old_entries[platform.asset] = digests[platform.key]
        copy_entries[copy_name] = digests[platform.key]

    sums = output / CHECKSUM_NAME
    sums.write_text(render_checksums(old_entries), encoding="utf-8")
    sums_copy = output / f"SHA256SUMS-{semver}.txt"
    sums_copy.write_text(render_checksums(copy_entries), encoding="utf-8")
    staged.extend([sums, sums_copy])
    expected = 2 * len(platforms) + 2
    if len(staged) != expected:
        raise ReleaseError(f"发布资产数量应为 {expected}，实际 {len(staged)}")
    return staged


def find_previous_version_tag(tags: list[str], semver: str) -> str | None:
    current = tuple(int(part) for part in semver.split("."))
    candidates: list[tuple[tuple[int, ...], str]] = []
    for tag in tags:
        match = VERSION_TAG.match(tag)
        if match is None:
            continue
        version = tuple(int(part) for part in match.groups())
        if version < current:
            candidates.append((version, tag))
    return max(candidates)[1] if candidates else None


def format_change_title(message: str) -> str:
    """格式化提交消息标题（遗留接口；用户向筛选见 parse_user_change）。"""
    lines = [line.strip() for line in message.splitlines() if line.strip()]
    if not lines:
        return ""
    first = lines[0]
    match = PR_MERGE_TITLE.match(first)
    if match:
        number = match.group(1)
        title = lines[1] if len(lines) > 1 else first
        return f"{title}（PR #{number}）"
    return first


@dataclass(frozen=True)
class ChangeEntry:
    """一条用户向变更；kind 为 feat/fix/perf/refactor，more 表示追加的提交历史链接。"""

    kind: str
    text: str
    pr: str = ""


def truncate_change_text(text: str) -> str:
    """限制单条变更的长度，超长时以省略号收尾。"""
    text = text.strip()
    if len(text) > MAX_CHANGE_TITLE_LENGTH:
        return text[: MAX_CHANGE_TITLE_LENGTH - 1].rstrip() + "…"
    return text


def parse_user_change(message: str) -> ChangeEntry | None:
    """从提交消息首行解析用户向变更；Merge/chore/docs/test/ci/style/build/release 等返回 None。"""
    lines = [line.strip() for line in message.splitlines() if line.strip()]
    if not lines:
        return None
    first = lines[0]
    if MERGE_COMMIT_TITLE.match(first) or VERSION_TITLE.match(first):
        return None
    match = CONVENTIONAL_CHANGE_TITLE.match(first)
    if match is None:
        return None
    kind = match.group("kind").lower()
    if kind not in USER_FACING_CHANGE_KINDS:
        return None
    text = match.group("text").strip()
    pr = ""
    pr_match = TRAILING_PR_REFERENCE.search(text)
    if pr_match is not None:
        pr = pr_match.group(1)
        text = text[: pr_match.start()].rstrip()
    text = truncate_change_text(text)
    if not text:
        return None
    return ChangeEntry(kind=kind, text=text, pr=pr)


def _coerce_change(item: ChangeEntry | str) -> ChangeEntry | None:
    """把新的 ChangeEntry 或旧调用传入的字符串统一为 ChangeEntry；剔除内部类条目。"""
    if isinstance(item, ChangeEntry):
        text = truncate_change_text(item.text)
        if not text:
            return None
        return ChangeEntry(kind=item.kind, text=text, pr=item.pr)
    text = str(item).strip()
    if not text:
        return None
    parsed = parse_user_change(text)
    if parsed is not None:
        return parsed
    first = text.splitlines()[0].strip()
    if MERGE_COMMIT_TITLE.match(first) or VERSION_TITLE.match(first):
        return None
    conventional = CONVENTIONAL_CHANGE_TITLE.match(first)
    if conventional is not None and (
        conventional.group("kind").lower() in EXCLUDED_CHANGE_KINDS
    ):
        return None
    if first.startswith("其余提交见 "):
        return ChangeEntry(kind="more", text=truncate_change_text(first))
    return ChangeEntry(kind="note", text=truncate_change_text(first))


def collect_changes(
    repo: str,
    head_sha: str,
    semver: str,
    *,
    max_entries: int = MAX_CHANGE_ENTRIES,
) -> list[ChangeEntry]:
    """列出上一正式版 tag 到本提交的用户向变更；失败只影响说明文本。

    仅保留 feat/fix/perf/refactor 前缀的提交，剔除 Merge/chore/docs/test/ci/style/
    build/release 与版本号类；按 PR 编号与标题去重，去掉 conventional 前缀与 scope
    并限长；最多 max_entries 条，超出或 API 截断时追加提交历史链接。
    """
    try:
        result = run_command(
            [
                "gh",
                "api",
                f"repos/{repo}/tags?per_page=100",
                "--paginate",
                "--jq",
                ".[].name",
            ]
        )
        tags = [line.strip() for line in result.stdout.splitlines() if line.strip()]
        previous = find_previous_version_tag(tags, semver)
        if previous:
            compare = gh_json("api", f"repos/{repo}/compare/{previous}...{head_sha}?per_page=100")
            commits = compare.get("commits") or []
            total = int(compare.get("total_commits") or len(commits))
        else:
            commits = gh_json("api", f"repos/{repo}/commits?sha={head_sha}&per_page=30")
            total = len(commits)
        entries: list[ChangeEntry] = []
        seen_titles: set[str] = set()
        seen_prs: set[str] = set()
        for commit in commits:
            message = str((commit.get("commit") or {}).get("message") or "")
            entry = parse_user_change(message)
            if entry is None:
                continue
            title_key = re.sub(r"\s+", " ", entry.text).strip().lower()
            if title_key in seen_titles or (entry.pr and entry.pr in seen_prs):
                continue
            seen_titles.add(title_key)
            if entry.pr:
                seen_prs.add(entry.pr)
            entries.append(entry)
        truncated = total > len(commits) or len(entries) > max_entries
        entries = entries[: max(0, max_entries)]
        if truncated:
            if previous:
                link = f"https://github.com/{repo}/compare/{previous}...{head_sha}"
            else:
                link = f"https://github.com/{repo}/commits/{head_sha}"
            entries.append(ChangeEntry(kind="more", text=f"其余提交见 [提交历史]({link})"))
        return entries
    except ReleaseError as error:
        print(f"::warning::无法读取变更列表，发布说明只列出构建信息：{error}")
        return []


def group_user_changes(
    changes: Iterable[ChangeEntry | str] | None,
    *,
    max_highlights: int = MAX_HIGHLIGHT_ENTRIES,
    max_updates: int = MAX_UPDATE_ENTRIES,
    max_fixes: int = MAX_FIX_ENTRIES,
    max_total: int = MAX_HIGHLIGHT_ENTRIES + MAX_UPDATE_ENTRIES + MAX_FIX_ENTRIES,
) -> tuple[list[str], list[str], list[str], list[str]]:
    """把变更条目分成 (亮点, 更新内容, 修复, 附加说明)。

    亮点从 feat 中按顺序取最多 max_highlights 条；其余 feat 与 perf/refactor 进入
    更新内容（最多 max_updates 条）；fix 进入修复（最多 max_fixes 条）；总条目不超过
    max_total。旧调用传入的无前缀字符串按「更新内容」呈现；more 原样作为附加说明。
    """
    highlights: list[str] = []
    updates: list[str] = []
    fixes: list[str] = []
    extras: list[str] = []
    seen_titles: set[str] = set()
    seen_prs: set[str] = set()
    highlight_quota = max(0, max_highlights)
    update_quota = max(0, max_updates)
    fix_quota = max(0, max_fixes)
    for raw in changes or ():
        entry = _coerce_change(raw)
        if entry is None:
            continue
        if entry.kind == "more":
            extras.append(entry.text)
            continue
        title_key = re.sub(r"\s+", " ", entry.text).strip().lower()
        if not title_key or title_key in seen_titles:
            continue
        if entry.pr and entry.pr in seen_prs:
            continue
        seen_titles.add(title_key)
        if entry.pr:
            seen_prs.add(entry.pr)
        if entry.kind == "feat":
            if highlight_quota > 0:
                highlights.append(entry.text)
                highlight_quota -= 1
            elif len(updates) < update_quota:
                updates.append(entry.text)
        elif entry.kind == "fix":
            if len(fixes) < fix_quota:
                fixes.append(entry.text)
        elif entry.kind in ("perf", "refactor", "note"):
            if len(updates) < update_quota:
                updates.append(entry.text)
    while len(highlights) + len(updates) + len(fixes) > max(0, max_total):
        if fixes:
            fixes.pop()
        elif updates:
            updates.pop()
        elif highlights:
            highlights.pop()
        else:
            break
    return highlights, updates, fixes, extras


def macos_install_hint_lines() -> list[str]:
    """未签名 macOS 包的安装提示段落（render_notes 与已存在 Release 说明补全共用）。"""
    return [
        "**macOS 安装包（未签名）**：`legado-cross-macos-universal.zip` 解压后为 "
        "`legado_cross.app`，因未配置 Apple 开发者证书未做签名公证。首次打开请右键点击 "
        "App 选择「打开」；若提示无法验证开发者或已损坏，在终端执行 "
        "`xattr -cr /Applications/legado_cross.app`（或指向解压后 app 的实际路径）后重试。",
        "",
    ]


def ios_install_hint_lines() -> list[str]:
    """未签名 iOS IPA 的安装提示段落（render_notes 与已存在 Release 说明补全共用）。"""
    return [
        "**iOS 安装包（未签名 IPA，需重签安装）**：`legado-cross-ios.ipa` 为未签名构建，"
        "iPhone 无法直接安装。请下载后用 AltStore、Sideloadly 或爱思助手等自签工具，"
        "使用你自己的 Apple ID（免费 Apple ID 即可，无需付费开发者账号）给 IPA 签名后安装；"
        "免费 Apple ID 签名有效期为 7 天，到期重签即可。",
        "",
    ]


def install_hint_lines(*, unsigned_macos: bool = False, unsigned_ios: bool = False) -> list[str]:
    lines: list[str] = []
    if unsigned_macos:
        lines.extend(macos_install_hint_lines())
    if unsigned_ios:
        lines.extend(ios_install_hint_lines())
    return lines


def render_notes(
    *,
    semver: str,
    version_full: str,
    run_id: str,
    run_url: str,
    head_sha: str,
    changes: Iterable[ChangeEntry | str] | None,
    verification: str,
    selected_platforms: tuple[str, ...] | list[str] | None = None,
    unsigned_macos: bool = False,
    unsigned_ios: bool = False,
) -> str:
    keys = (
        set(selected_platforms)
        if selected_platforms
        else {platform.key for platform in CORE_PLATFORMS}
    )
    has_macos = "macos" in keys
    has_ios = "ios" in keys
    platform_count = len(keys)
    count_cn = CN_COUNT.get(platform_count, str(platform_count))
    platform_names = " / ".join(
        PLATFORM_LABELS[platform.key] for platform in ALL_PLATFORMS if platform.key in keys
    )
    lines = [
        f"<!-- legado-cross-version: {version_full} -->",
        "",
        f"# {APP_NAME} {semver}",
        "",
        "本版由 `.github/workflows/release-auto.yml` 在 main 分支「自动构建」成功后自动创建（Latest Release）。",
        "",
        f"本次发布平台：**{platform_names}**。",
        "",
    ]
    if platform_count < len(ALL_PLATFORMS):
        lines.extend(["其余平台本次未改动、未重发（可通过对应已有版本获取）。", ""])
    highlights, updates, fixes, extras = group_user_changes(changes)
    lines.extend(["## 本版更新", ""])
    sections = [
        ("### 亮点", highlights),
        ("### 更新内容", updates),
        ("### 修复", fixes),
    ]
    rendered_sections = [(heading, items) for heading, items in sections if items]
    for index, (heading, items) in enumerate(rendered_sections):
        if index > 0:
            lines.append("")
        lines.extend([heading, ""])
        lines.extend(f"- {item}" for item in items)
    if extras:
        if rendered_sections:
            lines.append("")
        lines.extend(f"- {extra}" for extra in extras)
    if not rendered_sections and not extras:
        lines.append("- 本次发布的提交列表见构建运行链接。")
    lines.append("")
    lines.extend(
        [
            "## 下载资产",
            "",
            "| 资产 | 说明 |",
            "| --- | --- |",
        ]
    )
    if "android" in keys:
        lines.append("| `legado-cross-android.apk` | Android（正式签名） |")
    if "windows" in keys:
        lines.append("| `legado-cross-windows-x64.zip` | Windows x64（解压即用） |")
    if "linux" in keys:
        lines.append("| `legado-cross-linux-x64.tar.gz` | Linux x64 |")
    if has_macos:
        detail = "未签名，首次打开需手动允许" if unsigned_macos else "Developer ID 签名并公证"
        lines.append(f"| `{MACOS_ASSET}` | macOS Universal（{detail}） |")
    if has_ios:
        detail = "未签名 IPA，需自签后安装" if unsigned_ios else "已签名 IPA"
        lines.append(f"| `{IOS_ASSET}` | iOS（{detail}） |")
    lines.extend(
        [
            f"| `SHA256SUMS.txt` | 上述{count_cn}端旧名资产的 SHA-256 |",
            f"| `SHA256SUMS-{semver}.txt` | 带版本号副本的 SHA-256 |",
            "",
        ]
    )
    copy_names = [
        f"`{platform.copy_name.format(version=semver)}`"
        for platform in ALL_PLATFORMS
        if platform.key in keys
    ]
    lines.extend(
        [
            f"带版本号副本（与旧名逐字节相同）：{'、'.join(copy_names)}。"
            "下载后可用 `sha256sum -c SHA256SUMS.txt` 校验。",
            "",
        ]
    )
    if (has_macos and unsigned_macos) or (has_ios and unsigned_ios):
        lines.extend(["## 安装提示", ""])
        lines.extend(
            install_hint_lines(
                unsigned_macos=has_macos and unsigned_macos,
                unsigned_ios=has_ios and unsigned_ios,
            )
        )
    lines.extend(
        [
            "## 验证说明",
            "",
            f"- 构建来源：自动构建运行 `{run_id}`（{run_url}），提交 `{head_sha}`。",
            "- Android 资产来自 `android-signing` 环境的正式签名附件，不使用调试签名测试附件。",
            f"- 校验：{count_cn}端产物已用实际 SHA-256 核对自带 `SHA256SUMS.txt`；{verification}。",
            "- 校验不一致时工作流直接失败，不会创建 Release。",
            "",
            "## 已知限制",
            "",
            "- iOS 端 App 内更新检查只认 `preview-<7位提交>` tag，本正式版不作为 iOS 更新入口。",
        ]
    )
    if has_macos and unsigned_macos:
        lines.append(
            "- macOS 产物为未签名/未公证构建，仅作测试分发：首次打开需按上方提示手动允许，"
            "正式发行需配置 Developer ID 证书并完成公证。"
        )
    elif has_macos:
        lines.append("- macOS 产物已使用 Developer ID 签名并完成公证。")
    else:
        lines.append("- 本版未包含 macOS 产物（本次构建未选择 macOS 打包）。")
    if has_ios and unsigned_ios:
        lines.append("- iOS 产物为未签名 IPA，无法直接安装，需按上方提示用自签工具签名后安装。")
    elif has_ios:
        lines.append("- iOS 产物为已签名 IPA。")
    lines.append("- 自动发布不修改 `updates/preview.json`；正式版下载入口与说明见仓库文档。")
    lines.append("")
    return "\n".join(lines)


def fetch_existing_release(repo: str, tag: str) -> dict:
    """读取已存在 Release 的 JSON（含 id、assets、body）。"""
    payload = gh_json("api", f"repos/{repo}/releases/tags/{tag}")
    if not isinstance(payload, dict):
        raise ReleaseError(f"读取已存在 Release {tag} 失败：gh api 返回的不是 JSON 对象")
    return payload


def release_asset_names(release_payload: dict) -> set[str]:
    assets = release_payload.get("assets") or []
    if not isinstance(assets, list):
        raise ReleaseError("已存在 Release 的 assets 字段格式异常，无法判断缺失资产")
    return {
        str(asset.get("name"))
        for asset in assets
        if isinstance(asset, dict) and asset.get("name")
    }


def pending_extra_platforms(
    artifacts: list[dict], existing_names: set[str], version_full: str, semver: str
) -> list[Platform]:
    """列出本次构建产出、但已存在 Release 上缺失资产的 macOS/iOS 平台。"""
    names = [str(artifact.get("name") or "") for artifact in artifacts]
    pending: list[Platform] = []
    for platform in EXTRA_PLATFORMS:
        produced = any(
            name.startswith(platform.artifact_prefix) and f"-{version_full}-" in name
            for name in names
        )
        if not produced:
            continue
        expected = (platform.asset, platform.copy_name.format(version=semver))
        if any(name not in existing_names for name in expected):
            pending.append(platform)
    return pending


def read_remote_checksums(repo: str, tag: str, workdir: Path) -> dict[str, str]:
    """读取已存在 Release 上的 SHA256SUMS.txt；没有该文件时返回空字典。"""
    directory = workdir / "existing-checksums"
    directory.mkdir(parents=True, exist_ok=True)
    result = run_command(
        [
            "gh",
            "release",
            "download",
            tag,
            "--repo",
            repo,
            "-p",
            CHECKSUM_NAME,
            "--dir",
            str(directory),
            "--clobber",
        ],
        check=False,
    )
    path = directory / CHECKSUM_NAME
    if result.returncode != 0 or not path.is_file():
        print(f"::notice::已存在 Release {tag} 上没有 {CHECKSUM_NAME}，按空校验清单合并。")
        return {}
    return parse_checksums(path.read_text(encoding="utf-8-sig"), CHECKSUM_NAME)


def update_backfill_notes(
    *,
    repo: str,
    tag: str,
    existing_release: dict,
    unsigned_macos: bool,
    unsigned_ios: bool,
    workdir: Path,
    platforms: tuple[Platform, ...] | list[Platform] = (),
    semver: str = "",
    head_sha: str = "",
) -> None:
    """把「本次更新平台」与未签名安装提示追加到已存在 Release 说明末尾。

    不覆盖原正文，重复内容不重复追加（去重）。
    """
    body = str(existing_release.get("body") or "")
    hint_lines: list[str] = []
    if unsigned_macos and "xattr -cr" not in body:
        hint_lines.extend(macos_install_hint_lines())
    if unsigned_ios and "AltStore" not in body:
        hint_lines.extend(ios_install_hint_lines())

    update_lines: list[str] = []
    if platforms:
        names = " / ".join(PLATFORM_LABELS[platform.key] for platform in platforms)
        detail = f"版本 {semver}" if semver else ""
        if head_sha:
            detail = (
                f"{detail}，提交 {head_sha[:10]}" if detail else f"提交 {head_sha[:10]}"
            )
        suffix = f"（{detail}）" if detail else ""
        candidates = [f"本次更新平台：{names}{suffix}。"]
        if len(platforms) < len(ALL_PLATFORMS):
            candidates.append("其余平台本次未改动、未重发（可通过对应已有版本获取）。")
        update_lines = [line for line in candidates if line not in body]
    if not update_lines and not hint_lines:
        return

    section: list[str] = []
    if update_lines:
        section.extend(update_lines + [""])
    if hint_lines:
        section.extend(
            ([] if "## 安装提示" in body else ["## 安装提示", ""]) + hint_lines
        )
    notes_text = body.rstrip("\n") + "\n\n" + "\n".join(section).rstrip("\n") + "\n"
    notes_file = workdir / "release-notes-backfill.md"
    notes_file.write_text(notes_text, encoding="utf-8")
    result = run_command(
        ["gh", "release", "edit", tag, "--repo", repo, "--notes-file", str(notes_file)],
        check=False,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        print(
            f"::warning::更新 {tag} 的 Release 说明失败（退出码 {result.returncode}）：{detail}",
            file=sys.stderr,
        )


def backfill_release(
    *,
    repo: str,
    tag: str,
    semver: str,
    version_full: str,
    groups: dict[str, list[Path]],
    selected: dict[str, Path],
    missing: list[str],
    existing_release: dict,
    root: Path,
    head_sha: str = "",
) -> tuple[str, int, str]:
    """Release 已存在时用本次构建的 selected 平台覆盖上传（--clobber）。

    只覆盖本次实际产出的平台文件，其它平台的远端资产保持原样；`SHA256SUMS.txt`
    在远端已有条目基础上合并本次条目后上传，说明正文追加去重的更新提示。
    """
    if not selected:
        raise SkipRelease("Release 已存在且本次无新构建平台可更新")
    existing_names = release_asset_names(existing_release)
    platforms = [platform for platform in ALL_PLATFORMS if platform.key in selected]

    digests = {
        platform.key: verify_platform_artifact(platform, selected[platform.key])
        for platform in platforms
    }
    verification = verify_merged_checksum(groups, digests, version_full)

    staging = root / "release-assets-backfill"
    staging.mkdir(parents=True, exist_ok=True)
    upload_files: list[Path] = []
    new_entries: dict[str, str] = {}
    unsigned_by_key: dict[str, bool] = {}
    for platform in platforms:
        source = selected[platform.key] / platform.asset
        unsigned_by_key[platform.key] = "-unsigned" in selected[platform.key].name
        for name in (platform.asset, platform.copy_name.format(version=semver)):
            destination = staging / name
            shutil.copyfile(source, destination)
            if sha256_file(destination) != digests[platform.key]:
                raise ReleaseError(f"复制后的产物 SHA-256 发生变化：{destination}")
            upload_files.append(destination)
            new_entries[name] = digests[platform.key]
    if not upload_files:
        raise SkipRelease("Release 已存在且本次无新构建平台可更新")

    entries = read_remote_checksums(repo, tag, root)
    for name, digest in new_entries.items():
        entries[name] = digest
    sums = staging / CHECKSUM_NAME
    sums.write_text(render_checksums(entries), encoding="utf-8")
    upload_files.append(sums)

    upload_command = ["gh", "release", "upload", tag, "--repo", repo, "--clobber"] + [
        str(path) for path in upload_files
    ]
    result = run_command(upload_command, check=False)
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise ReleaseError(
            f"更新 {tag} 的资产失败（退出码 {result.returncode}）：{detail}"
        )

    update_backfill_notes(
        repo=repo,
        tag=tag,
        existing_release=existing_release,
        unsigned_macos=unsigned_by_key.get("macos", False),
        unsigned_ios=unsigned_by_key.get("ios", False),
        workdir=root,
        platforms=platforms,
        semver=semver,
        head_sha=head_sha,
    )

    total_assets = len(existing_names | {path.name for path in upload_files})
    print(
        f"自动更新完成：{tag}（更新 {'、'.join(platform.key for platform in platforms)} 资产）"
    )
    return tag, total_assets, verification


def create_release(
    repo: str,
    tag: str,
    semver: str,
    head_sha: str,
    notes_file: Path,
    assets: list[Path],
    *,
    mark_latest: bool = True,
) -> str:
    command = [
        "gh",
        "release",
        "create",
        "--repo",
        repo,
        "--latest" if mark_latest else "--latest=false",
        "--title",
        f"{APP_NAME} {semver}",
        "--notes-file",
        str(notes_file),
        "--target",
        head_sha,
        tag,
        *[str(path) for path in assets],
    ]
    result = run_command(command, check=False)
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise ReleaseError(f"创建 Release {tag} 失败（退出码 {result.returncode}）：{detail}")
    return (result.stdout or result.stderr).strip()


def release(
    repo: str,
    run_id: str,
    *,
    require_latest_main: bool = False,
    extra_run_id: str | None = None,
) -> tuple[str, int, str]:
    run_id = str(run_id).strip()
    if RUN_ID_PATTERN.fullmatch(run_id) is None:
        raise ReleaseError(f"--run-id 必须为正整数：{run_id!r}")
    extra_run_id = str(extra_run_id).strip() if extra_run_id else None
    if extra_run_id is not None and RUN_ID_PATTERN.fullmatch(extra_run_id) is None:
        raise ReleaseError(f"--extra-run-id 必须为正整数：{extra_run_id!r}")
    run = fetch_run_info(repo, run_id)
    head_sha = validate_run(run_id, run)
    if require_latest_main:
        main_info = gh_json("api", f"repos/{repo}/branches/main")
        latest_main_sha = str((main_info or {}).get("commit", {}).get("sha") or "")
        if latest_main_sha and head_sha.lower() != latest_main_sha.lower():
            raise SkipRelease(
                f"构建提交 {head_sha[:10]} 不是 main 最新提交 {latest_main_sha[:10]}，跳过旧提交发版。"
            )
    run_url = str(run.get("url") or f"https://github.com/{repo}/actions/runs/{run_id}")

    pubspec = fetch_pubspec(repo, head_sha)
    semver, version_full = parse_version(pubspec)
    tag = f"v{semver}"

    existing_release: dict | None = None
    if release_exists(repo, tag):
        # Release 已存在：用本次构建的平台资产覆盖更新，不重建 Release。
        existing_release = fetch_existing_release(repo, tag)
    elif tag_exists(repo, tag):
        raise SkipRelease(f"tag {tag} 已存在但对应 Release 不存在，跳过（需人工处理）。")

    artifacts = list_artifacts(repo, run_id)
    if not artifacts:
        raise SkipRelease("该运行没有 Actions 产物（可能未选择打包平台或只运行了检查）。")

    with tempfile.TemporaryDirectory(prefix="legado-auto-release-") as work:
        root = Path(work)
        download_root = root / "artifacts"
        download_root.mkdir()
        download_artifacts(repo, run_id, download_root)
        groups = scan_artifact_dirs(download_root)
        if extra_run_id is not None:
            extra_root = root / "extra-artifacts"
            extra_root.mkdir()
            download_artifacts(repo, extra_run_id, extra_root)
            groups = merge_artifact_groups(groups, scan_artifact_dirs(extra_root))
        selected, missing = select_release_artifacts(groups, version_full)
        for note in describe_skipped_platforms(groups, selected):
            print(f"::notice::{note}")
        if existing_release is not None:
            if not selected:
                raise SkipRelease("Release 已存在且本次无新构建平台可更新")
            print(
                f"::notice::Release {tag} 已存在，本次更新平台："
                + "、".join(
                    platform.key for platform in ALL_PLATFORMS if platform.key in selected
                )
            )
            return backfill_release(
                repo=repo,
                tag=tag,
                semver=semver,
                version_full=version_full,
                groups=groups,
                selected=selected,
                missing=missing,
                existing_release=existing_release,
                root=root,
                head_sha=head_sha,
            )
        if not selected:
            raise SkipRelease(
                "本次构建没有可发布的正式版安装包（例如纯文档改动未打包或仅有测试附件），跳过发布"
            )
        for platform in EXTRA_PLATFORMS:
            if platform.key not in selected:
                print(
                    f"::notice::本版未包含 {platform.key} 产物（{platform.asset}），"
                    "仅发布已构建的平台。"
                )

        digests = {
            platform.key: verify_platform_artifact(platform, selected[platform.key])
            for platform in ALL_PLATFORMS
            if platform.key in selected
        }
        verification = verify_merged_checksum(groups, digests, version_full)
        assets = stage_release_assets(root / "release-assets", semver, selected, digests)
        changes = collect_changes(repo, head_sha, semver)
        notes = render_notes(
            semver=semver,
            version_full=version_full,
            run_id=run_id,
            run_url=run_url,
            head_sha=head_sha,
            changes=changes,
            verification=verification,
            selected_platforms=tuple(
                platform.key for platform in ALL_PLATFORMS if platform.key in selected
            ),
            unsigned_macos="macos" in selected and "-unsigned" in selected["macos"].name,
            unsigned_ios="ios" in selected and "-unsigned" in selected["ios"].name,
        )
        notes_file = root / "release-notes.md"
        notes_file.write_text(notes, encoding="utf-8")
        latest_result = run_command(
            ["gh", "api", f"repos/{repo}/releases/latest", "--jq", ".tag_name"],
            check=False,
        )
        mark_latest = True
        if latest_result.returncode == 0:
            latest_tag = (latest_result.stdout or "").strip()
            latest_match = VERSION_TAG.match(latest_tag)
            if latest_match is not None:
                latest_version = tuple(int(part) for part in latest_match.groups())
                current_version = tuple(int(part) for part in semver.split("."))
                if latest_version > current_version:
                    mark_latest = False
                    print(
                        f"::notice::远端 Latest 已是 {latest_tag}，本次补发 {tag} 不设为 Latest。"
                    )
        result = create_release(
            repo, tag, semver, head_sha, notes_file, assets, mark_latest=mark_latest
        )
        print(result)
        print(f"自动发布完成：{tag}（版本 {version_full}），{len(assets)} 个资产。")
        return tag, len(assets), verification


def write_step_summary(markdown: str) -> None:
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    try:
        with open(summary_path, "a", encoding="utf-8") as handle:
            handle.write(markdown)
    except OSError as error:
        print(f"::warning::无法写入 GITHUB_STEP_SUMMARY：{error}")


def write_github_output(**values: str) -> None:
    """把 step 输出写入 $GITHUB_OUTPUT，供后续 docs-sync job 判断。"""
    output_path = os.environ.get("GITHUB_OUTPUT")
    if not output_path:
        return
    try:
        with open(output_path, "a", encoding="utf-8") as handle:
            for key, value in values.items():
                handle.write(f"{key}={value}\n")
    except OSError as error:
        print(f"::warning::无法写入 GITHUB_OUTPUT：{error}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", required=True, help="owner/repo，如 Mr-cjf/legado-cross")
    parser.add_argument("--run-id", required=True, help="「自动构建」成功运行的 ID")
    parser.add_argument("--require-latest-main", action="store_true", help="仅允许发布当前 main 最新提交对应的构建（自动发布触发时使用）")
    parser.add_argument(
        "--extra-run-id",
        default=None,
        help="额外运行（自动发布自身）的 ID：其已公证 macOS 附件与合并校验和覆盖「自动构建」运行的对应分组",
    )
    args = parser.parse_args(argv)
    try:
        tag, count, verification = release(
            args.repo,
            args.run_id,
            require_latest_main=args.require_latest_main,
            extra_run_id=args.extra_run_id,
        )
    except SkipRelease as skip:
        print(f"自动发布跳过：{skip}")
        write_github_output(created="false")
        write_step_summary(f"### 自动发布\n\n⏭️ 跳过：{skip}\n")
        return 0
    except ReleaseError as error:
        detail = str(error)
        print(f"::error::{detail.splitlines()[0]}", file=sys.stderr)
        if "\n" in detail:
            print(detail, file=sys.stderr)
        write_github_output(created="false")
        write_step_summary(f"### 自动发布\n\n❌ 失败（未发布）：{detail}\n")
        return 1
    write_github_output(created="true", version=tag)
    write_step_summary(
        f"### 自动发布\n\n✅ 已创建 Release `{tag}`，共 {count} 个资产。\n\n{verification}。\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
