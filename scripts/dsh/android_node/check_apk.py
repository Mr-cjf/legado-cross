#!/usr/bin/env python3
"""legado-cross Android 单 APK 离线验收小工具（Python 3.10+ 标准库，只读 zip，不执行 APK 内任何代码）。

用途：构建完成后验收真实 Android 单 APK 是否内置 Node 运行器与随包许可，
且未打包首启下载的 DSH JS 包、PRoot、Linux rootfs/runtime、wheel 或伴侣脚本。

检查项：
1. assets/embedded_node/manifest.json 存在，字段与生成器 build_android_node.py 常量一致；
2. 各预期 ABI 的 lib/<abi>/{liblegado_node.so,libnode.so,libc++_shared.so} 存在，
   ELF 架构与 ABI 匹配，大小/哈希与 manifest 核对；
   AGP strip 造成的哈希变化按“ELF 无 SHT_SYMTAB 且体积变小”识别为 WARN，不无条件失败；
3. Node LICENSE 与 NDK NOTICE 随包且与 manifest.licenses 一致；
4. Flutter 锁资产 assets/dsh/android-dsh-lock.json（APK 内 assets/flutter_assets/assets/dsh/...）随包，
   按 Dart 实际 schema（AndroidDshLock / AndroidDshDependencies）核对 baseline、依赖映射与每个
   packages 条目的结构（条目数上限 1024，与 Dart 一致）、官方 npm 来源与规范 SHA-512 SRI（子包须含
   dependencies、optionalDependencies、peerDependencies 三张对象表且键值为非空字符串，无则 {}）；
   并按产品约束
   要求 packages 实际包含与基线同版的 @deepseek-ai/dsh-sdk-minimal 配置包、按需加载的
   @deepseek-ai/dsh-http-proxy、undici 包条目，以及 Web 入口必需的 @deepseek-ai/dsh-web-app、
   @deepseek-ai/dsh-web-frontend（这两项须与基线同版且位于 node_modules/<name> 真实路径；
   不把根 dependencies 声明误当已安装包，不硬编码依赖总数）、
   所有 @deepseek-ai/dsh-* 与基线同版、不得携带 node-addon-* 原生包（依赖映射里的纯 JS 适配包
   node-addon-require-builtin 不在此列）；
5. 全包扫描禁止项：node_modules/@deepseek-ai、PRoot、Termux、Ubuntu/rootfs、*.whl、
   deepseek-harness runtime、Linux python/busybox、伴侣脚本。

Flutter 自身的 ABI（只有 libflutter.so/libapp.so 等）不视为错误；锁 json 是合法资产，不在禁止项内。

用法::

    python3 check_apk.py <apk> [--abi arm64-v8a ...]

退出码：0 通过（可含 WARN）；1 存在 FAIL；2 参数或读取错误。
"""

from __future__ import annotations

import argparse
import base64
import binascii
import hashlib
import importlib.util
import json
import re
import struct
import sys
import zipfile
from pathlib import Path

GENERATOR_PATH = Path(__file__).resolve().parent / "build_android_node.py"
LICENSE_DIR = Path(__file__).resolve().parent / "licenses"

EMBEDDED_DIR = "assets/embedded_node/"
MANIFEST_ENTRY = EMBEDDED_DIR + "manifest.json"
LOCK_ENTRY = "assets/flutter_assets/assets/dsh/android-dsh-lock.json"
LOCK_ENTRY_FALLBACK = "assets/dsh/android-dsh-lock.json"

REQUIRED_LIBS = ("liblegado_node.so", "libnode.so", "libc++_shared.so")
NODE_LICENSE_NAME = "nodejs-mobile-LICENSE.txt"
NDK_NOTICE_NAMES = ("ndk-llvm-libcxx-NOTICE.txt", "ndk-sysroot-NOTICE.txt")
EXPECTED_LIBCXX = "Android NDK sysroot libc++_shared.so"
MANIFEST_KEYS = ("release", "zip", "zipSha256", "libcxx", "ndkVersion", "abis", "files", "licenses")
KNOWN_ABIS = ("arm64-v8a", "armeabi-v7a", "x86", "x86_64")

# ABI -> (EI_CLASS: 1=32 位 / 2=64 位, e_machine: 183=AArch64 40=ARM 62=x86-64 3=x86)
ABI_ELF = {
    "arm64-v8a": (2, 183),
    "armeabi-v7a": (1, 40),
    "x86_64": (2, 62),
    "x86": (1, 3),
}

HEX64 = re.compile(r"^[0-9a-f]{64}$")

# 锁资产（android-dsh-lock.json）按 Dart 实际 schema 与产品约束核对时使用的常量/正则。
OFFICIAL_NPM_HOST = "registry.npmjs.org"
LOCK_PACKAGE_DEPENDENCY_TABLES = ("dependencies", "optionalDependencies", "peerDependencies")
LOCK_MAX_PACKAGES = 1024  # 与 AndroidDshLock.maxPackages 一致
LOCK_MAX_UNPACKED_BYTES = 64 * 1024 * 1024
LOCK_MAX_PATH_LENGTH = 1024
LOCK_MAX_SEGMENT_LENGTH = 255
LOCK_MAX_NAME_LENGTH = 214
LOCK_MAX_URI_LENGTH = 2048
LOCK_MAIN_PACKAGE_PATH = "node_modules/@deepseek-ai/dsh"
LOCK_SDK_MINIMAL = "@deepseek-ai/dsh-sdk-minimal"
# 按需加载的必需包条目（只认 packages 条目，不把根 dependencies 声明误当已安装包）；
# sdk-minimal 由下方单独检查（另要求同版与固定 path）。
LOCK_REQUIRED_RUNTIME_PACKAGES = ("@deepseek-ai/dsh-http-proxy", "undici")
# Web 入口必需包：Web 助手运行时加载；必须与基线同版并落在 node_modules/<name>，
# 不接受嵌套/别处落位（防止把别的版本或伪造路径当成随包条目）。
LOCK_REQUIRED_WEB_PACKAGES = ("@deepseek-ai/dsh-web-app", "@deepseek-ai/dsh-web-frontend")
LOCK_NODE_ADDON_PREFIX = "node-addon-"
# RuntimeRelease 规范版本：MAJOR.MINOR.PATCH 或 MAJOR.MINOR.PATCH-rc.N（无前导零）。
LOCK_BASELINE_VERSION = re.compile(
    r"^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})(?:-rc\.(0|[1-9][0-9]{0,8}))?$")
# npm semver（与 android_dsh_dependencies.dart _semverPattern 一致）。
LOCK_PACKAGE_VERSION = re.compile(
    r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)"
    r"(?:-((?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*))?"
    r"(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$")
LOCK_SHA512_SRI = re.compile(r"^sha512-([A-Za-z0-9+/]{86}==)$")
LOCK_CONTROL_CHAR = re.compile(r"[\x00-\x1F\x7F]")
LOCK_UNSCOPED_NAME = re.compile(r"^[a-z0-9][a-z0-9._-]*$")
LOCK_SCOPED_NAME = re.compile(r"^@([a-z0-9][a-z0-9._-]*)/([a-z0-9][a-z0-9._-]*)$")
LOCK_ILLEGAL_SEGMENT_CHAR = re.compile(r'[<>:"|?*]')
LOCK_WINDOWS_DRIVE = re.compile(r"^[A-Za-z]:")
LOCK_WINDOWS_RESERVED = frozenset(
    {"CON", "PRN", "AUX", "NUL"}
    | {f"COM{i}" for i in range(1, 10)}
    | {f"LPT{i}" for i in range(1, 10)})
# 禁止随包的伴侣脚本（scripts/dsh 下的 Python 伴侣与本地 stub/probe 脚本）
COMPANION_BASENAMES = {
    "mobile_bridge.py",
    "mobile_runtime.py",
    "package_mobile_companion.py",
    "mobile_interop_smoke.py",
    "stub-model-server.mjs",
    "probe-llm-stub.mjs",
    "probe-mcp-stub.mjs",
    "probe-sdk-ndjson.mjs",
    "start-dsh-agent.ps1",
    "legado.patch.example.yml",
}


class Report:
    """收集检查结果；FAIL 决定退出码，WARN 仅提示。"""

    def __init__(self) -> None:
        self.items: list[tuple[str, str, str]] = []

    def ok(self, name: str, message: str) -> None:
        self.items.append(("OK", name, message))

    def info(self, name: str, message: str) -> None:
        self.items.append(("INFO", name, message))

    def warn(self, name: str, message: str) -> None:
        self.items.append(("WARN", name, message))

    def fail(self, name: str, message: str) -> None:
        self.items.append(("FAIL", name, message))

    def count(self, status: str) -> int:
        return sum(1 for s, _, _ in self.items if s == status)

    def dump(self) -> None:
        print("\n== 检查结果 ==")
        order = {"FAIL": 0, "WARN": 1, "OK": 2, "INFO": 3}
        for status, name, message in sorted(self.items, key=lambda it: order[it[0]]):
            print(f"[{status}] {name}: {message}")


def load_generator():
    """载入同目录生成器模块以复用其常量（模块仅有 main 入口，导入无副作用）。"""
    spec = importlib.util.spec_from_file_location("legado_build_android_node", GENERATOR_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"无法载入生成器模块: {GENERATOR_PATH}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            buf = f.read(1024 * 1024)
            if not buf:
                break
            h.update(buf)
    return h.hexdigest()


def hash_entry(zf: zipfile.ZipFile, name: str) -> tuple[int, str]:
    """流式读取 zip 条目，返回 (未压缩大小, sha256)；读满时 zipfile 会校验 CRC。"""
    h = hashlib.sha256()
    size = 0
    with zf.open(name) as f:
        while True:
            buf = f.read(1024 * 1024)
            if not buf:
                break
            h.update(buf)
            size += len(buf)
    return size, h.hexdigest()


def read_entry(zf: zipfile.ZipFile, name: str) -> bytes:
    with zf.open(name) as f:
        return f.read()


def inspect_elf(zf: zipfile.ZipFile, name: str) -> dict | None:
    """只读 ELF 头与节头表，返回 class/type/machine/has_symtab；非 ELF 返回 None。"""
    info = zf.getinfo(name)
    with zf.open(name) as f:
        head = f.read(64)
        if len(head) < 52 or head[:4] != b"\x7fELF":
            return None
        ei_class = head[4]
        ei_data = head[5]
        e_type = struct.unpack_from("<H", head, 16)[0] if ei_data == 1 else None
        e_machine = struct.unpack_from("<H", head, 18)[0] if ei_data == 1 else None
        result = {
            "class": ei_class,
            "type": e_type,
            "machine": e_machine,
            "has_symtab": None,
            "shnum": 0,
        }
        if ei_data != 1:
            return result
        if ei_class == 2:
            if len(head) < 64:
                return result
            e_shoff = struct.unpack_from("<Q", head, 40)[0]
            e_shentsize, e_shnum = struct.unpack_from("<HH", head, 58)
            entsize_min = 64
        elif ei_class == 1:
            e_shoff = struct.unpack_from("<I", head, 32)[0]
            e_shentsize, e_shnum = struct.unpack_from("<HH", head, 46)
            entsize_min = 40
        else:
            return result
        result["shnum"] = e_shnum
        has_symtab = False
        if e_shoff and e_shnum and e_shentsize >= entsize_min and e_shoff < info.file_size:
            count = min(e_shnum, 4096)
            if e_shoff + count * e_shentsize <= info.file_size:
                f.seek(e_shoff)
                table = f.read(count * e_shentsize)
                for i in range(count):
                    sh_type = struct.unpack_from("<I", table, i * e_shentsize + 4)[0]
                    if sh_type == 2:  # SHT_SYMTAB
                        has_symtab = True
                        break
        result["has_symtab"] = has_symtab
        return result


def expected_node_version(release_tag: str) -> str:
    """从 RELEASE_TAG（如 v24.24.0-0）推导 Node 版本（24.24.0）。"""
    text = release_tag[1:] if release_tag.startswith("v") else release_tag
    return text.split("-", 1)[0]


def check_manifest(report: Report, manifest: object, gen) -> dict | None:
    """校验 manifest 字段与生成器常量一致；返回可用的 manifest 字典（否则 None）。"""
    name = "manifest 字段"
    if not isinstance(manifest, dict):
        report.fail(name, "manifest.json 顶层必须是 JSON 对象")
        return None
    ok = True
    missing = [k for k in MANIFEST_KEYS if k not in manifest]
    if missing:
        report.fail(name, f"缺少字段: {missing}")
        ok = False
    extra = sorted(k for k in manifest if k not in MANIFEST_KEYS)
    if extra:
        report.warn(name, f"包含生成器之外的额外字段: {extra}")

    def expect(key: str, expected: str) -> None:
        nonlocal ok
        actual = manifest.get(key)
        if actual != expected:
            report.fail(name, f"{key} 期望 {expected!r}（生成器常量），实际 {actual!r}")
            ok = False
        else:
            report.ok(name, f"{key} == {expected!r}")

    expect("release", gen.RELEASE_TAG)
    expect("zip", gen.ZIP_NAME)
    expect("zipSha256", gen.ZIP_SHA256)
    expect("libcxx", EXPECTED_LIBCXX)

    ndk_version = manifest.get("ndkVersion")
    if not isinstance(ndk_version, str) or not ndk_version.strip():
        report.fail(name, f"ndkVersion 必须是非空字符串，实际 {ndk_version!r}")
        ok = False
    else:
        report.ok(name, f"ndkVersion = {ndk_version!r}")
        if ndk_version != "28.2.13676358":
            report.info(name, "ndkVersion 与 Flutter 默认 28.2.13676358 不同（仅提示，不判失败）")

    abis = manifest.get("abis")
    if not isinstance(abis, list) or not abis or not all(isinstance(a, str) and a for a in abis):
        report.fail(name, f"abis 必须是非空字符串数组，实际 {abis!r}")
        ok = False
    elif len(set(abis)) != len(abis):
        report.fail(name, f"abis 含重复项: {abis!r}")
        ok = False
    else:
        unknown = [a for a in abis if a not in KNOWN_ABIS]
        if unknown:
            report.warn(name, f"abis 含未知 ABI: {unknown}")
        report.ok(name, f"abis = {abis}")

    licenses = manifest.get("licenses")
    if not isinstance(licenses, list) or not licenses or not all(isinstance(x, str) and x for x in licenses):
        report.fail(name, f"licenses 必须是非空字符串数组，实际 {licenses!r}")
        ok = False
    elif len(set(licenses)) != len(licenses):
        report.fail(name, f"licenses 含重复项: {licenses!r}")
        ok = False
    else:
        report.ok(name, f"licenses = {licenses}")

    files = manifest.get("files")
    if not isinstance(files, dict) or not files:
        report.fail(name, "files 必须是非空对象（abi -> 文件信息）")
        ok = False
    elif isinstance(abis, list):
        if set(files) != set(abis):
            report.fail(name, f"files 的 ABI 集合 {sorted(files)} 与 abis {sorted(abis)} 不一致")
            ok = False
        for abi in sorted(files):
            entries = files.get(abi)
            if not isinstance(entries, dict):
                report.fail(name, f"files[{abi!r}] 必须是对象")
                ok = False
                continue
            if set(entries) != set(REQUIRED_LIBS):
                report.fail(name, f"files[{abi!r}] 的文件集合 {sorted(entries)} 应为 {sorted(REQUIRED_LIBS)}")
                ok = False
            for fname, meta in sorted(entries.items()):
                if (not isinstance(meta, dict) or set(meta) != {"size", "sha256"}
                        or not isinstance(meta.get("size"), int) or isinstance(meta.get("size"), bool)
                        or meta.get("size", 0) <= 0
                        or not isinstance(meta.get("sha256"), str)
                        or not HEX64.match(meta["sha256"])):
                    report.fail(name, f"files[{abi!r}][{fname!r}] 必须是 {{size>0, sha256(64位小写hex)}}，实际 {meta!r}")
                    ok = False
        if ok:
            report.ok(name, "files 结构（各 ABI 三个 .so 的 size/sha256）符合生成器格式")
    return manifest if ok or isinstance(manifest, dict) else None


def check_abis(report: Report, zf: zipfile.ZipFile, names: set[str], manifest: dict | None,
               requested: list[str] | None) -> None:
    """检查预期 ABI 的三个 .so、ELF 架构与 manifest 大小/哈希对比。"""
    lib_dirs: dict[str, set[str]] = {}
    for n in names:
        parts = n.split("/")
        if len(parts) == 3 and parts[0] == "lib" and parts[1] and parts[2] and not n.endswith("/"):
            lib_dirs.setdefault(parts[1], set()).add(parts[2])

    embedded_abis = {abi for abi, fs in lib_dirs.items() if fs & set(REQUIRED_LIBS)}
    flutter_only = sorted(set(lib_dirs) - embedded_abis)
    if flutter_only:
        report.info("ABI", f"仅含 Flutter 自身库、不含内置 Node 库的 ABI（忽略，不报错）: {flutter_only}")

    manifest_abis: list[str] = []
    if isinstance(manifest, dict) and isinstance(manifest.get("abis"), list):
        manifest_abis = [a for a in manifest["abis"] if isinstance(a, str)]

    if requested:
        expected = list(dict.fromkeys(requested))
        if manifest_abis and set(manifest_abis) != set(expected):
            report.fail("ABI", f"--abi 预期 {sorted(expected)} 与 manifest.abis {sorted(manifest_abis)} 不一致")
        else:
            report.ok("ABI", f"按参数预期 ABI: {expected}")
    elif manifest_abis:
        expected = list(dict.fromkeys(manifest_abis))
        report.info("ABI", f"未指定 --abi，采用 manifest.abis: {expected}")
    else:
        expected = sorted(embedded_abis)
        if not expected:
            report.fail("ABI", "APK 中未找到任何内置 Node 库（lib/<abi>/{liblegado_node.so,libnode.so,libc++_shared.so}）")
            return
        report.warn("ABI", f"manifest 不可用，按 APK 实际内置库推断 ABI: {expected}")

    if manifest_abis:
        extra_in_apk = sorted(embedded_abis - set(manifest_abis))
        if extra_in_apk:
            report.fail("ABI", f"APK 含内置 Node 库但未列入 manifest.abis 的 ABI: {extra_in_apk}")
        missing_in_apk = sorted(set(manifest_abis) - embedded_abis)
        if missing_in_apk:
            report.fail("ABI", f"manifest.abis 列出但 APK 无对应内置 Node 库的 ABI: {missing_in_apk}")

    files_meta = manifest.get("files") if isinstance(manifest, dict) and isinstance(manifest.get("files"), dict) else {}

    for abi in expected:
        present = lib_dirs.get(abi, set())
        for lib in REQUIRED_LIBS:
            entry = f"lib/{abi}/{lib}"
            label = f"{entry}"
            if lib not in present:
                report.fail(label, "缺失（APK 内无此条目）")
                continue
            size, digest = hash_entry(zf, entry)
            if size == 0:
                report.fail(label, "条目为空（0 字节）")
                continue

            # ELF 基础校验：魔数 / 位数 / 架构 / PIE
            elf = inspect_elf(zf, entry)
            if elf is None:
                report.fail(label, f"不是 ELF 文件（大小 {size} B, sha256={digest}）")
            else:
                want = ABI_ELF.get(abi)
                if want and (elf["class"], elf["machine"]) != want:
                    report.fail(label, f"ELF 架构与 ABI {abi} 不匹配: class={elf['class']} machine={elf['machine']} "
                                       f"（期望 class={want[0]} machine={want[1]}），大小 {size} B")
                elif lib == "liblegado_node.so" and elf["type"] != 3:
                    report.fail(label, f"liblegado_node.so 应为 PIE 可执行（ET_DYN=3），实际 e_type={elf['type']}，大小 {size} B")
                else:
                    sym = {True: "含 SHT_SYMTAB", False: "无 SHT_SYMTAB（已 strip）", None: "节头不可判定"}[elf["has_symtab"]]
                    report.ok(label, f"ELF 合法（ABI {abi} 匹配，{sym}），大小 {size} B，sha256={digest}")

            # 与 manifest 的 size/sha256 对比并区分差异原因
            meta = files_meta.get(abi, {}).get(lib) if isinstance(files_meta.get(abi), dict) else None
            if not isinstance(meta, dict):
                report.warn(label, "manifest 未提供该文件的大小/哈希，跳过对比")
                continue
            m_size, m_sha = meta.get("size"), meta.get("sha256")
            if digest == m_sha:
                if size != m_size:
                    report.fail(label, f"哈希与 manifest 一致但大小不符: APK {size} B != manifest {m_size} B")
                else:
                    report.ok(label, f"与 manifest 完全一致（{size} B, sha256={digest}）")
                continue

            # 哈希不同：区分 AGP strip 与无法解释的差异
            diff = m_size - size if isinstance(m_size, int) else None
            if isinstance(m_size, int) and size > m_size:
                report.fail(label, f"SHA-256 与 manifest 不同，且 APK 大小 {size} B 大于 manifest {m_size} B，"
                                   f"无法用 AGP strip 解释（疑似被替换/追加）: apk={digest} manifest={m_sha}")
            elif isinstance(m_size, int) and size == m_size:
                report.fail(label, f"SHA-256 与 manifest 不同但大小同为 {size} B，非 strip 可解释: "
                                   f"apk={digest} manifest={m_sha}")
            elif elf is not None and elf["has_symtab"] is False:
                note = ""
                if lib == "liblegado_node.so":
                    note = "；注意 Gradle 对 liblegado_node.so 配置了 keepDebugSymbols，正常不应被 strip，请核对配置"
                report.warn(label, f"SHA-256 与 manifest 不同，大小 {size} B（manifest {m_size} B，减少 {diff} B），"
                                   f"ELF 无 SHT_SYMTAB，符合 AGP strip 去符号特征，不视为无条件失败{note}；"
                                   f"apk={digest} manifest={m_sha}")
            else:
                report.fail(label, f"SHA-256 与 manifest 不同，大小 {size} B（manifest {m_size} B），"
                                   f"但 ELF 仍含符号表或不可解析，差异原因不明: apk={digest} manifest={m_sha}")


def check_licenses(report: Report, zf: zipfile.ZipFile, names: set[str], manifest: dict | None) -> None:
    """检查 Node LICENSE 与 NDK NOTICE 随包、非空、与仓库许可证一致、与 manifest.licenses 一致。"""
    label = "许可证"
    if not LICENSE_DIR.is_dir():
        report.fail(label, f"缺少生成器许可证目录: {LICENSE_DIR}")
        license_dir_files: list[str] = []
    else:
        license_dir_files = sorted(p.name for p in LICENSE_DIR.iterdir() if p.is_file())
        if NODE_LICENSE_NAME not in license_dir_files:
            report.fail(label, f"许可证目录缺少 {NODE_LICENSE_NAME}: {LICENSE_DIR}")
    expected = sorted(set(license_dir_files) | {NODE_LICENSE_NAME} | set(NDK_NOTICE_NAMES))

    repo_hashes: dict[str, str] = {}
    for fname in license_dir_files:
        repo_hashes[fname] = sha256_file(LICENSE_DIR / fname)

    for fname in expected:
        entry = EMBEDDED_DIR + fname
        if entry not in names:
            report.fail(entry, "缺失（APK 内无此许可证/声明文件）")
            continue
        size, digest = hash_entry(zf, entry)
        if size == 0:
            report.fail(entry, "文件为空（0 字节）")
            continue
        if fname in repo_hashes and digest != repo_hashes[fname]:
            report.fail(entry, f"内容与仓库许可证不一致: apk={digest} repo={repo_hashes[fname]}（大小 {size} B）")
        else:
            origin = "与仓库许可证逐字节一致" if fname in repo_hashes else "非空（NDK 声明，未与本地比对）"
            report.ok(entry, f"{origin}，大小 {size} B，sha256={digest}")

    if isinstance(manifest, dict) and isinstance(manifest.get("licenses"), list):
        listed = [x for x in manifest["licenses"] if isinstance(x, str)]
        missing = sorted(set(expected) - set(listed))
        extra = sorted(set(listed) - set(expected))
        if missing:
            report.fail("manifest.licenses", f"缺少预期许可证条目: {missing}")
        if extra:
            report.fail("manifest.licenses", f"含预期之外的许可证条目: {extra}")
        if not missing and not extra:
            report.ok("manifest.licenses", f"与随包许可证集合一致: {sorted(listed)}")

    # assets/embedded_node 下的额外文件提示
    expected_entries = {EMBEDDED_DIR + x for x in expected} | {MANIFEST_ENTRY}
    extra_entries = sorted(n for n in names if n.startswith(EMBEDDED_DIR) and not n.endswith("/") and n not in expected_entries)
    if extra_entries:
        report.warn("assets/embedded_node", f"存在清单与预期之外的文件: {extra_entries}")


def _is_canonical_sha512_sri(value: object) -> bool:
    """与 AndroidDshPackage.isValidIntegrity 一致：规范 sha512 base64（64 字节、标准填充）。"""
    if not isinstance(value, str):
        return False
    match = LOCK_SHA512_SRI.fullmatch(value)
    if match is None:
        return False
    body = match.group(1)
    try:
        raw = base64.b64decode(body, validate=True)
    except (ValueError, binascii.Error):
        return False
    return len(raw) == 64 and base64.b64encode(raw).decode("ascii") == body


def _lock_package_name_problem(name: object) -> str | None:
    """与 AndroidDshDependencies 的包名校验一致。"""
    if not isinstance(name, str) or not name:
        return "包名必须是非空字符串"
    if len(name) > LOCK_MAX_NAME_LENGTH:
        return f"包名过长（{len(name)} > {LOCK_MAX_NAME_LENGTH}）"
    if LOCK_CONTROL_CHAR.search(name):
        return "包名含控制字符"
    if "\\" in name:
        return "包名不得含反斜杠"
    if ".." in name:
        return "包名不得含 '..'"
    if name.strip() != name:
        return "包名首尾不得有空白"
    scoped = LOCK_SCOPED_NAME.fullmatch(name)
    if scoped is not None:
        if scoped.group(1).endswith(".") or scoped.group(2).endswith("."):
            return "包名分段不得以 '.' 结尾"
        return None
    if LOCK_UNSCOPED_NAME.fullmatch(name) is not None and not name.endswith("."):
        return None
    return "不是合法的 npm 包名"


def _lock_path_segment_problem(segment: str) -> str | None:
    """与安装器 _validatePathSegment 一致。"""
    if not segment:
        return "路径含空段"
    if len(segment) > LOCK_MAX_SEGMENT_LENGTH:
        return f"路径段过长（{len(segment)} > {LOCK_MAX_SEGMENT_LENGTH}）"
    if segment in (".", ".."):
        return f"路径段不得为 {segment!r}"
    if segment.endswith(".") or segment.endswith(" "):
        return f"路径段不得以 '.' 或空格结尾: {segment!r}"
    if segment.startswith(" "):
        return f"路径段不得以空格开头: {segment!r}"
    if LOCK_ILLEGAL_SEGMENT_CHAR.search(segment):
        return f"路径段含非法字符: {segment!r}"
    if segment.split(".")[0].upper() in LOCK_WINDOWS_RESERVED:
        return f"路径段使用了 Windows 保留名: {segment!r}"
    return None


def _lock_package_path_problem(path: object, name: str) -> str | None:
    """与安装器 _parsePath 一致：安全相对路径、node_modules 交替结构、末级包名与 name 一致。"""
    if not isinstance(path, str) or not path:
        return "path 必须是非空字符串"
    if len(path) > LOCK_MAX_PATH_LENGTH:
        return f"path 过长（{len(path)} > {LOCK_MAX_PATH_LENGTH}）"
    if LOCK_CONTROL_CHAR.search(path):
        return "path 含控制字符"
    if "\\" in path:
        return "path 不得含反斜杠"
    if path.startswith("/") or LOCK_WINDOWS_DRIVE.match(path):
        return "path 必须是相对路径"
    if path.endswith("/"):
        return "path 不得以 '/' 结尾"
    segments = path.split("/")
    for segment in segments:
        problem = _lock_path_segment_problem(segment)
        if problem:
            return problem
    if len(segments) < 2 or segments[0] != "node_modules":
        return "path 必须以 node_modules/ 开头"
    cursor = 1
    last = ""
    while True:
        if cursor >= len(segments):
            return "path 的包段不完整"
        if segments[cursor].startswith("@"):
            if cursor + 1 >= len(segments):
                return "path 的作用域包名不完整"
            package = f"{segments[cursor]}/{segments[cursor + 1]}"
            cursor += 2
        else:
            package = segments[cursor]
            cursor += 1
        problem = _lock_package_name_problem(package)
        if problem:
            return f"path 中的包名无效（{problem}）"
        last = package
        if cursor == len(segments):
            break
        if segments[cursor] != "node_modules":
            return "path 的包名之间必须由 node_modules 交替"
        cursor += 1
        if cursor == len(segments):
            return "path 不得以 node_modules 结尾"
    if path == LOCK_MAIN_PACKAGE_PATH:
        return f"path 不得为 {LOCK_MAIN_PACKAGE_PATH}（主包由安装器落位）"
    if last != name:
        return f"path 末级包名 {last!r} 与 name {name!r} 不一致"
    return None


def _lock_official_uri(name: str, version: str) -> str:
    unscoped = name.split("/", 1)[1] if name.startswith("@") else name
    return f"https://{OFFICIAL_NPM_HOST}/{name}/-/{unscoped}-{version}.tgz"


def check_lock(report: Report, zf: zipfile.ZipFile, names: set[str], gen) -> None:
    """检查 Flutter 锁资产随包、符合 Dart 实际 schema，并满足 Android 产品约束。"""
    label = "DSH 锁资产"
    entry = None
    if LOCK_ENTRY in names:
        entry = LOCK_ENTRY
    elif LOCK_ENTRY_FALLBACK in names:
        entry = LOCK_ENTRY_FALLBACK
        report.info(label, f"在 {entry} 找到锁文件（非 Flutter 默认资产前缀，仅提示）")
    if entry is None:
        report.fail(label, f"缺少 {LOCK_ENTRY}（对应 pubspec 资产 assets/dsh/android-dsh-lock.json）")
        return

    raw = read_entry(zf, entry)
    digest = hashlib.sha256(raw).hexdigest()
    report.info(label, f"{entry} 大小 {len(raw)} B，sha256={digest}")
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        report.fail(label, f"{entry} 不是合法 UTF-8 JSON: {exc}")
        return
    if not isinstance(doc, dict):
        report.fail(label, f"{entry} 顶层必须是 JSON 对象")
        return

    problems: list[str] = []
    if type(doc.get("schemaVersion")) is not int or doc["schemaVersion"] != 1:
        problems.append(f"schemaVersion 应为 1，实际 {doc.get('schemaVersion')!r}")
    want_node = expected_node_version(gen.RELEASE_TAG)
    node_version = doc.get("nodeVersion")
    if node_version != want_node:
        problems.append(f"nodeVersion 应为 {want_node!r}（来自生成器 RELEASE_TAG {gen.RELEASE_TAG!r}），实际 {node_version!r}")

    baseline = doc.get("baseline")
    baseline_version: str | None = None
    if not isinstance(baseline, dict):
        problems.append("baseline 必须是对象（含 version、integrity、unpackedBytes）")
    else:
        version = baseline.get("version")
        if not isinstance(version, str) or LOCK_BASELINE_VERSION.fullmatch(version) is None:
            problems.append(f"baseline.version 必须是规范版本（如 0.3.0 或 0.3.0-rc.3），实际 {version!r}")
        else:
            baseline_version = version
        if not _is_canonical_sha512_sri(baseline.get("integrity")):
            problems.append("baseline.integrity 必须是规范 sha512-<base64> SRI（解码 64 字节、标准填充）")
        unpacked = baseline.get("unpackedBytes")
        if type(unpacked) is not int or unpacked < 0 or unpacked > LOCK_MAX_UNPACKED_BYTES:
            problems.append(f"baseline.unpackedBytes 必须是 0..{LOCK_MAX_UNPACKED_BYTES} 的整数，实际 {unpacked!r}")

    entry_rel = doc.get("entry")
    if not isinstance(entry_rel, str) or not entry_rel or entry_rel.startswith("/") or "\\" in entry_rel \
            or "\x00" in entry_rel or any(part in ("", ".", "..") for part in entry_rel.split("/")):
        problems.append(f"entry 必须是安全的相对路径（如 lib/bin.js），实际 {entry_rel!r}")

    deps = doc.get("dependencies")
    if not isinstance(deps, dict) or not deps:
        problems.append("dependencies 必须是非空对象")
        deps = None
    else:
        for dep_name, dep_value in deps.items():
            if not isinstance(dep_name, str) or not dep_name or not isinstance(dep_value, str) or not dep_value:
                problems.append(f"dependencies 条目必须为非空字符串键值，实际 {dep_name!r}: {dep_value!r}")
    optional = doc.get("optionalDependencies")
    if not isinstance(optional, dict):
        problems.append("optionalDependencies 必须是对象（可为空 {}）")
    else:
        for dep_name, dep_value in optional.items():
            if not isinstance(dep_name, str) or not dep_name or not isinstance(dep_value, str) or not dep_value:
                problems.append(f"optionalDependencies 条目必须为非空字符串键值，实际 {dep_name!r}: {dep_value!r}")

    packages = doc.get("packages")
    entries: list[dict] = []
    if not isinstance(packages, list) or not packages:
        problems.append("packages 必须是非空数组")
    elif len(packages) > LOCK_MAX_PACKAGES:
        problems.append(f"packages 条目过多（{len(packages)} > {LOCK_MAX_PACKAGES}）")
    else:
        seen_paths: set[str] = set()
        for index, item in enumerate(packages):
            if not isinstance(item, dict):
                problems.append(f"packages[{index}] 必须是对象")
                continue
            missing = [f for f in ("path", "name", "version", "uri", "integrity")
                       if not isinstance(item.get(f), str) or not item[f]]
            if missing:
                problems.append(f"packages[{index}] 缺少或含非法字段: {', '.join(missing)}（须为非空字符串）")
                continue
            path, name, version, uri, integrity = (item[f] for f in ("path", "name", "version", "uri", "integrity"))
            entries.append(item)
            tag = f"packages[{index}] {name}"

            name_problem = _lock_package_name_problem(name)
            if name_problem:
                problems.append(f"{tag}: {name_problem}")
            path_problem = _lock_package_path_problem(path, name)
            if path_problem:
                problems.append(f"{tag}: {path_problem}")
            if path in seen_paths:
                problems.append(f"{tag}: path 重复: {path}")
            else:
                seen_paths.add(path)
            if LOCK_PACKAGE_VERSION.fullmatch(version) is None:
                problems.append(f"{tag}: version 必须是合法 semver，实际 {version!r}")
            if name_problem is None and LOCK_PACKAGE_VERSION.fullmatch(version) is not None:
                expected_uri = _lock_official_uri(name, version)
                if uri != expected_uri:
                    problems.append(f"{tag}: uri 必须是官方 npm tarball {expected_uri!r}，实际 {uri!r}")
            elif not uri.startswith(f"https://{OFFICIAL_NPM_HOST}/"):
                problems.append(f"{tag}: uri 必须指向官方 npm registry，实际 {uri!r}")
            if not _is_canonical_sha512_sri(integrity):
                problems.append(f"{tag}: integrity 必须是规范 sha512-<base64> SRI（解码 64 字节、标准填充）")
            if name.startswith(LOCK_NODE_ADDON_PREFIX):
                problems.append(f"{tag}: 纯 JS 锁不得包含原生包 {LOCK_NODE_ADDON_PREFIX}*")
            elif LOCK_NODE_ADDON_PREFIX in path:
                problems.append(f"{tag}: path 不得包含 {LOCK_NODE_ADDON_PREFIX}* 原生包")
            # 子包三张依赖表（无则 {}）：只查存在、对象结构与键值字符串，不查表内具体内容。
            for table in LOCK_PACKAGE_DEPENDENCY_TABLES:
                if table not in item:
                    problems.append(f"{tag}: 缺少依赖表 {table}（无则应为 {{}}）")
                    continue
                mapping = item[table]
                if not isinstance(mapping, dict):
                    problems.append(f"{tag}: {table} 必须是对象（无则应为 {{}}）")
                    continue
                for dep_name, dep_value in mapping.items():
                    if not isinstance(dep_name, str) or not dep_name \
                            or not isinstance(dep_value, str) or not dep_value:
                        problems.append(f"{tag}: {table} 键值必须是非空字符串，实际 {dep_name!r}: {dep_value!r}")

    if entries:
        for required in LOCK_REQUIRED_RUNTIME_PACKAGES:
            if not any(it["name"] == required for it in entries):
                problems.append(f"packages 缺少必需包 {required}（按需加载，不能只写在 dependencies 声明里，须有实际包条目）")
        sdk_entries = [it for it in entries if it["name"] == LOCK_SDK_MINIMAL]
        sdk_path = f"node_modules/{LOCK_SDK_MINIMAL}"
        if not sdk_entries:
            problems.append(f"packages 缺少配置包 {LOCK_SDK_MINIMAL}（Node 24 启动依赖它加载 cordis.patch.yml）")
        elif baseline_version is not None and not any(
                it["version"] == baseline_version and it["path"] == sdk_path for it in sdk_entries):
            actual = [(it["version"], it["path"]) for it in sdk_entries]
            problems.append(f"{LOCK_SDK_MINIMAL} 必须以版本 {baseline_version} 位于 {sdk_path}，实际 {actual}")
        for required in LOCK_REQUIRED_WEB_PACKAGES:
            required_path = f"node_modules/{required}"
            located = [it for it in entries if it["name"] == required]
            if not located:
                problems.append(f"packages 缺少必需包 {required}"
                                f"（Web 入口依赖，须有实际包条目，不能只写在 dependencies 声明里）")
            elif baseline_version is not None and not any(
                    it["version"] == baseline_version and it["path"] == required_path for it in located):
                actual = [(it["version"], it["path"]) for it in located]
                problems.append(f"{required} 必须以版本 {baseline_version} 位于 {required_path}，实际 {actual}")
            elif baseline_version is None and not any(it["path"] == required_path for it in located):
                actual = [it["path"] for it in located]
                problems.append(f"{required} 必须位于 {required_path}，实际 {actual}")
        if baseline_version is not None:
            if deps is not None and deps.get(LOCK_SDK_MINIMAL) != baseline_version:
                problems.append(f"dependencies[{LOCK_SDK_MINIMAL!r}] 必须为基线版本 {baseline_version!r}，"
                                f"实际 {deps.get(LOCK_SDK_MINIMAL)!r}")
            for it in entries:
                if it["name"].startswith("@deepseek-ai/dsh-") and it["version"] != baseline_version:
                    problems.append(f"{it['name']} 版本 {it['version']!r} 必须与基线 {baseline_version!r} 同版")
            if deps is not None:
                for dep_name, dep_value in deps.items():
                    if isinstance(dep_name, str) and isinstance(dep_value, str) \
                            and dep_name.startswith("@deepseek-ai/dsh-") and dep_value != baseline_version:
                        problems.append(f"dependencies[{dep_name!r}]={dep_value!r} 必须与基线 {baseline_version!r} 同版")

    if problems:
        limit = 60
        for p in problems[:limit]:
            report.fail(label, p)
        if len(problems) > limit:
            report.fail(label, f"另有 {len(problems) - limit} 项锁清单问题未逐条列出")
    else:
        report.ok(label, f"{entry} 随包、符合 Dart schema 与产品约束（nodeVersion={node_version}，"
                         f"baseline={baseline['version']}，packages={len(packages)} 项）")


def forbidden_reason(entry: str) -> str | None:
    """判断 APK 条目是否属于禁止随包内容；合法项（Flutter 资产、锁 json 等）返回 None。"""
    if entry.endswith("/"):
        return None
    parts = entry.split("/")
    base = parts[-1]
    lower = entry.lower()
    base_lower = base.lower()

    # 首启下载的 DSH JS 包
    if "node_modules" in parts or "@deepseek-ai" in lower:
        return "DSH JS 包（node_modules / @deepseek-ai）"
    if base_lower.endswith(".tgz") and ("dsh" in base_lower or "deepseek" in base_lower):
        return "DSH npm tarball"
    # PRoot / Termux / Ubuntu rootfs
    if "proot" in lower:
        return "PRoot"
    if "termux" in lower:
        return "Termux"
    if "rootfs" in lower or "ubuntu" in lower:
        return "Linux rootfs/Ubuntu"
    # Windows runtime / PyPI wheel
    if base_lower.endswith(".whl"):
        return "Python wheel"
    if "deepseek_harness_runtime" in lower or "deepseek-harness-runtime" in lower or "deepseek-harness-sdk-runtime" in lower:
        return "deepseek-harness runtime 二进制/wheel"
    # Linux 用户态运行时
    if base_lower.startswith("libpython") or any(p.startswith("python3") for p in parts):
        return "Linux Python runtime"
    if "busybox" in lower:
        return "Linux busybox"
    if "usr/bin/" in lower or base_lower in ("bash", "sh") and entry.startswith(("bin/", "usr/")):
        return "Linux 用户态二进制"
    # 伴侣脚本
    if base in COMPANION_BASENAMES:
        return "伴侣/stub/probe 脚本"
    if base.startswith(("mobile_", "test_mobile_")) and base.endswith(".py"):
        return "伴侣脚本（mobile_*.py）"
    return None


def scan_forbidden(report: Report, names: set[str]) -> None:
    hits: list[tuple[str, str]] = []
    for entry in sorted(names):
        reason = forbidden_reason(entry)
        if reason:
            hits.append((entry, reason))
    if not hits:
        report.ok("禁止随包内容", f"未发现 DSH JS/PRoot/Linux runtime/wheel/伴侣脚本（扫描 {len(names)} 个条目）")
        return
    report.fail("禁止随包内容", f"发现 {len(hits)} 个禁止条目")
    for entry, reason in hits[:50]:
        report.fail("禁止随包内容", f"{reason}: {entry}")
    if len(hits) > 50:
        report.fail("禁止随包内容", f"……其余 {len(hits) - 50} 个禁止条目已省略")


def check_apk(apk: Path, requested_abis: list[str] | None) -> int:
    if not apk.is_file():
        print(f"[check-apk] 失败: APK 不存在或不是文件: {apk}", file=sys.stderr)
        return 2
    try:
        gen = load_generator()
    except Exception as exc:  # noqa: BLE001 - 生成器缺失/损坏时无法核对常量
        print(f"[check-apk] 失败: 无法载入生成器 {GENERATOR_PATH}: {exc}", file=sys.stderr)
        return 2
    try:
        zf = zipfile.ZipFile(apk)
    except (zipfile.BadZipFile, OSError) as exc:
        print(f"[check-apk] 失败: 无法作为 zip 读取 APK {apk}: {exc}", file=sys.stderr)
        return 2

    report = Report()
    with zf:
        apk_size = apk.stat().st_size
        apk_sha = sha256_file(apk)
        print("== APK ==")
        print(f"路径: {apk}")
        print(f"大小: {apk_size} 字节")
        print(f"SHA-256: {apk_sha}")

        names = {n for n in zf.namelist() if not n.endswith("/")}

        # 1. manifest
        manifest: dict | None = None
        if MANIFEST_ENTRY not in names:
            report.fail("manifest", f"缺少 {MANIFEST_ENTRY}")
        else:
            m_size, m_sha = hash_entry(zf, MANIFEST_ENTRY)
            report.info("manifest", f"{MANIFEST_ENTRY} 大小 {m_size} B，sha256={m_sha}")
            try:
                loaded = json.loads(read_entry(zf, MANIFEST_ENTRY).decode("utf-8"))
            except (UnicodeDecodeError, ValueError) as exc:
                report.fail("manifest", f"不是合法 UTF-8 JSON: {exc}")
                loaded = None
            if loaded is not None:
                manifest = check_manifest(report, loaded, gen)
                if isinstance(manifest, dict):
                    print("\n== manifest 摘要 ==")
                    for key in ("release", "zip", "zipSha256", "libcxx", "ndkVersion", "abis", "licenses"):
                        print(f"{key}: {json.dumps(manifest.get(key), ensure_ascii=False)}")

        # 2. ABI 与 .so
        print("\n== 内置 Node 库 ==")
        check_abis(report, zf, names, manifest, requested_abis)

        # 3. 许可证
        print("\n== 随包许可证 ==")
        check_licenses(report, zf, names, manifest)

        # 4. Flutter 锁资产
        print("\n== DSH 锁资产 ==")
        check_lock(report, zf, names, gen)

        # 5. 禁止随包内容
        scan_forbidden(report, names)

    report.dump()
    fails, warns = report.count("FAIL"), report.count("WARN")
    print(f"\n结论: {'通过' if fails == 0 else '未通过'}（FAIL={fails}, WARN={warns}）")
    return 0 if fails == 0 else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="离线验收 Android 单 APK：内置 Node/许可/锁资产与禁止随包内容（只读 zip，不执行 APK 代码）")
    parser.add_argument("apk", help="待验收 APK 文件路径")
    parser.add_argument("--abi", action="append", dest="abis", default=None,
                        help="预期 ABI，可重复（如 --abi arm64-v8a --abi x86_64）；默认取 manifest.abis")
    args = parser.parse_args(argv)
    if args.abis:
        bad = [a for a in args.abis if a not in KNOWN_ABIS]
        if bad:
            parser.error(f"未知 ABI: {bad}；可用: {list(KNOWN_ABIS)}")
    return check_apk(Path(args.apk), args.abis)


if __name__ == "__main__":
    sys.exit(main())
