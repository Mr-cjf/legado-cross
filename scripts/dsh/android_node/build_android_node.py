#!/usr/bin/env python3
"""legado-cross Android 原生 Node CLI 运行器构建脚本（Python 3 标准库，无第三方依赖）。

职责（幂等，可离线复用已校验缓存）：

1. 下载并校验官方 digidem/nodejs-mobile Android 发行包（v24.24.0-0，固定大小与 SHA-256）。
   网络慢时使用标准 HTTP Range 并发分块下载（每块校验 Content-Range），已完成块记录在
   缓存旁路状态文件，可断点续传；下载完成后必须通过整包大小 + SHA-256 校验才落盘为正式缓存。
2. 从 zip 中提取各 ABI 的 libnode.so、libc++_shared.so、node.h 等头文件与 LICENSE。
3. 用 Android NDK clang++ 编译极小的 PIE CLI 主入口（调用 node::Start(argc, argv)），
   输出命名为 liblegado_node.so（DT_RUNPATH=$ORIGIN），与 libnode.so、libc++_shared.so 一起
   放入输出目录，供 Gradle 打包进 APK 的 nativeLibraryDir（useLegacyPackaging=true）。
4. LICENSE 输出到 assets 目录。

缓存位置：环境变量 LEGADO_NODEJS_MOBILE_CACHE，默认 Windows 为
%LOCALAPPDATA%\\legado-cross\\nodejs-mobile，其他系统为 ~/.cache/legado-cross/nodejs-mobile。
已校验的 zip 不会重复下载；离线构建只要缓存命中即可完成。

独立使用::

    python3 build_android_node.py --out-jni <dir> --out-assets <dir> [--abi arm64-v8a ...]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

RELEASE_TAG = "v24.24.0-0"
ZIP_NAME = "nodejs-mobile-android-24.24.0-0.zip"
ZIP_URL = f"https://github.com/digidem/nodejs-mobile/releases/download/{RELEASE_TAG}/{ZIP_NAME}"
ZIP_SIZE = 78653788
ZIP_SHA256 = "8d563b4b51c3308a5ae97553294c890725b0bd71d7a2d24a2ba77d74115dbbc7"

# 首选 arm64-v8a、x86_64；armeabi-v7a 仅在发行包实际包含时纳入。
DEFAULT_ABIS = ("arm64-v8a", "x86_64", "armeabi-v7a")
ANDROID_API = 24  # 与 Flutter minSdk 24 一致
CHUNK_SIZE = 2 * 1024 * 1024
DOWNLOAD_WORKERS = 16
CHUNK_RETRIES = 10

# ABI -> NDK clang 目标三元组（API 24）
ABI_TARGETS = {
    "arm64-v8a": f"aarch64-linux-android{ANDROID_API}",
    "x86_64": f"x86_64-linux-android{ANDROID_API}",
    "armeabi-v7a": f"armv7a-linux-androideabi{ANDROID_API}",
}

# ABI -> NDK sysroot 中 libc++_shared.so 所在目录名（发行包未携带 libc++_shared.so，由 NDK 提供）
ABI_NDK_LIBCXX_DIR = {
    "arm64-v8a": "aarch64-linux-android",
    "x86_64": "x86_64-linux-android",
    "armeabi-v7a": "arm-linux-androideabi",
}

LICENSE_DIR = Path(__file__).resolve().parent / "licenses"

CLI_SOURCE = r"""// legado-cross Android 原生 Node CLI 主入口（MIT）。
// 正常路径：仅保留 SDK 直接 argv 与退出码，标准输入输出走继承的 stdin/stdout/stderr。
// 特殊短入口：仅当 argv 恰为 "--legado-lock-fd"（argc == 2）时，对继承的 fd 3
// 执行 fstat 常规文件确认与 flock(3, LOCK_EX | LOCK_NB) 非阻塞独占锁：
// 成功返回 0，锁被占用（EAGAIN/EWOULDBLOCK）返回 1，其余错误返回 2，EINTR 重试。
// 不接收文件名或额外参数，不执行外部命令；其余任何 argv 都交给 node::Start。
#include <node.h>

#include <cerrno>
#include <cstring>
#include <sys/file.h>
#include <sys/stat.h>

namespace {

int AcquireInheritedLock() {
    struct stat st;
    if (fstat(3, &st) != 0) {
        return 2;
    }
    if (!S_ISREG(st.st_mode)) {
        return 2;
    }
    int rc = 0;
    do {
        rc = flock(3, LOCK_EX | LOCK_NB);
    } while (rc != 0 && errno == EINTR);
    if (rc == 0) {
        return 0;
    }
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
        return 1;
    }
    return 2;
}

}  // namespace

int main(int argc, char* argv[]) {
    if (argc >= 2 && std::strcmp(argv[1], "--legado-lock-fd") == 0) {
        if (argc != 2) {
            return 2;
        }
        return AcquireInheritedLock();
    }
    return node::Start(argc, argv);
}
"""


def cache_root() -> Path:
    override = os.environ.get("LEGADO_NODEJS_MOBILE_CACHE")
    if override:
        return Path(override).expanduser()
    if platform.system() == "Windows":
        base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
        return Path(base) / "legado-cross" / "nodejs-mobile"
    base = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(base) / "legado-cross" / "nodejs-mobile"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            b = f.read(1024 * 1024)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def verify_zip(path: Path) -> bool:
    if not path.is_file() or path.stat().st_size != ZIP_SIZE:
        return False
    return sha256_file(path) == ZIP_SHA256


class _ChunkState:
    """分块下载进度状态（已完成块索引），用于断点续传。"""

    def __init__(self, state_path: Path, total: int):
        self.path = state_path
        self.lock = threading.Lock()
        self.data = {"url": ZIP_URL, "total": total, "done": []}
        if state_path.is_file():
            try:
                loaded = json.loads(state_path.read_text(encoding="utf-8"))
                if loaded.get("url") == ZIP_URL and loaded.get("total") == total:
                    self.data = loaded
            except (ValueError, OSError):
                pass
        self.done = set(int(i) for i in self.data.get("done", []))

    def mark(self, idx: int) -> None:
        with self.lock:
            self.done.add(idx)
            self.data["done"] = sorted(self.done)
            tmp = self.path.with_suffix(self.path.suffix + ".tmp")
            tmp.write_text(json.dumps(self.data), encoding="utf-8")
            os.replace(tmp, self.path)


def _fetch_chunk(url: str, start: int, end: int, total: int, out_path: Path, timeout: float) -> None:
    """下载 [start, end] 区间并写入 out_path 的对应偏移，校验 206 与 Content-Range。"""
    req = urllib.request.Request(
        url,
        headers={
            "Range": f"bytes={start}-{end}",
            "User-Agent": "legado-cross-android-node/1",
            "Accept-Encoding": "identity",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        if resp.status != 206:
            raise RuntimeError(f"服务器未按 Range 返回 206（实际 {resp.status}）")
        cr = resp.headers.get("Content-Range", "")
        # 形如 bytes 0-2097151/78653788
        if not cr.startswith("bytes "):
            raise RuntimeError(f"缺少 Content-Range 头: {cr!r}")
        span, _, total_s = cr[len("bytes "):].partition("/")
        a, _, b = span.partition("-")
        if int(total_s) != total or int(a) != start or int(b) != end:
            raise RuntimeError(f"Content-Range 不匹配: 期望 {start}-{end}/{total}，实际 {cr!r}")
        pos = start
        remaining = end - start + 1
        with out_path.open("r+b") as f:
            f.seek(start)
            while remaining > 0:
                buf = resp.read(min(256 * 1024, remaining))
                if not buf:
                    raise RuntimeError(f"区间 {start}-{end} 提前结束，已写 {pos - start} 字节")
                f.write(buf)
                pos += len(buf)
                remaining -= len(buf)
        if pos != end + 1:
            raise RuntimeError(f"区间 {start}-{end} 写入长度不符: {pos - start}")


def _download_chunk_with_retry(idx: int, url: str, start: int, end: int, total: int,
                               part_path: Path, timeout: float) -> None:
    last_err: Exception | None = None
    for attempt in range(CHUNK_RETRIES):
        try:
            _fetch_chunk(url, start, end, total, part_path, timeout)
            return
        except Exception as exc:  # noqa: BLE001 - 网络错误种类多，统一重试
            last_err = exc
            time.sleep(min(10.0, 1.0 * (2 ** attempt)))
    raise RuntimeError(f"分块 {idx}（{start}-{end}）重试 {CHUNK_RETRIES} 次仍失败: {last_err}")


def _probe(url: str, timeout: float) -> tuple[int, bool]:
    """HEAD 探测总大小与是否支持 Range；不支持时回退单流下载。"""
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "legado-cross-android-node/1"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        size = int(resp.headers.get("Content-Length", "0"))
        ranges = resp.headers.get("Accept-Ranges", "").lower()
    return size, ("bytes" in ranges)


def _download_single(url: str, part_path: Path, total: int, timeout: float) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "legado-cross-android-node/1"})
    written = 0
    with urllib.request.urlopen(req, timeout=timeout) as resp, part_path.open("wb") as f:
        while True:
            buf = resp.read(1024 * 1024)
            if not buf:
                break
            f.write(buf)
            written += len(buf)
            if written % (8 * 1024 * 1024) < 1024 * 1024:
                print(f"[node-dl] {written}/{total} 字节", flush=True)
    if written != total:
        raise RuntimeError(f"单流下载大小不符: {written} != {total}")


def ensure_zip(cache_dir: Path, timeout: float = 60.0) -> Path:
    cache_dir.mkdir(parents=True, exist_ok=True)
    zip_path = cache_dir / ZIP_NAME
    if verify_zip(zip_path):
        print(f"[node-dl] 命中已校验缓存: {zip_path}", flush=True)
        return zip_path
    if zip_path.exists():
        print(f"[node-dl] 缓存校验失败，重新下载: {zip_path}", flush=True)
        zip_path.unlink()

    part_path = cache_dir / (ZIP_NAME + ".part")
    state_path = cache_dir / (ZIP_NAME + ".part.json")

    size, supports_range = _probe(ZIP_URL, timeout)
    if size != ZIP_SIZE:
        raise RuntimeError(f"远端大小不符: {size} != {ZIP_SIZE}")
    if not supports_range:
        print("[node-dl] 服务器不支持 Range，回退单流下载", flush=True)
        _download_single(ZIP_URL, part_path, ZIP_SIZE, timeout)
    else:
        state = _ChunkState(state_path, ZIP_SIZE)
        with part_path.open("ab") as f:
            if f.tell() != ZIP_SIZE:
                f.truncate(ZIP_SIZE)
        total_chunks = (ZIP_SIZE + CHUNK_SIZE - 1) // CHUNK_SIZE
        pending = [i for i in range(total_chunks) if i not in state.done]
        print(f"[node-dl] 分块下载 {ZIP_NAME}: 共 {total_chunks} 块，剩余 {len(pending)} 块，"
              f"并发 {DOWNLOAD_WORKERS}，缓存 {cache_dir}", flush=True)
        queue_lock = threading.Lock()
        queue = list(pending)
        errors: list[Exception] = []
        progress = {"done": total_chunks - len(pending)}
        progress_lock = threading.Lock()
        started = time.time()

        def worker() -> None:
            while True:
                with queue_lock:
                    if not queue or errors:
                        return
                    idx = queue.pop(0)
                start = idx * CHUNK_SIZE
                end = min(ZIP_SIZE - 1, start + CHUNK_SIZE - 1)
                try:
                    _download_chunk_with_retry(idx, ZIP_URL, start, end, ZIP_SIZE, part_path, timeout)
                except Exception as exc:  # noqa: BLE001
                    with queue_lock:
                        errors.append(exc)
                    return
                state.mark(idx)
                with progress_lock:
                    progress["done"] += 1
                    if progress["done"] % 4 == 0 or progress["done"] == total_chunks:
                        print(f"[node-dl] 进度 {progress['done']}/{total_chunks} 块 "
                              f"({time.time() - started:.0f}s)", flush=True)

        threads = [threading.Thread(target=worker, daemon=True)
                   for _ in range(min(DOWNLOAD_WORKERS, max(1, len(pending))))]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        if errors:
            raise RuntimeError(f"分块下载失败（可重跑续传）: {errors[0]}")

    if not verify_zip(part_path):
        actual = sha256_file(part_path) if part_path.is_file() else "<缺失>"
        raise RuntimeError(f"下载文件校验失败: size={part_path.stat().st_size if part_path.is_file() else 0} "
                           f"sha256={actual}")
    os.replace(part_path, zip_path)
    for p in (state_path, state_path.with_suffix(state_path.suffix + ".tmp")):
        if p.exists():
            p.unlink()
    print(f"[node-dl] 下载完成并通过 SHA-256 校验: {zip_path}", flush=True)
    return zip_path


def find_ndk(explicit: str | None) -> Path:
    candidates: list[Path] = []
    if explicit:
        candidates.append(Path(explicit))
    for env in ("ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "NDK_HOME"):
        v = os.environ.get(env)
        if v:
            candidates.append(Path(v))
    sdk_roots: list[Path] = []
    for env in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        v = os.environ.get(env)
        if v:
            sdk_roots.append(Path(v))
    # local.properties 的 sdk.dir（脚本位于 scripts/dsh/android_node/）
    repo_root = Path(__file__).resolve().parents[3]
    lp = repo_root / "apps" / "reader" / "android" / "local.properties"
    if lp.is_file():
        for line in lp.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.strip().startswith("sdk.dir="):
                sdk_roots.append(Path(line.split("=", 1)[1].strip().replace("\\\\", "\\")))
    for sdk in sdk_roots:
        ndk_dir = sdk / "ndk"
        if ndk_dir.is_dir():
            # 优先 Flutter 默认 28.2.13676358，其余按版本倒序
            versions = sorted((p for p in ndk_dir.iterdir() if p.is_dir()),
                              key=lambda p: p.name, reverse=True)
            versions.sort(key=lambda p: p.name != "28.2.13676358")
            candidates.extend(versions)
    for c in candidates:
        host = "windows-x86_64" if platform.system() == "Windows" else (
            "darwin-x86_64" if platform.system() == "Darwin" else "linux-x86_64")
        clang = c / "toolchains" / "llvm" / "prebuilt" / host / "bin" / "clang++"
        if clang.with_suffix(".exe").exists() or clang.exists():
            return c
    raise RuntimeError("未找到 Android NDK（可设置 ANDROID_NDK_HOME 或检查 local.properties sdk.dir）")


def clangxx(ndk: Path) -> Path:
    host = "windows-x86_64" if platform.system() == "Windows" else (
        "darwin-x86_64" if platform.system() == "Darwin" else "linux-x86_64")
    exe = ndk / "toolchains" / "llvm" / "prebuilt" / host / "bin" / (
        "clang++.exe" if platform.system() == "Windows" else "clang++")
    if not exe.is_file():
        raise RuntimeError(f"未找到 NDK clang++: {exe}")
    return exe


def extract_zip(zip_path: Path, extract_dir: Path, abis: list[str]) -> dict:
    """从官方 zip 提取头文件、LICENSE 与各 ABI 的 libnode.so / libc++_shared.so。"""
    extract_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        # 发行包目录布局探测：libnode.so 位于 <prefix>/<abi>/libnode.so
        lib_entries: dict[str, dict[str, str]] = {}
        for n in names:
            parts = n.split("/")
            if len(parts) >= 3 and parts[-2] in abis:
                lib_entries.setdefault(parts[-2], {})[parts[-1]] = n
        missing = [a for a in abis if "libnode.so" not in lib_entries.get(a, {})]
        if missing:
            raise RuntimeError(f"发行包缺少 ABI {missing} 的 libnode.so；可用 ABI: {sorted(lib_entries)}")
        headers = [n for n in names if n.startswith("include/") and n.endswith("/node.h")]
        if not headers:
            raise RuntimeError("发行包中未找到 include/**/node.h")
        include_prefix = headers[0][: -len("node.h")]
        info = {"include_prefix": include_prefix, "available_abis": sorted(lib_entries)}
        for abi in abis:
            abi_dir = extract_dir / abi
            if abi_dir.exists():
                shutil.rmtree(abi_dir)
            abi_dir.mkdir(parents=True)
            with zf.open(lib_entries[abi]["libnode.so"]) as src, (abi_dir / "libnode.so").open("wb") as dst:
                shutil.copyfileobj(src, dst)
        inc_dir = extract_dir / "include"
        if inc_dir.exists():
            shutil.rmtree(inc_dir)
        for n in names:
            if n.startswith(include_prefix) and not n.endswith("/"):
                rel = n[len(include_prefix):]
                dst = inc_dir / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                with zf.open(n) as src, dst.open("wb") as out:
                    shutil.copyfileobj(src, out)
    return info


def copy_libcxx(ndk: Path, extract_dir: Path, abi: str) -> Path:
    """发行包只带 libnode.so（NEEDED libc++_shared.so）；libc++_shared.so 取自同版本 NDK sysroot。"""
    host = "windows-x86_64" if platform.system() == "Windows" else (
        "darwin-x86_64" if platform.system() == "Darwin" else "linux-x86_64")
    src = (ndk / "toolchains" / "llvm" / "prebuilt" / host / "sysroot" / "usr" / "lib"
           / ABI_NDK_LIBCXX_DIR[abi] / "libc++_shared.so")
    if not src.is_file():
        raise RuntimeError(f"NDK 中未找到 {abi} 的 libc++_shared.so: {src}")
    dst = extract_dir / abi / "libc++_shared.so"
    shutil.copy2(src, dst)
    return dst


def stage_licenses(ndk: Path, assets_lic: Path) -> list[str]:
    """将 Node.js（含第三方）LICENSE 与 libc++/NDK NOTICE 写入打包 assets。"""
    names: list[str] = []
    if not LICENSE_DIR.is_dir():
        raise RuntimeError(f"缺少许可证目录: {LICENSE_DIR}")
    for p in sorted(LICENSE_DIR.iterdir()):
        if p.is_file():
            shutil.copy2(p, assets_lic / p.name)
            names.append(p.name)
    host = "windows-x86_64" if platform.system() == "Windows" else (
        "darwin-x86_64" if platform.system() == "Darwin" else "linux-x86_64")
    llvm_root = ndk / "toolchains" / "llvm" / "prebuilt" / host
    for src, name in ((llvm_root / "NOTICE", "ndk-llvm-libcxx-NOTICE.txt"),
                      (llvm_root / "sysroot" / "NOTICE", "ndk-sysroot-NOTICE.txt")):
        if src.is_file():
            shutil.copy2(src, assets_lic / name)
            names.append(name)
    return names


def compile_cli(ndk: Path, extract_dir: Path, abi: str, out_so: Path, source: Path) -> None:
    clang = clangxx(ndk)
    target = ABI_TARGETS[abi]
    abi_lib_dir = extract_dir / abi
    out_so.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(clang),
        f"--target={target}",
        "-std=c++20",
        "-O2",
        "-fPIE",
        "-pie",
        "-Wall",
        "-isystem", str(extract_dir / "include"),
        str(source),
        "-o", str(out_so),
        "-L", str(abi_lib_dir),
        "-Wl,--no-as-needed",
        "-lnode",
        "-Wl,--enable-new-dtags",
        "-Wl,-rpath,$ORIGIN",
    ]
    # 链接 libc++_shared（NDK clang++ 默认可能静态链接 libc++，需显式指定）
    cxx_shared = abi_lib_dir / "libc++_shared.so"
    if cxx_shared.is_file():
        cmd += ["-L", str(abi_lib_dir), "-lc++_shared"]
    subprocess.run(cmd, check=True)
    if not out_so.is_file():
        raise RuntimeError(f"编译未产出 {out_so}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="构建 Android 原生 Node CLI 运行器（liblegado_node.so）")
    parser.add_argument("--out-jni", required=True, help="jniLibs 输出目录（会创建 <abi>/ 子目录）")
    parser.add_argument("--out-assets", required=True, help="assets 输出目录（写入 LICENSE）")
    parser.add_argument("--cache", default=None, help="覆盖缓存目录")
    parser.add_argument("--ndk", default=None, help="覆盖 NDK 路径")
    parser.add_argument("--abi", action="append", dest="abis", default=None,
                        help="目标 ABI，可重复；默认 arm64-v8a、x86_64，兼容则含 armeabi-v7a")
    parser.add_argument("--work", default=None, help="中间工作目录（默认缓存目录下 work/）")
    parser.add_argument("--download-only", action="store_true", help="仅下载并校验发行包")
    args = parser.parse_args(argv)

    cache_dir = Path(args.cache).expanduser() if args.cache else cache_root()
    zip_path = ensure_zip(cache_dir)
    if args.download_only:
        return 0

    work_dir = Path(args.work).expanduser() if args.work else cache_dir / "work"
    extract_dir = work_dir / "extracted"
    out_jni = Path(args.out_jni).expanduser()
    out_assets = Path(args.out_assets).expanduser()
    out_jni.mkdir(parents=True, exist_ok=True)
    out_assets.mkdir(parents=True, exist_ok=True)

    requested = args.abis or list(DEFAULT_ABIS)
    # 先探测发行包内实际存在的 ABI，只构建可用集合
    probe = extract_zip(zip_path, extract_dir, requested)
    available = probe["available_abis"]
    print(f"[node-build] 发行包可用 ABI: {available}；请求: {requested}", flush=True)

    ndk = find_ndk(args.ndk)
    print(f"[node-build] NDK: {ndk}", flush=True)
    source = work_dir / "legado_node_main.cc"
    source.write_text(CLI_SOURCE, encoding="utf-8")

    built: list[str] = []
    for abi in requested:
        copy_libcxx(ndk, extract_dir, abi)
        abi_out = out_jni / abi
        if abi_out.exists():
            shutil.rmtree(abi_out)
        abi_out.mkdir(parents=True)
        for fname in ("libnode.so", "libc++_shared.so"):
            shutil.copy2(extract_dir / abi / fname, abi_out / fname)
        compile_cli(ndk, extract_dir, abi, abi_out / "liblegado_node.so", source)
        built.append(abi)
        print(f"[node-build] {abi}: {abi_out}", flush=True)

    # LICENSE 保留在打包 assets 中
    assets_lic = out_assets / "embedded_node"
    if assets_lic.exists():
        shutil.rmtree(assets_lic)
    assets_lic.mkdir(parents=True)
    license_files = stage_licenses(ndk, assets_lic)
    print(f"[node-build] LICENSE -> {assets_lic}: {license_files}", flush=True)

    manifest = {
        "release": RELEASE_TAG,
        "zip": ZIP_NAME,
        "zipSha256": ZIP_SHA256,
        "libcxx": "Android NDK sysroot libc++_shared.so",
        "ndkVersion": ndk.name,
        "abis": built,
        "files": {
            abi: {
                p.name: {"size": p.stat().st_size, "sha256": sha256_file(p)}
                for p in sorted((out_jni / abi).iterdir())
            }
            for abi in built
        },
        "licenses": license_files,
    }
    (out_assets / "embedded_node" / "manifest.json").write_text(
        json.dumps(manifest, indent=2), encoding="utf-8")
    print(f"[node-build] 完成: {out_jni} ; {out_assets}", flush=True)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        print(f"[node-build] 失败: {exc}", file=sys.stderr, flush=True)
        sys.exit(1)
