#!/usr/bin/env python3
"""利用 git 提交时间线复用增量编译缓存：回拨未变更文件的 mtime。

`--mark` 在构建成功后把当前 HEAD sha 记录到 <intermediates>/.last-build-sha；
默认模式在构建前读取该记录，把上次构建之后未变更的跟踪文件 mtime 回拨到
2000-01-01（比任何编译产物都旧），让 MSBuild/CMake/Xcode 复用已有编译产物；
变更集合中的文件保持 checkout 的当前 mtime，确保必定重编。
同一提交重跑（无变更文件）时同样回拨全部跟踪文件，避免 checkout 刷新的 mtime
比缓存中的编译产物新而导致全量重编。
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

MARKER_NAME = ".last-build-sha"
OLD_MTIME = 946684800  # 2000-01-01T00:00:00Z
SHA_PATTERN = re.compile(r"^[0-9a-f]{40}$")
SHA256_PATTERN = re.compile(r"^[0-9a-f]{64}$")


def git(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", *args], text=True, capture_output=True, check=False
    )


def current_head() -> str:
    result = git("rev-parse", "HEAD")
    if result.returncode != 0:
        raise RuntimeError((result.stderr or result.stdout).strip() or "git rev-parse HEAD 失败")
    sha = result.stdout.strip()
    if not (SHA_PATTERN.fullmatch(sha) or SHA256_PATTERN.fullmatch(sha)):
        raise RuntimeError(f"无法识别的 HEAD sha：{sha!r}")
    return sha


def mark(intermediates: Path) -> int:
    sha = current_head()
    intermediates.mkdir(parents=True, exist_ok=True)
    marker = intermediates / MARKER_NAME
    marker.write_text(f"{sha}\n", encoding="utf-8")
    print(f"已记录上次构建 sha：{sha} → {marker}")
    return 0


def repository_root() -> Path:
    result = git("rev-parse", "--show-toplevel")
    if result.returncode != 0:
        raise RuntimeError(
            (result.stderr or result.stdout).strip()
            or "git rev-parse --show-toplevel 失败"
        )
    return Path(result.stdout.strip())


def changed_files(last_sha: str) -> set[str] | None:
    """返回上次构建到 HEAD 的变更文件集合；git diff 失败返回 None。"""
    result = git("diff", "--name-only", "-z", f"{last_sha}..HEAD")
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        print(
            f"::warning::git diff {last_sha}..HEAD 失败，跳过 mtime 调整（将全量重编）：{detail}"
        )
        return None
    return {entry for entry in result.stdout.split("\0") if entry}


def tracked_files() -> list[str]:
    result = git("ls-files", "-z")
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        print(f"::warning::git ls-files 失败，跳过 mtime 调整：{detail}")
        return []
    return [entry for entry in result.stdout.split("\0") if entry]


def restore(intermediates: Path) -> int:
    marker = intermediates / MARKER_NAME
    if not marker.is_file():
        print(f"无上次构建记录（{marker}），跳过 mtime 调整")
        return 0
    last_sha = marker.read_text(encoding="utf-8").strip()
    if not (SHA_PATTERN.fullmatch(last_sha) or SHA256_PATTERN.fullmatch(last_sha)):
        print(f"::warning::上次构建记录无效（{last_sha!r}），跳过 mtime 调整")
        return 0
    changed = changed_files(last_sha)
    if changed is None:
        return 0
    repo_root = repository_root()
    adjusted = 0
    for relative in tracked_files():
        if relative in changed:
            continue
        full_path = os.path.join(repo_root, relative)
        if not os.path.exists(full_path):
            continue
        try:
            os.utime(full_path, (OLD_MTIME, OLD_MTIME))
        except OSError as error:
            print(f"::warning::无法回拨 {relative} 的 mtime：{error}")
            continue
        adjusted += 1
    print(
        f"本次变更文件数 {len(changed)}，已将 {adjusted} 个未变更文件 mtime 回拨以复用编译缓存"
    )
    return 0


def configure_stdio() -> None:
    """在 cp1252 等非 UTF-8 控制台下打印中文不抛 UnicodeEncodeError：重配置标准流为 UTF-8。"""
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is None:
            continue
        try:
            reconfigure(encoding="utf-8", errors="replace")
        except (LookupError, ValueError, OSError):
            pass


def main(argv: list[str] | None = None) -> int:
    configure_stdio()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--intermediates", type=Path, required=True, help="增量构建产物目录（缓存恢复根目录）"
    )
    parser.add_argument(
        "--mark", action="store_true", help="构建成功后记录当前 HEAD sha"
    )
    args = parser.parse_args(argv)
    try:
        if args.mark:
            return mark(args.intermediates)
        return restore(args.intermediates)
    except (OSError, RuntimeError) as error:
        print(f"::warning::mtime 处理失败：{error}", file=sys.stderr)
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
