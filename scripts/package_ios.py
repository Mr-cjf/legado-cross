#!/usr/bin/env python3
"""Package an iOS Runner.app (or an existing .ipa) into legado-cross-ios.ipa.

纯标准库实现，Python 3.10+。优先调用系统 zip（保留符号链接与 Unix 权限位），
系统缺少 zip 时回退到 zipfile 手动写入并设置 external_attr 保留权限位。
"""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ARCHIVE_NAME = "legado-cross-ios.ipa"
CHECKSUM_NAME = "SHA256SUMS.txt"
PAYLOAD_DIR = "Payload"
APP_BUNDLE_NAME = "Runner.app"
ZIP_TIMESTAMP = (1980, 1, 1, 0, 0, 0)
ZIP_UNIX_SYSTEM = 3


class PackageError(RuntimeError):
    """打包失败。"""


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def find_zip_command() -> str | None:
    for candidate in ("/usr/bin/zip",):
        if Path(candidate).is_file() and os.access(candidate, os.X_OK):
            return candidate
    return shutil.which("zip")


def validate_app_dir(app_dir: Path) -> Path:
    if not app_dir.is_dir():
        raise PackageError(f"--app-dir 不是目录：{app_dir}")
    if not any(app_dir.iterdir()):
        raise PackageError(f"--app-dir 为空目录：{app_dir}")
    return app_dir


def zip_with_system_zip(zip_bin: str, payload_root: Path, destination: Path) -> None:
    result = subprocess.run(
        [zip_bin, "-r", "-q", "-y", str(destination.resolve()), PAYLOAD_DIR],
        cwd=str(payload_root),
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise PackageError(f"zip 命令失败（退出码 {result.returncode}）：{detail}")


def zip_with_zipfile(payload_root: Path, destination: Path) -> None:
    with ZipFile(destination, "x") as archive:
        for root, dirs, files in os.walk(payload_root, followlinks=False):
            dirs.sort()
            files.sort()
            current = Path(root)
            relative_root = current.relative_to(payload_root)
            for name in dirs + files:
                path = current / name
                member = (relative_root / name).as_posix()
                info_stat = path.lstat()
                entry = ZipInfo(member, date_time=ZIP_TIMESTAMP)
                entry.create_system = ZIP_UNIX_SYSTEM
                entry.compress_type = ZIP_DEFLATED
                if stat.S_ISLNK(info_stat.st_mode):
                    entry.external_attr = ((stat.S_IFLNK | 0o777) & 0xFFFF) << 16
                    archive.writestr(entry, os.readlink(path).encode("utf-8"))
                elif stat.S_ISDIR(info_stat.st_mode):
                    entry.external_attr = (
                        (stat.S_IFDIR | (stat.S_IMODE(info_stat.st_mode) or 0o755)) & 0xFFFF
                    ) << 16
                    archive.writestr(entry, b"")
                elif stat.S_ISREG(info_stat.st_mode):
                    mode = stat.S_IMODE(info_stat.st_mode)
                    entry.external_attr = ((stat.S_IFREG | mode) & 0xFFFF) << 16
                    entry.file_size = info_stat.st_size
                    with path.open("rb") as source, archive.open(entry, "w") as output:
                        shutil.copyfileobj(source, output)
                else:
                    raise PackageError(f"不支持的文件类型：{member}")


def build_ipa_from_app_dir(app_dir: Path, staged_archive: Path) -> None:
    validate_app_dir(app_dir)
    with tempfile.TemporaryDirectory(prefix="legado-ios-payload-") as work:
        payload_root = Path(work)
        payload = payload_root / PAYLOAD_DIR
        payload.mkdir(parents=True, exist_ok=True)
        shutil.copytree(app_dir, payload / APP_BUNDLE_NAME, symlinks=True)
        zip_bin = find_zip_command()
        if zip_bin:
            zip_with_system_zip(zip_bin, payload_root, staged_archive)
        else:
            print("::notice::系统缺少 zip 命令，回退到 Python zipfile 打包（保留权限位）。")
            zip_with_zipfile(payload_root, staged_archive)


def locate_ipa(ipa: Path) -> Path:
    if not ipa.is_file() or ipa.is_symlink():
        raise PackageError(f"--ipa 不是文件：{ipa}")
    if ipa.stat().st_size == 0:
        raise PackageError(f"--ipa 文件为空：{ipa}")
    return ipa


def package(
    output: Path,
    *,
    app_dir: Path | None = None,
    ipa: Path | None = None,
    unsigned: bool = False,
) -> Path:
    if (app_dir is None) == (ipa is None):
        raise PackageError("必须且只能指定 --app-dir 或 --ipa 之一。")
    output.mkdir(parents=True, exist_ok=True)
    archive_path = output / ARCHIVE_NAME
    checksum_path = output / CHECKSUM_NAME
    for destination in (archive_path, checksum_path):
        if os.path.lexists(destination):
            raise PackageError(f"输出文件已存在：{destination}")

    with tempfile.TemporaryDirectory(prefix=".legado-ios-package-", dir=output) as staging:
        staged_archive = Path(staging) / ARCHIVE_NAME
        if ipa is not None:
            source = locate_ipa(ipa)
            shutil.copyfile(source, staged_archive)
        else:
            assert app_dir is not None
            build_ipa_from_app_dir(app_dir, staged_archive)
        if staged_archive.stat().st_size == 0:
            raise PackageError(f"打包结果为空：{staged_archive.name}")
        digest = sha256_file(staged_archive)
        staged_checksum = Path(staging) / CHECKSUM_NAME
        staged_checksum.write_bytes(
            f"{digest}  {ARCHIVE_NAME}\n".encode("ascii")
        )
        os.replace(staged_archive, archive_path)
        os.replace(staged_checksum, checksum_path)
    return archive_path


def write_github_output(unsigned: bool) -> None:
    output_path = os.environ.get("GITHUB_OUTPUT")
    if not output_path:
        return
    try:
        with open(output_path, "a", encoding="utf-8") as handle:
            handle.write(f"unsigned={'true' if unsigned else 'false'}\n")
    except OSError as error:
        print(f"::warning::无法写入 GITHUB_OUTPUT：{error}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app-dir", type=Path, default=None, help="Runner.app 目录路径")
    parser.add_argument("--ipa", type=Path, default=None, help="已构建好的 .ipa 路径")
    parser.add_argument("--output", type=Path, required=True, help="输出目录")
    parser.add_argument("--unsigned", action="store_true", help="标记为未签名构建")
    args = parser.parse_args(argv)
    try:
        archive = package(
            args.output, app_dir=args.app_dir, ipa=args.ipa, unsigned=args.unsigned
        )
    except (OSError, ValueError, PackageError, RuntimeError) as error:
        print(f"{parser.prog}: {error}", file=sys.stderr)
        return 1
    checksum = args.output / CHECKSUM_NAME
    print(f"iOS 产物：{archive}")
    print(f"大小：{archive.stat().st_size} 字节")
    print(f"SHA-256：{sha256_file(archive)}")
    print(f"校验和：{checksum}")
    write_github_output(args.unsigned)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
