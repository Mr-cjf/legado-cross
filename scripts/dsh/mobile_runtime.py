#!/usr/bin/env python3
"""legado-cross 移动端 dsh runtime 管理器（Termux Ubuntu，Python 3.10+，纯标准库）。

管理 ``root/runtimes/<runtimeVersion>`` 以及持久化的 current / previous 状态：

* ``MobileRuntime(root).stage(release)``   下载前先从官方 PyPI 版本元数据独立核对包（包名/版本/
  未撤回/许可/文件名/大小/SHA-256/下载 URL 与调用方 release 完全一致，而非只信任调用方），
  再下载并校验官方 Linux wheel，解包到临时目录，校验通过后原子落盘为
  ``runtimes/<runtimeVersion>``（不激活、不改动已有旧版）。目录已存在时按官方摘要 + 整树校验复用，
  该复用路径不联网（首次落盘前已按官方元数据核对）。
* ``MobileRuntime(root).activate(version)`` 切换前先完整校验（哈希 + ``--version`` 探针），
  通过后原子更新 ``root/state.json``。
* ``MobileRuntime(root).rollback()``        回退到 previous，无 previous 或 previous 校验失败时抛错
  （不改动 current / state）；current 目录损坏但 previous 可通过校验时可用于恢复。
* ``MobileRuntime(root).executable(version)`` 仅返回已校验的已安装版本可执行文件路径。

状态持久化与恢复：每次状态切换原子写入 ``root/state.json`` 与同内容的备份 ``root/state.json.bak``
（先备份后主文件，备份永不落后于主文件，rollback 后即使主文件损坏也只会恢复到已回退的状态）。
``state.json`` 缺失视为未配置；``state.json`` 不可解析/损坏时自动从 ``state.json.bak`` 恢复；
备份也不可用时把损坏文件改名归档为 ``root/state.json.corrupt-<UTC 时间戳>`` 并视为未配置
（current/previous 为 None），不会锁死 current()/previous()/rollback()/stage()/activate()，
之后可重新 ``install`` 或 ``stage`` + ``activate``。人工恢复方式：删除 ``state.json``（及失效备份）
即回到未配置状态，已校验的已安装目录不受影响。

独立命令::

    python3 mobile_runtime.py install [--root path]

首装固定为官方 PyPI ``deepseek-harness-runtime-bin==0.3.0rc2``（两种 Linux 架构的 wheel
SHA-256 / 大小 / URL 已从官方元数据核对并固定在本文件 ``BASELINE`` 中）。本脚本不自动升级，
后续版本由 App 下发 release 字典调用 ``stage`` / ``activate``。
"""

from __future__ import annotations

import argparse
import base64
import binascii
import csv
import hashlib
import io
import json
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

PLATFORM = "linux"
PACKAGE_NAME = "deepseek-harness-runtime-bin"
LICENSE_EXPRESSION = "MIT"
PYPI_HOST = "pypi.org"
FILES_HOST = "files.pythonhosted.org"
# 官方 PyPI 版本元数据地址（stage 独立核对每个版本，不信任调用方传入的摘要）。
PYPI_JSON_URL_TEMPLATE = (
    "https://pypi.org/pypi/deepseek-harness-runtime-bin/{distribution}/json"
)
PYPI_BASELINE_JSON_URL = PYPI_JSON_URL_TEMPLATE.format(distribution="0.3.0rc2")

# 首装基线（官方 PyPI 元数据 2026-12-23 核对：info.version=0.3.0rc2, yanked=false,
# license_expression=MIT, requires_python=>=3.10；两架构 wheel 未撤回）。
BASELINE: dict[str, Any] = {
    "runtimeVersion": "0.3.0-rc.2",
    "distributionVersion": "0.3.0rc2",
    "archs": {
        "x64": {
            "wheel": "deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl",
            "uri": "https://files.pythonhosted.org/packages/d7/8d/034bc821889eb3e968c095313e6328450337c910391fef5f91fcd2e13e57/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl",
            "sizeBytes": 101623730,
            "sha256": "3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6",
            "entry": {
                "path": "deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-x64",
                "sha256": "1bbf9f4e00f6abe8a5de820f6c8490bc334fff5ab5f923dd77e9670dd7a08afc",
            },
            "ripgrep": {
                "path": "deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-x64-rg",
                "sha256": "193906679498de4d939345b937fa24e0e69a03c244bd70c859f5e41232713f21",
            },
        },
        "arm64": {
            "wheel": "deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_aarch64.whl",
            "uri": "https://files.pythonhosted.org/packages/00/31/da1da50dc43c6935ce659be36f25bdb8839db622559ac8abe1e95bf4ff5e/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_aarch64.whl",
            "sizeBytes": 103499228,
            "sha256": "b6225ac93026a9ca7099cf0b16a14334d1204f22bf60c51b7424cf880d118361",
            "entry": {
                "path": "deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-arm64",
                "sha256": "aed820b4d215d3fce0609108fbdada7be5170eb9564a847a76b5c85e496488bf",
            },
            "ripgrep": {
                "path": "deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-arm64-rg",
                "sha256": "e152ea689d6e8420357e592f0d8253b96476c164118ca3e6e13074fa1705ddda",
            },
        },
    },
}

RELEASE_KEYS = frozenset(
    {
        "runtimeVersion",
        "distributionVersion",
        "platform",
        "arch",
        "uri",
        "sizeBytes",
        "sha256",
    }
)

MAX_WHEEL_BYTES = 256 * 1024 * 1024
MAX_UNPACKED_BYTES = 512 * 1024 * 1024
MAX_SINGLE_FILE_BYTES = 256 * 1024 * 1024
MAX_WHEEL_ENTRIES = 64
MAX_JSON_BYTES = 2 * 1024 * 1024
HTTP_TIMEOUT_SECONDS = 30
DOWNLOAD_DEADLINE_SECONDS = 1800
VERSION_PROBE_TIMEOUT_SECONDS = 20
_READ_CHUNK = 64 * 1024

_STATE_FILE = "state.json"
_STATE_BACKUP_FILE = "state.json.bak"
_STATE_CORRUPT_PREFIX = "state.json.corrupt-"
_INSTALL_META_FILE = "install.json"
_PAYLOAD_DIR = "payload"

_INSTALL_KEYS = frozenset(
    {
        "schemaVersion",
        "runtimeVersion",
        "distributionVersion",
        "platform",
        "arch",
        "uri",
        "sizeBytes",
        "sha256",
        "entry",
        "companions",
        "licenses",
        "files",
        "installedAt",
    }
)

_VERSION_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-rc\.(0|[1-9]\d*))?$")
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
# PyPI 文件存储路径：/packages/<2hex>/<2hex>/<60hex 路径哈希>/<文件名>（路径哈希不是 sha256）。
_PACKAGES_PATH_RE = re.compile(r"^/packages/[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]{60}/[^/]+$")
_MACHINE_ARCH = {
    "x86_64": "x64",
    "amd64": "x64",
    "x64": "x64",
    "aarch64": "arm64",
    "arm64": "arm64",
}
_WHEEL_ARCH_TAG = {"x64": "x86_64", "arm64": "aarch64"}
_SUPPORTED_ARCHS = ("x64", "arm64")


class MobileRuntimeError(RuntimeError):
    """runtime 安装/校验/切换过程中的所有拒绝与失败。"""


def _is_linux() -> bool:
    return sys.platform.startswith("linux")


def _detect_arch() -> str:
    machine = platform.machine().lower()
    arch = _MACHINE_ARCH.get(machine)
    if arch is None:
        raise MobileRuntimeError(f"不支持的 CPU 架构: {platform.machine()!r}（仅支持 x64 / arm64）")
    return arch


@dataclass(frozen=True)
class _Version:
    major: int
    minor: int
    patch: int
    rc: int | None = None

    def _key(self) -> tuple[int, int, int, int, int]:
        # 同一 major.minor.patch 下稳定版高于任意 rc；rc 之间按序号比较。
        return (
            self.major,
            self.minor,
            self.patch,
            0 if self.rc is not None else 1,
            self.rc if self.rc is not None else 0,
        )

    def __lt__(self, other: "_Version") -> bool:
        return self._key() < other._key()

    def __le__(self, other: "_Version") -> bool:
        return self._key() <= other._key()

    def __gt__(self, other: "_Version") -> bool:
        return self._key() > other._key()

    def __ge__(self, other: "_Version") -> bool:
        return self._key() >= other._key()

    def distribution_version(self) -> str:
        base = f"{self.major}.{self.minor}.{self.patch}"
        return base if self.rc is None else f"{base}rc{self.rc}"


def _parse_version(value: Any, what: str = "runtimeVersion") -> _Version:
    if not isinstance(value, str):
        raise MobileRuntimeError(f"{what} 必须是字符串")
    match = _VERSION_RE.fullmatch(value)
    if not match:
        raise MobileRuntimeError(f"{what} 格式非法: {value!r}（应为 0.3.0-rc.2 或 0.4.0 形式）")
    major, minor, patch, rc = match.groups()
    return _Version(int(major), int(minor), int(patch), None if rc is None else int(rc))


def _expected_wheel_filename(distribution_version: str, arch: str) -> str:
    tag = _WHEEL_ARCH_TAG[arch]
    return (
        f"deepseek_harness_runtime_bin-{distribution_version}"
        f"-py3-none-manylinux_2_28_{tag}.whl"
    )


def _expected_files(distribution_version: str, arch: str) -> tuple[frozenset[str], str, str, str]:
    dist = f"deepseek_harness_runtime_bin-{distribution_version}.dist-info"
    exe = f"deepseek_harness_runtime/runtime/deepseek-harness-sdk-runtime-linux-{arch}"
    req = f"{exe}-rg"
    files = frozenset(
        {
            "deepseek_harness_runtime/__init__.py",
            "deepseek_harness_runtime/_resources.py",
            "deepseek_harness_runtime/deepseek-harness-runtime.json",
            exe,
            req,
            f"deepseek_harness_runtime/runtime/linux-{arch}/downloads.json",
            f"{dist}/METADATA",
            f"{dist}/WHEEL",
            f"{dist}/entry_points.txt",
            f"{dist}/RECORD",
            f"{dist}/licenses/LICENSE",
            f"{dist}/licenses/THIRD_PARTY_NOTICES.md",
        }
    )
    return files, exe, req, dist


def _validate_release(release: Any, expected_arch: str) -> dict[str, Any]:
    if not isinstance(release, dict):
        raise MobileRuntimeError("release 必须是 dict")
    keys = set(release.keys())
    if keys != RELEASE_KEYS:
        missing = sorted(RELEASE_KEYS - keys)
        extra = sorted(keys - RELEASE_KEYS)
        raise MobileRuntimeError(f"release 键不匹配（缺少 {missing}，未知 {extra}）")
    for key in ("runtimeVersion", "distributionVersion", "platform", "arch", "uri", "sha256"):
        if not isinstance(release[key], str) or not release[key]:
            raise MobileRuntimeError(f"release.{key} 必须是非空字符串")
    size = release["sizeBytes"]
    if isinstance(size, bool) or not isinstance(size, int):
        raise MobileRuntimeError("release.sizeBytes 必须是整数")
    if size <= 0 or size > MAX_WHEEL_BYTES:
        raise MobileRuntimeError(f"release.sizeBytes 超出允许范围: {size}")
    if release["platform"] != PLATFORM:
        raise MobileRuntimeError(f"不支持的 platform: {release['platform']!r}（仅支持 linux）")
    arch = release["arch"]
    if arch not in _SUPPORTED_ARCHS:
        raise MobileRuntimeError(f"不支持的 arch: {arch!r}")
    if arch != expected_arch:
        raise MobileRuntimeError(f"架构不匹配: release 为 {arch}，当前设备为 {expected_arch}")
    version = _parse_version(release["runtimeVersion"])
    if release["distributionVersion"] != version.distribution_version():
        raise MobileRuntimeError(
            f"distributionVersion {release['distributionVersion']!r} 与 runtimeVersion "
            f"{release['runtimeVersion']!r} 不一致"
        )
    sha = release["sha256"]
    if not _SHA256_RE.fullmatch(sha):
        raise MobileRuntimeError("release.sha256 必须是 64 位小写十六进制")
    filename = _expected_wheel_filename(release["distributionVersion"], arch)
    _validate_release_uri(release["uri"], filename)
    return dict(release)


def _validate_release_uri(uri: str, filename: str) -> None:
    if any(ch in uri for ch in (" ", "\t", "\r", "\n", "\\")):
        raise MobileRuntimeError("release.uri 含非法字符")
    try:
        parts = urllib.parse.urlsplit(uri)
        port = parts.port
    except ValueError as exc:
        raise MobileRuntimeError(f"release.uri 非法: {exc}") from exc
    if parts.scheme != "https":
        raise MobileRuntimeError("release.uri 必须是 https")
    if parts.username is not None or parts.password is not None or port is not None:
        raise MobileRuntimeError("release.uri 不允许携带凭据或端口")
    if parts.netloc != FILES_HOST or parts.hostname != FILES_HOST:
        raise MobileRuntimeError(f"release.uri 仅允许官方源 {FILES_HOST}")
    if parts.query or parts.fragment:
        raise MobileRuntimeError("release.uri 不允许 query/fragment")
    if not _PACKAGES_PATH_RE.fullmatch(parts.path):
        raise MobileRuntimeError("release.uri 路径不符合官方 wheel 下载地址格式")
    # 路径中的 60 位目录哈希仅校验格式；文件名必须与版本/架构完全一致，
    # 文件内容由 release.sizeBytes + release.sha256 校验。
    if parts.path.rsplit("/", 1)[1] != filename:
        raise MobileRuntimeError("release.uri 文件名与版本/架构不一致")


def _scan_tree(root: Path) -> tuple[set[str], set[str]]:
    """递归列出 root 下的普通文件与目录（POSIX 相对路径）；遇到软链接/特殊文件即拒绝。"""
    files: set[str] = set()
    dirs: set[str] = set()

    def visit(path: Path, prefix: str) -> None:
        with os.scandir(path) as entries:
            for entry in entries:
                rel = f"{prefix}{entry.name}"
                st = entry.stat(follow_symlinks=False)
                if stat.S_ISLNK(st.st_mode):
                    raise MobileRuntimeError(f"安装目录含软链接: {rel}")
                if stat.S_ISDIR(st.st_mode):
                    dirs.add(rel)
                    visit(Path(entry.path), rel + "/")
                elif stat.S_ISREG(st.st_mode):
                    files.add(rel)
                else:
                    raise MobileRuntimeError(f"安装目录含特殊文件: {rel}")

    visit(root, "")
    return files, dirs


def _expected_dirs(files: frozenset[str]) -> set[str]:
    dirs: set[str] = set()
    for rel in files:
        parts = rel.split("/")[:-1]
        for index in range(1, len(parts) + 1):
            dirs.add("/".join(parts[:index]))
    return dirs


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: ANN001
        raise MobileRuntimeError(f"禁止重定向（HTTP {code}）")


def _open_url(url: str, timeout: float):
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https":
        raise MobileRuntimeError("只允许 HTTPS 请求")
    opener = urllib.request.build_opener(_NoRedirect())
    request = urllib.request.Request(
        url,
        headers={"User-Agent": "legado-mobile-runtime/1", "Accept": "*/*"},
        method="GET",
    )
    try:
        return opener.open(request, timeout=timeout)
    except MobileRuntimeError:
        raise
    except Exception as exc:  # noqa: BLE001
        raise MobileRuntimeError(f"请求失败: {url}: {exc}") from exc


def _header_int(response: Any, name: str) -> int | None:
    headers = getattr(response, "headers", None)
    if headers is None:
        return None
    raw = headers.get(name)
    if raw is None:
        return None
    try:
        value = int(str(raw).strip())
    except ValueError as exc:
        raise MobileRuntimeError(f"响应头 {name} 非法: {raw!r}") from exc
    if value < 0:
        raise MobileRuntimeError(f"响应头 {name} 非法: {raw!r}")
    return value


def _download_wheel(release: dict[str, Any], destination: Path) -> None:
    expected_size = release["sizeBytes"]
    expected_sha = release["sha256"]
    deadline = time.monotonic() + DOWNLOAD_DEADLINE_SECONDS
    try:
        with _open_url(release["uri"], HTTP_TIMEOUT_SECONDS) as response:
            status = getattr(response, "status", None)
            if status != 200:
                raise MobileRuntimeError(f"下载响应状态异常: HTTP {status}")
            length = _header_int(response, "Content-Length")
            if length is not None and length != expected_size:
                raise MobileRuntimeError(
                    f"下载大小与 release.sizeBytes 不一致: {length} != {expected_size}"
                )
            digest = hashlib.sha256()
            total = 0
            with open(destination, "wb") as out:
                while True:
                    if time.monotonic() > deadline:
                        raise MobileRuntimeError("下载超时")
                    chunk = response.read(_READ_CHUNK)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > expected_size:
                        raise MobileRuntimeError("下载内容超出 release.sizeBytes 限制")
                    digest.update(chunk)
                    out.write(chunk)
    except MobileRuntimeError:
        raise
    except Exception as exc:  # noqa: BLE001
        raise MobileRuntimeError(f"下载 wheel 失败: {exc}") from exc
    if total != expected_size:
        raise MobileRuntimeError(f"下载大小不符: {total} != {expected_size}")
    if digest.hexdigest() != expected_sha:
        raise MobileRuntimeError("wheel SHA-256 校验失败")


def _fetch_json(url: str, max_bytes: int) -> Any:
    with _open_url(url, HTTP_TIMEOUT_SECONDS) as response:
        status = getattr(response, "status", None)
        if status != 200:
            raise MobileRuntimeError(f"元数据响应状态异常: HTTP {status}")
        length = _header_int(response, "Content-Length")
        if length is not None and length > max_bytes:
            raise MobileRuntimeError("元数据响应超出大小限制")
        data = response.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise MobileRuntimeError("元数据响应超出大小限制")
    try:
        return json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise MobileRuntimeError(f"元数据不是合法 JSON: {exc}") from exc


def _check_member_name(name: str) -> None:
    if not name or len(name) > 240:
        raise MobileRuntimeError(f"wheel 条目名非法: {name!r}")
    if name.startswith("/") or "\\" in name or ":" in name or "\x00" in name:
        raise MobileRuntimeError(f"wheel 条目路径非法: {name!r}")
    if any(ord(ch) < 32 for ch in name):
        raise MobileRuntimeError(f"wheel 条目路径含控制字符: {name!r}")
    body = name[:-1] if name.endswith("/") else name
    parts = body.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise MobileRuntimeError(f"wheel 条目路径非法: {name!r}")


def _unpack_wheel(
    wheel: Path, destination: Path, release: dict[str, Any]
) -> list[dict[str, Any]]:
    expected, entry_rel, rg_rel, dist = _expected_files(
        release["distributionVersion"], release["arch"]
    )
    try:
        archive = zipfile.ZipFile(wheel)
    except (zipfile.BadZipFile, OSError) as exc:
        raise MobileRuntimeError(f"wheel 不是合法的 zip: {exc}") from exc
    with archive:
        infos = archive.infolist()
        if len(infos) > MAX_WHEEL_ENTRIES:
            raise MobileRuntimeError("wheel 条目数超出限制")
        seen: set[str] = set()
        seen_lower: set[str] = set()
        file_infos: dict[str, zipfile.ZipInfo] = {}
        declared_total = 0
        for info in infos:
            name = info.filename
            _check_member_name(name)
            if info.flag_bits & 0x1:
                raise MobileRuntimeError(f"wheel 含加密条目: {name!r}")
            mode = info.external_attr >> 16
            file_type = stat.S_IFMT(mode)
            is_dir = name.endswith("/") or info.is_dir()
            if is_dir:
                if file_type not in (0, stat.S_IFDIR):
                    raise MobileRuntimeError(f"wheel 目录条目类型非法: {name!r}")
                prefix = name.rstrip("/")
                if not any(exp.startswith(prefix + "/") for exp in expected):
                    raise MobileRuntimeError(f"wheel 含未知目录: {name!r}")
                key = name.lower()
                if key in seen_lower:
                    raise MobileRuntimeError(f"wheel 条目重复: {name!r}")
                seen_lower.add(key)
                continue
            if stat.S_ISLNK(mode):
                raise MobileRuntimeError(f"wheel 禁止软链接: {name!r}")
            if file_type not in (0, stat.S_IFREG):
                raise MobileRuntimeError(f"wheel 条目类型非法: {name!r}")
            if name not in expected:
                raise MobileRuntimeError(f"wheel 含未知/意外文件: {name!r}")
            if name in seen or name.lower() in seen_lower:
                raise MobileRuntimeError(f"wheel 条目重复: {name!r}")
            if info.file_size > MAX_SINGLE_FILE_BYTES:
                raise MobileRuntimeError(f"wheel 单文件超出限制: {name!r}")
            declared_total += info.file_size
            if declared_total > MAX_UNPACKED_BYTES:
                raise MobileRuntimeError("wheel 解包总体积超出限制")
            seen.add(name)
            seen_lower.add(name.lower())
            file_infos[name] = info
        missing = sorted(expected - set(file_infos))
        if missing:
            raise MobileRuntimeError(f"wheel 缺少必需文件: {missing}")
        destination.mkdir(parents=True, exist_ok=False)
        records: list[dict[str, Any]] = []
        payload_hashes: dict[str, str] = {}
        for name in sorted(file_infos):
            info = file_infos[name]
            target = destination.joinpath(*name.split("/"))
            target.parent.mkdir(parents=True, exist_ok=True)
            digest = hashlib.sha256()
            written = 0
            with archive.open(info, "r") as source, open(target, "wb") as out:
                while True:
                    chunk = source.read(_READ_CHUNK)
                    if not chunk:
                        break
                    written += len(chunk)
                    if written > info.file_size or written > MAX_SINGLE_FILE_BYTES:
                        raise MobileRuntimeError(f"wheel 条目实际大小超出声明: {name!r}")
                    digest.update(chunk)
                    out.write(chunk)
            if written != info.file_size:
                raise MobileRuntimeError(f"wheel 条目大小不符: {name!r}")
            file_sha = digest.hexdigest()
            payload_hashes[name] = file_sha
            records.append({"path": name, "sizeBytes": written, "sha256": file_sha})
        # 可执行位：仅 entry 与 -rg。
        for rel in (entry_rel, rg_rel):
            os.chmod(destination.joinpath(*rel.split("/")), 0o755)
        _verify_metadata(destination, dist, release["distributionVersion"])
        _verify_wheel_file(destination, dist, release["arch"])
        _verify_record(destination, dist, expected, payload_hashes)
        return records


def _verify_metadata(destination: Path, dist: str, distribution_version: str) -> None:
    metadata_path = destination.joinpath(*f"{dist}/METADATA".split("/"))
    text = metadata_path.read_text(encoding="utf-8", errors="strict")
    headers: dict[str, list[str]] = {}
    for line in text.splitlines():
        if not line.strip():
            break
        if ":" not in line:
            continue
        key, value = line.split(":", 1)
        headers.setdefault(key.strip().lower(), []).append(value.strip())
    if headers.get("name") != [PACKAGE_NAME]:
        raise MobileRuntimeError("METADATA 包名不符")
    if headers.get("version") != [distribution_version]:
        raise MobileRuntimeError("METADATA 版本不符")
    if headers.get("license-expression") != [LICENSE_EXPRESSION]:
        raise MobileRuntimeError("METADATA 许可不符（需 MIT）")
    license_files = headers.get("license-file", [])
    if "LICENSE" not in license_files or "THIRD_PARTY_NOTICES.md" not in license_files:
        raise MobileRuntimeError("METADATA 缺少 LICENSE/THIRD_PARTY_NOTICES.md 声明")
    if not headers.get("requires-python"):
        raise MobileRuntimeError("METADATA 缺少 Requires-Python")


def _verify_wheel_file(destination: Path, dist: str, arch: str) -> None:
    wheel_path = destination.joinpath(*f"{dist}/WHEEL".split("/"))
    text = wheel_path.read_text(encoding="utf-8", errors="strict")
    tag = f"Tag: py3-none-manylinux_2_28_{_WHEEL_ARCH_TAG[arch]}"
    if tag not in [line.strip() for line in text.splitlines()]:
        raise MobileRuntimeError("WHEEL 标签与版本/架构不符")


def _verify_record(
    destination: Path,
    dist: str,
    expected: frozenset[str],
    payload_hashes: dict[str, str],
) -> None:
    record_path = destination.joinpath(*f"{dist}/RECORD".split("/"))
    text = record_path.read_text(encoding="utf-8", errors="strict")
    rows: dict[str, tuple[str, int]] = {}
    try:
        for row in csv.reader(io.StringIO(text)):
            if not row:
                continue
            if len(row) != 3:
                raise MobileRuntimeError("RECORD 行格式非法")
            path, digest, size = row[0], row[1], row[2]
            if path in rows:
                raise MobileRuntimeError(f"RECORD 存在重复条目: {path!r}")
            if path == f"{dist}/RECORD":
                if digest or size:
                    raise MobileRuntimeError("RECORD 自身条目格式非法")
                rows[path] = ("", -1)
                continue
            try:
                size_value = int(size)
            except ValueError as exc:
                raise MobileRuntimeError(f"RECORD 大小非法: {path!r}") from exc
            rows[path] = (digest, size_value)
    except csv.Error as exc:
        raise MobileRuntimeError(f"RECORD 解析失败: {exc}") from exc
    expected_record_paths = set(expected)
    if set(rows) != expected_record_paths:
        raise MobileRuntimeError("RECORD 文件集合与 wheel 内容不一致")
    for path, (digest, size_value) in rows.items():
        if path == f"{dist}/RECORD":
            continue
        if not digest.startswith("sha256="):
            raise MobileRuntimeError(f"RECORD 缺少 sha256: {path!r}")
        encoded = digest[len("sha256="):]
        try:
            raw = base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4))
        except (binascii.Error, ValueError) as exc:
            raise MobileRuntimeError(f"RECORD 哈希非法: {path!r}") from exc
        if len(raw) != 32:
            raise MobileRuntimeError(f"RECORD 哈希长度非法: {path!r}")
        if raw.hex() != payload_hashes.get(path):
            raise MobileRuntimeError(f"RECORD 哈希与文件内容不符: {path!r}")
        file_size = destination.joinpath(*path.split("/")).stat().st_size
        if file_size != size_value:
            raise MobileRuntimeError(f"RECORD 大小与文件不符: {path!r}")


def _parse_version_output(stdout: str, expected: str) -> bool:
    lines = [line.strip() for line in stdout.splitlines() if line.strip()]
    return bool(lines) and lines[-1] == expected


def _probe_version(executable: Path, expected: str) -> None:
    with tempfile.TemporaryDirectory(prefix="legado-runtime-probe-") as probe_dir:
        home = Path(probe_dir)
        env = {
            "PATH": "/usr/bin:/bin",
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "HOME": str(home),
            "DSH_HOME": str(home / "dsh-home"),
            "DSH_TELEMETRY_DISABLED": "1",
        }
        try:
            result = subprocess.run(
                [str(executable), "--version"],
                cwd=probe_dir,
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=VERSION_PROBE_TIMEOUT_SECONDS,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise MobileRuntimeError(f"无法执行 --version 验证: {exc}") from exc
    if result.returncode != 0:
        raise MobileRuntimeError(f"--version 验证失败（退出码 {result.returncode}）")
    stdout = result.stdout.decode("utf-8", errors="replace")
    if not _parse_version_output(stdout, expected):
        raise MobileRuntimeError(f"--version 输出与期望版本 {expected} 不符: {stdout.strip()!r}")


def _release_from_metadata(meta: Any, runtime_version: str, arch: str) -> dict[str, Any]:
    """从官方 PyPI 版本元数据构造并校验 release（不信任任何调用方传入的摘要/URL）。"""
    dist = _parse_version(runtime_version).distribution_version()
    if not isinstance(meta, dict):
        raise MobileRuntimeError("PyPI 元数据不是对象")
    info = meta.get("info")
    urls = meta.get("urls")
    if not isinstance(info, dict) or not isinstance(urls, list):
        raise MobileRuntimeError("PyPI 元数据缺少 info/urls")
    if info.get("name") != PACKAGE_NAME:
        raise MobileRuntimeError("PyPI 包名不符")
    if info.get("version") != dist:
        raise MobileRuntimeError("PyPI 版本不符")
    if info.get("yanked"):
        raise MobileRuntimeError("PyPI 版本已撤回")
    if info.get("license_expression") != LICENSE_EXPRESSION:
        raise MobileRuntimeError("PyPI 许可表达式不符（需 MIT）")
    if info.get("requires_python") != ">=3.10":
        raise MobileRuntimeError("PyPI requires_python 不符")
    filename = _expected_wheel_filename(dist, arch)
    matched = [
        item
        for item in urls
        if isinstance(item, dict) and item.get("filename") == filename
    ]
    if len(matched) != 1:
        raise MobileRuntimeError(f"PyPI 文件中未找到唯一的 {filename}")
    item = matched[0]
    if item.get("yanked"):
        raise MobileRuntimeError("PyPI wheel 已撤回")
    if item.get("packagetype") != "bdist_wheel":
        raise MobileRuntimeError("PyPI 文件类型不符")
    if item.get("requires_python") != ">=3.10":
        raise MobileRuntimeError("PyPI wheel requires_python 不符")
    size = item.get("size")
    if isinstance(size, bool) or not isinstance(size, int) or not (0 < size <= MAX_WHEEL_BYTES):
        raise MobileRuntimeError("PyPI wheel 大小非法")
    digests = item.get("digests")
    if not isinstance(digests, dict):
        raise MobileRuntimeError("PyPI wheel 缺少摘要")
    sha = digests.get("sha256")
    if not isinstance(sha, str) or not _SHA256_RE.fullmatch(sha):
        raise MobileRuntimeError("PyPI wheel SHA-256 非法")
    url = item.get("url")
    if not isinstance(url, str):
        raise MobileRuntimeError("PyPI wheel 下载 URL 非法")
    release = {
        "runtimeVersion": runtime_version,
        "distributionVersion": dist,
        "platform": PLATFORM,
        "arch": arch,
        "uri": url,
        "sizeBytes": size,
        "sha256": sha,
    }
    return _validate_release(release, arch)


def _official_release(runtime_version: str, arch: str) -> dict[str, Any]:
    """联网读取官方 PyPI 版本元数据并独立核对出 release。"""
    dist = _parse_version(runtime_version).distribution_version()
    meta = _fetch_json(PYPI_JSON_URL_TEMPLATE.format(distribution=dist), MAX_JSON_BYTES)
    return _release_from_metadata(meta, runtime_version, arch)


def _verify_official_release(release: dict[str, Any]) -> None:
    official = _official_release(release["runtimeVersion"], release["arch"])
    if official != release:
        diff = sorted(key for key in official if official[key] != release.get(key))
        raise MobileRuntimeError(
            f"release 与官方 PyPI 版本元数据不一致: {release['runtimeVersion']}（字段 {diff}）"
        )


def _baseline_release(meta: Any, arch: str) -> dict[str, Any]:
    base = BASELINE["archs"].get(arch)
    if base is None:
        raise MobileRuntimeError(f"不支持的架构: {arch!r}")
    release = _release_from_metadata(meta, BASELINE["runtimeVersion"], arch)
    if release["sizeBytes"] != base["sizeBytes"]:
        raise MobileRuntimeError("PyPI wheel 大小与固定基线不符")
    if release["sha256"] != base["sha256"]:
        raise MobileRuntimeError("PyPI wheel SHA-256 与固定基线不符")
    if release["uri"] != base["uri"]:
        raise MobileRuntimeError("PyPI wheel 下载 URL 与固定基线不符")
    return release


def _install_baseline(root: Path) -> Path:
    if not _is_linux():
        raise MobileRuntimeError("install 仅支持 Linux（Termux Ubuntu 环境）")
    runtime = MobileRuntime(root)
    current = runtime.current()
    if current == BASELINE["runtimeVersion"]:
        return runtime.executable(current)
    if current is not None:
        raise MobileRuntimeError(
            f"当前已激活 {current}，首装脚本不自动升级/降级；后续版本请由 App 下发 release"
        )
    meta = _fetch_json(PYPI_BASELINE_JSON_URL, MAX_JSON_BYTES)
    release = _baseline_release(meta, runtime.arch)
    version = runtime.stage(release)
    runtime.activate(version)
    return runtime.executable(version)


class MobileRuntime:
    """管理 ``root/runtimes/<version>``、current/previous 与已验证的可执行文件。

    current()/previous() 只读持久化状态，不因引用目录损坏而抛错；executable()/activate()/
    rollback() 使用前完整校验目录。state.json 不可解析时自动从 state.json.bak 恢复，备份也
    不可用时归档为 state.json.corrupt-<时间戳> 并视为未配置（current/previous 为 None），
    不会锁死 Android 端。previous 目录损坏只会让 rollback() 抛错，不影响 current 与后续升级。
    """

    def __init__(self, root: Path):
        self.root = Path(root)
        self.arch = _detect_arch()

    # ---- 状态 -------------------------------------------------------------

    @property
    def _runtimes_dir(self) -> Path:
        return self.root / "runtimes"

    def _state_path(self) -> Path:
        return self.root / _STATE_FILE

    def _state_backup_path(self) -> Path:
        return self.root / _STATE_BACKUP_FILE

    def _read_state_file(self, path: Path) -> dict[str, str | None]:
        if path.is_symlink() or not path.is_file():
            raise MobileRuntimeError(f"{path.name} 状态文件损坏")
        try:
            if path.stat().st_size > 64 * 1024:
                raise MobileRuntimeError(f"{path.name} 状态文件损坏")
            data = json.loads(path.read_text(encoding="utf-8"))
        except MobileRuntimeError:
            raise
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise MobileRuntimeError(f"{path.name} 状态文件损坏: {exc}") from exc
        if not isinstance(data, dict) or set(data.keys()) != {"current", "previous"}:
            raise MobileRuntimeError(f"{path.name} 状态文件损坏")
        state: dict[str, str | None] = {}
        for key in ("current", "previous"):
            value = data[key]
            if value is not None:
                _parse_version(value, f"state.{key}")
            state[key] = value
        return state

    def _write_atomic(self, target: Path, payload: bytes, prefix: str) -> None:
        handle, temp_name = tempfile.mkstemp(prefix=prefix, dir=str(self.root))
        temp_path = Path(temp_name)
        try:
            with os.fdopen(handle, "wb") as out:
                out.write(payload)
                out.flush()
                os.fsync(out.fileno())
            os.replace(temp_path, target)
        finally:
            if temp_path.exists():
                try:
                    temp_path.unlink()
                except OSError:
                    pass

    def _archive_corrupt_state(self, path: Path) -> Path | None:
        """把无法解析的 state.json 改名归档保留现场；失败返回 None。"""
        stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
        archive = self.root / f"{_STATE_CORRUPT_PREFIX}{stamp}"
        suffix = 1
        while archive.exists() or archive.is_symlink():
            archive = self.root / f"{_STATE_CORRUPT_PREFIX}{stamp}-{suffix}"
            suffix += 1
        try:
            os.replace(path, archive)
            return archive
        except OSError:
            return None

    def _load_state(self) -> dict[str, str | None]:
        path = self._state_path()
        if not path.exists() and not path.is_symlink():
            # state.json 不存在：视为未配置（人工删除 state.json 是受支持的恢复方式）。
            return {"current": None, "previous": None}
        try:
            return self._read_state_file(path)
        except MobileRuntimeError:
            pass
        # state.json 不可解析/损坏：先归档现场，再从备份恢复（备份永不落后于主文件，
        # rollback 成功后即使主文件损坏也只会恢复到已回退的状态）；备份也不可用时
        # 重置为未配置，避免锁死 current()/previous()/rollback()/stage()/activate()。
        self._archive_corrupt_state(path)
        try:
            recovered = self._read_state_file(self._state_backup_path())
        except MobileRuntimeError:
            return {"current": None, "previous": None}
        try:
            payload = json.dumps(recovered, ensure_ascii=True, sort_keys=True).encode("utf-8")
            self._write_atomic(path, payload, ".state-")
        except (OSError, MobileRuntimeError):
            pass
        return recovered

    def _write_state(self, state: dict[str, str | None]) -> None:
        self.root.mkdir(parents=True, exist_ok=True)
        payload = json.dumps(
            {"current": state["current"], "previous": state["previous"]},
            ensure_ascii=True,
            sort_keys=True,
        ).encode("utf-8")
        try:
            # 先写备份再写 state.json（各自原子替换）：备份不会落后于主文件，
            # 因此 rollback 成功后主文件损坏也只会恢复到已回退的状态，不会退回损坏版本。
            self._write_atomic(self._state_backup_path(), payload, ".state-bak-")
            self._write_atomic(self._state_path(), payload, ".state-")
        except OSError as exc:
            raise MobileRuntimeError(f"状态写入失败: {exc}") from exc

    def current(self) -> str | None:
        return self._load_state()["current"]

    def previous(self) -> str | None:
        return self._load_state()["previous"]

    # ---- 校验 -------------------------------------------------------------

    def _check_stage_allowed(self, version: str) -> None:
        state = self._load_state()
        current = state["current"]
        if current is None:
            return
        current_version = _parse_version(current, "current")
        candidate = _parse_version(version)
        if candidate <= current_version:
            raise MobileRuntimeError(f"拒绝非升级安装: {version} 不高于当前版本 {current}")
        if current_version.rc is None and candidate.rc is not None:
            raise MobileRuntimeError(f"当前为稳定版 {current}，不自动安装预发布版 {version}")

    def _verify_installed(
        self,
        version: str,
        *,
        probe: bool = False,
        expected_release: dict[str, Any] | None = None,
    ) -> Path:
        _parse_version(version)
        target = self._runtimes_dir / version
        if target.is_symlink() or not target.is_dir():
            raise MobileRuntimeError(f"版本未安装: {version}")
        runtimes_resolved = self._runtimes_dir.resolve()
        payload = target / _PAYLOAD_DIR
        if payload.is_symlink() or not payload.is_dir():
            raise MobileRuntimeError(f"版本安装损坏: {version}")
        if target.resolve().parent != runtimes_resolved or payload.resolve().parent != target.resolve():
            raise MobileRuntimeError(f"版本目录位置非法: {version}")
        meta_path = target / _INSTALL_META_FILE
        if meta_path.is_symlink() or not meta_path.is_file():
            raise MobileRuntimeError(f"版本缺少 install.json: {version}")
        try:
            if meta_path.stat().st_size > 1024 * 1024:
                raise MobileRuntimeError(f"install.json 过大: {version}")
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except MobileRuntimeError:
            raise
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise MobileRuntimeError(f"install.json 损坏: {version}: {exc}") from exc
        if not isinstance(meta, dict) or set(meta.keys()) != _INSTALL_KEYS:
            raise MobileRuntimeError(f"install.json 字段非法: {version}")
        schema_version = meta["schemaVersion"]
        if isinstance(schema_version, bool) or schema_version != 1:
            raise MobileRuntimeError(f"install.json schemaVersion 非法: {version}")
        if meta["runtimeVersion"] != version:
            raise MobileRuntimeError(f"install.json 版本与目录不符: {version}")
        dist = meta["distributionVersion"]
        if not isinstance(dist, str):
            raise MobileRuntimeError(f"install.json distributionVersion 非法: {version}")
        parsed = _parse_version(version)
        if dist != parsed.distribution_version():
            raise MobileRuntimeError(f"install.json 版本映射不符: {version}")
        if meta["platform"] != PLATFORM:
            raise MobileRuntimeError(f"install.json platform 非法: {version}")
        if meta["arch"] != self.arch:
            raise MobileRuntimeError(f"install.json 架构与当前设备不符: {version}")
        if not isinstance(meta["uri"], str) or not isinstance(meta["installedAt"], str):
            raise MobileRuntimeError(f"install.json 字段类型非法: {version}")
        size = meta["sizeBytes"]
        if isinstance(size, bool) or not isinstance(size, int) or size <= 0:
            raise MobileRuntimeError(f"install.json sizeBytes 非法: {version}")
        if not isinstance(meta["sha256"], str) or not _SHA256_RE.fullmatch(meta["sha256"]):
            raise MobileRuntimeError(f"install.json sha256 非法: {version}")
        expected_files, entry_rel, rg_rel, dist_info = _expected_files(dist, self.arch)
        if meta["entry"] != entry_rel:
            raise MobileRuntimeError(f"install.json entry 非法: {version}")
        if meta["companions"] != [rg_rel]:
            raise MobileRuntimeError(f"install.json companions 非法: {version}")
        expected_licenses = {
            "license": f"{dist_info}/licenses/LICENSE",
            "thirdPartyNotices": f"{dist_info}/licenses/THIRD_PARTY_NOTICES.md",
        }
        if meta["licenses"] != expected_licenses:
            raise MobileRuntimeError(f"install.json licenses 非法: {version}")
        if expected_release is not None:
            if (
                meta["distributionVersion"] != expected_release["distributionVersion"]
                or meta["sha256"] != expected_release["sha256"]
                or meta["sizeBytes"] != expected_release["sizeBytes"]
            ):
                raise MobileRuntimeError(f"已安装版本与 release 不一致: {version}")
        files = meta["files"]
        if not isinstance(files, list) or len(files) != len(expected_files):
            raise MobileRuntimeError(f"install.json files 非法: {version}")
        seen: set[str] = set()
        payload_resolved = payload.resolve()
        for item in files:
            if not isinstance(item, dict) or set(item.keys()) != {"path", "sizeBytes", "sha256"}:
                raise MobileRuntimeError(f"install.json files 条目非法: {version}")
            rel = item["path"]
            if not isinstance(rel, str) or rel not in expected_files or rel in seen:
                raise MobileRuntimeError(f"install.json 文件路径非法: {version}: {rel!r}")
            seen.add(rel)
            file_size = item["sizeBytes"]
            if isinstance(file_size, bool) or not isinstance(file_size, int) or file_size < 0:
                raise MobileRuntimeError(f"install.json 文件大小非法: {version}: {rel}")
            if not isinstance(item["sha256"], str) or not _SHA256_RE.fullmatch(item["sha256"]):
                raise MobileRuntimeError(f"install.json 文件哈希非法: {version}: {rel}")
            file_path = payload.joinpath(*rel.split("/"))
            if file_path.is_symlink() or not file_path.is_file():
                raise MobileRuntimeError(f"安装文件缺失或类型非法: {rel}")
            resolved = file_path.resolve()
            try:
                resolved.relative_to(payload_resolved)
            except ValueError as exc:
                raise MobileRuntimeError(f"安装文件越出载荷目录: {rel}") from exc
            if file_path.stat().st_size != file_size:
                raise MobileRuntimeError(f"安装文件大小不符: {rel}")
            if _sha256_file(file_path) != item["sha256"]:
                raise MobileRuntimeError(f"安装文件哈希不符: {rel}")
        if seen != set(expected_files):
            raise MobileRuntimeError(f"install.json 文件集合不完整: {version}")
        # 整树校验：载荷下的实际文件/目录必须与预期完全一致（不允许多余文件、未知目录、软链接），
        # 版本目录顶层只允许 install.json 与 payload。
        actual_files, actual_dirs = _scan_tree(payload)
        if actual_files != set(expected_files):
            extra = sorted(actual_files - expected_files)
            missing = sorted(expected_files - actual_files)
            raise MobileRuntimeError(
                f"安装目录文件集合与预期不符: {version}（多余 {extra}，缺少 {missing}）"
            )
        if actual_dirs != _expected_dirs(expected_files):
            raise MobileRuntimeError(f"安装目录包含未知子目录: {version}")
        with os.scandir(target) as top_entries:
            top_names = {entry.name for entry in top_entries}
        if top_names != {_INSTALL_META_FILE, _PAYLOAD_DIR}:
            raise MobileRuntimeError(f"版本目录包含未知条目: {version}")
        executable = payload.joinpath(*entry_rel.split("/"))
        if probe:
            _probe_version(executable, version)
        return executable

    # ---- 公共 API ---------------------------------------------------------

    def stage(self, release: dict) -> str:
        validated = _validate_release(release, self.arch)
        version = validated["runtimeVersion"]
        self._check_stage_allowed(version)
        target = self._runtimes_dir / version
        if target.exists() or target.is_symlink():
            try:
                self._verify_installed(version, probe=False, expected_release=validated)
            except MobileRuntimeError as exc:
                raise MobileRuntimeError(
                    f"目标版本目录已存在且不可复用: {version}: {exc}"
                ) from exc
            return version
        # 下载前独立向官方 PyPI 版本元数据核对 release（不信任调用方传入的 uri/sizeBytes/sha256）。
        _verify_official_release(validated)
        self.root.mkdir(parents=True, exist_ok=True)
        self._runtimes_dir.mkdir(parents=True, exist_ok=True)
        temp_dir = Path(tempfile.mkdtemp(prefix=".stage-", dir=str(self.root)))
        try:
            wheel_path = temp_dir / "wheel.whl"
            _download_wheel(validated, wheel_path)
            payload_dir = temp_dir / _PAYLOAD_DIR
            records = _unpack_wheel(wheel_path, payload_dir, validated)
            self._verify_baseline_payload(validated, records)
            _, entry_rel, rg_rel, dist_info = _expected_files(
                validated["distributionVersion"], self.arch
            )
            entry_abs = payload_dir.joinpath(*entry_rel.split("/"))
            _probe_version(entry_abs, version)
            install_meta = {
                "schemaVersion": 1,
                "runtimeVersion": version,
                "distributionVersion": validated["distributionVersion"],
                "platform": PLATFORM,
                "arch": self.arch,
                "uri": validated["uri"],
                "sizeBytes": validated["sizeBytes"],
                "sha256": validated["sha256"],
                "entry": entry_rel,
                "companions": [rg_rel],
                "licenses": {
                    "license": f"{dist_info}/licenses/LICENSE",
                    "thirdPartyNotices": f"{dist_info}/licenses/THIRD_PARTY_NOTICES.md",
                },
                "files": records,
                "installedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
            (temp_dir / _INSTALL_META_FILE).write_text(
                json.dumps(install_meta, ensure_ascii=True, indent=2, sort_keys=True) + "\n",
                encoding="utf-8",
            )
            if wheel_path.exists():
                wheel_path.unlink()
            if target.exists() or target.is_symlink():
                raise MobileRuntimeError(f"目标版本目录已存在: {version}")
            try:
                os.rename(temp_dir, target)
            except OSError as exc:
                raise MobileRuntimeError(f"版本目录原子落盘失败: {exc}") from exc
        finally:
            if temp_dir.exists():
                shutil.rmtree(temp_dir, ignore_errors=True)
        return version

    def _verify_baseline_payload(
        self, release: dict[str, Any], records: list[dict[str, Any]]
    ) -> None:
        if release["runtimeVersion"] != BASELINE["runtimeVersion"]:
            return
        pins = BASELINE["archs"][release["arch"]]
        digests = {item["path"]: item["sha256"] for item in records}
        for key in ("entry", "ripgrep"):
            pin = pins.get(key)
            if isinstance(pin, dict) and digests.get(pin["path"]) != pin["sha256"]:
                raise MobileRuntimeError(f"首装基线文件哈希不符: {pin['path']}")

    def activate(self, version: str) -> str:
        _parse_version(version)
        self._verify_installed(version, probe=True)
        state = self._load_state()
        current = state["current"]
        if current == version:
            return version
        self._write_state({"current": version, "previous": current})
        return version

    def rollback(self) -> str:
        state = self._load_state()
        previous = state["previous"]
        if previous is None:
            raise MobileRuntimeError("没有可回退的上一版本")
        self._verify_installed(previous, probe=True)
        self._write_state({"current": previous, "previous": None})
        return previous

    def executable(self, version: str) -> Path:
        _parse_version(version)
        return self._verify_installed(version, probe=False)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="mobile_runtime.py",
        description="legado-cross 移动端 dsh runtime 管理器（Termux Ubuntu，Python 3.10+）",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)
    install_parser = subparsers.add_parser(
        "install",
        help="首次安装官方固定基线 deepseek-harness-runtime-bin 0.3.0rc2（不自动升级）",
    )
    install_parser.add_argument(
        "--root",
        type=Path,
        default=Path.home() / ".legado-dsh-mobile",
        help="runtime 根目录（默认 ~/.legado-dsh-mobile）",
    )
    args = parser.parse_args(argv)
    try:
        if args.command == "install":
            executable = _install_baseline(args.root)
            print(executable)
            return 0
    except MobileRuntimeError as exc:
        print(f"错误: {exc}", file=sys.stderr)
        return 1
    print(f"错误: 未知命令 {args.command!r}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
