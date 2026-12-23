#!/usr/bin/env python3
"""把 Android 手机伴侣脚本打包成可传到手机上的 zip（Python 3.10+，仅标准库）。

用法（在仓库任意目录执行）::

    python3 scripts/dsh/package_mobile_companion.py
    python3 scripts/dsh/package_mobile_companion.py --output /path/to/legado-dsh-mobile.zip

默认输出仓库忽略的 ``build/legado-dsh-mobile.zip``。包内只有一个
``legado-dsh-mobile/`` 目录，成员是固定的白名单（不递归目录、不跟随符号链接）：

* ``mobile_runtime.py``（来自 ``scripts/dsh/mobile_runtime.py``）
* ``mobile_bridge.py``（来自 ``scripts/dsh/mobile_bridge.py``）
* ``LICENSE``
* ``android-dsh.md``（来自 ``docs/android-dsh.md``）
* ``THIRD_PARTY_NOTICES.md``（可选，存在时包含）

重复打包结果逐字节一致（固定时间戳、权限、成员顺序和压缩参数）。目标位置若
已有本工具生成的包（通过 zip 注释标记识别）会被原子替换；若是其它文件则拒绝
覆盖，除非显式加 ``--force``。
"""

from __future__ import annotations

import argparse
import os
import stat
import sys
import tempfile
import zipfile
from pathlib import Path

PACKAGE_DIR = "legado-dsh-mobile"
PACKAGE_MARKER = b"legado-dsh-mobile companion package format 1\n"
FIXED_DATE = (1980, 1, 1, 0, 0, 0)
FILE_MODE = 0o644

REQUIRED_MEMBERS = (
    ("mobile_runtime.py", "scripts/dsh/mobile_runtime.py"),
    ("mobile_bridge.py", "scripts/dsh/mobile_bridge.py"),
    ("LICENSE", "LICENSE"),
    ("android-dsh.md", "docs/android-dsh.md"),
)
OPTIONAL_MEMBERS = (
    ("THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.md"),
)


class PackageError(Exception):
    """打包失败（源文件缺失/不是普通文件，或目标不允许覆盖）。"""


def default_repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def default_output(root: Path) -> Path:
    return Path(root) / "build" / "legado-dsh-mobile.zip"


def _read_regular_file(path: Path) -> bytes:
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise PackageError(f"缺少必需文件: {path}") from exc
    if stat.S_ISLNK(st.st_mode):
        raise PackageError(f"拒绝跟随符号链接: {path}")
    if not stat.S_ISREG(st.st_mode):
        raise PackageError(f"不是普通文件: {path}")
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as exc:
        raise PackageError(f"无法读取文件: {path}") from exc
    try:
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode):
            raise PackageError(f"不是普通文件: {path}")
        with os.fdopen(fd, "rb") as fh:
            fd = -1
            return fh.read()
    finally:
        if fd != -1:
            os.close(fd)


def collect_members(root: Path) -> list[tuple[str, bytes]]:
    root = Path(root)
    entries: list[tuple[str, bytes]] = []
    for arcname, rel in REQUIRED_MEMBERS:
        entries.append((arcname, _read_regular_file(root / rel)))
    for arcname, rel in OPTIONAL_MEMBERS:
        path = root / rel
        if os.path.lexists(path):
            entries.append((arcname, _read_regular_file(path)))
    return entries


def _is_own_package(path: Path) -> bool:
    try:
        with zipfile.ZipFile(path, "r") as zf:
            return zf.comment == PACKAGE_MARKER
    except (OSError, zipfile.BadZipFile, ValueError):
        return False


def _check_destination(output: Path, *, force: bool) -> None:
    if not os.path.lexists(output):
        return
    st = os.lstat(output)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise PackageError(f"输出路径不是普通文件，拒绝覆盖: {output}")
    if not force and not _is_own_package(output):
        raise PackageError(
            f"输出文件已存在且不是本工具生成的包，未覆盖: {output}；"
            "请换一个 --output 路径，或确认后加 --force"
        )


def build_package(root: Path, output: Path, *, force: bool = False) -> list[str]:
    """按白名单生成 zip 并原子放到 output，返回包内成员路径列表。"""
    root = Path(root)
    output = Path(output)
    entries = collect_members(root)
    output.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=output.name + ".", suffix=".tmp", dir=str(output.parent)
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as raw:
            with zipfile.ZipFile(
                raw, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9
            ) as zf:
                zf.comment = PACKAGE_MARKER
                for arcname, data in entries:
                    info = zipfile.ZipInfo(
                        f"{PACKAGE_DIR}/{arcname}", date_time=FIXED_DATE
                    )
                    info.compress_type = zipfile.ZIP_DEFLATED
                    info.create_system = 3
                    info.external_attr = (stat.S_IFREG | FILE_MODE) << 16
                    zf.writestr(
                        info,
                        data,
                        compress_type=zipfile.ZIP_DEFLATED,
                        compresslevel=9,
                    )
            raw.flush()
            os.fsync(raw.fileno())
        _check_destination(output, force=force)
        os.replace(tmp_path, output)
    except BaseException:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise
    return [f"{PACKAGE_DIR}/{arcname}" for arcname, _ in entries]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="把手机伴侣脚本打成 legado-dsh-mobile.zip（仅白名单文件）"
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="输出 zip 路径（默认仓库 build/legado-dsh-mobile.zip）",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="目标已存在且不是本工具生成的包时仍覆盖",
    )
    args = parser.parse_args(argv)
    root = default_repo_root()
    output = args.output if args.output is not None else default_output(root)
    try:
        members = build_package(root, output, force=args.force)
    except PackageError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 1
    print(f"已生成: {output}")
    for member in members:
        print(f"  {member}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
