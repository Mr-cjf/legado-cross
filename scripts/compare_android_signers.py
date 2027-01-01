#!/usr/bin/env python3
"""Compare verified APK signer certificate sets on the Android Actions runner."""

import argparse
import hashlib
import http.client
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit


APK_NAME = "legado-cross-android.apk"
RELEASE_URL = "https://github.com/Mr-cjf/legado-cross/releases/download/"
ASSET_HOSTS = {
    "release-assets.githubusercontent.com",
    "objects.githubusercontent.com",
    "github-releases.githubusercontent.com",
}
MAX_APK_BYTES = 512 * 1024 * 1024
CHUNK_BYTES = 1024 * 1024
DOWNLOAD_TIMEOUT_SECONDS = 120
SOCKET_TIMEOUT_SECONDS = 15
APKSIGNER_TIMEOUT_SECONDS = 30
DOWNLOAD_RETRIES = 3
DOWNLOAD_RETRY_DELAY_SECONDS = 2
INCOMPATIBLE = 1
UNVERIFIABLE = 2
MIGRATION_ALLOWED = 3

LEGACY_DEBUG_TAG = "preview-db15d36"
LEGACY_DEBUG_SHA256 = "b93f6fbe5181e133e1bc8e0b7fa31be71691c69e0e440096c11b97931fb826d1"

HEX_DIGEST = re.compile(r"[0-9a-fA-F]{64}")
SIGNER_CERT = re.compile(r"Signer #[1-9][0-9]* certificate SHA-256 digest:\s*(.*)")
# 回退清单（updates/preview.json）首条允许的已发布 tag：正式版 `vX.Y.Z` 或试用版
# `preview-<7 位小写十六进制提交>`；两者都必须是公开（draft=false）发布。
RELEASE_TAG = re.compile(r"v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}")
PREVIEW_TAG = re.compile(r"preview-[0-9a-f]{7}")


class VerificationError(Exception):
    pass


class RetryableDownloadError(VerificationError):
    """可重试的下载传输错误：超时、网络/HTTP 5xx、下载字节数不足。

    SHA-256 不匹配、超过声明大小属于完整性/安全问题，只抛 VerificationError，
    绝不重试。
    """


@dataclass(frozen=True)
class ReleaseAsset:
    url: str
    size: int
    sha256: str
    tag: str


def read_release_asset(manifest: Path) -> ReleaseAsset:
    """读取回退清单首条已发布版本的 Android APK 作为签名基线。

    清单（`updates/preview.json`）随每次正式版/试用版发布同步为最新已发布版本，
    首条记录可以是正式版（`v<版本>`）或试用版（`preview-<7 位提交>`），但必须是
    公开（`draft=false`）发布，且 APK 唯一、已上传、地址/大小/SHA-256 有效。
    """
    try:
        releases = json.loads(manifest.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise VerificationError(f"读取更新回退清单失败（{type(error).__name__}）") from error

    if not isinstance(releases, list) or not releases or not isinstance(releases[0], dict):
        raise VerificationError("更新回退清单缺少首条发布记录")
    release = releases[0]
    tag = release.get("tag_name")
    prerelease = release.get("prerelease")
    if (
        release.get("draft") is not False
        or (prerelease is not None and not isinstance(prerelease, bool))
        or not isinstance(tag, str)
        or not (RELEASE_TAG.fullmatch(tag) or PREVIEW_TAG.fullmatch(tag))
    ):
        raise VerificationError("更新回退清单首条记录不是已公开的正式版或试用版")

    assets = release.get("assets")
    if not isinstance(assets, list):
        raise VerificationError("更新回退清单缺少资产列表")
    android_assets = [
        asset for asset in assets if isinstance(asset, dict) and asset.get("name") == APK_NAME
    ]
    if len(android_assets) != 1 or android_assets[0].get("state") != "uploaded":
        raise VerificationError("更新回退清单必须包含唯一已上传的 Android APK")

    asset = android_assets[0]
    url = f"{RELEASE_URL}{tag}/{APK_NAME}"
    if asset.get("browser_download_url") != url:
        raise VerificationError("旧 APK 地址不是该已发布版本的官方 GitHub HTTPS 下载地址")
    size = asset.get("size")
    if type(size) is not int or not 0 < size <= MAX_APK_BYTES:
        raise VerificationError(f"旧 APK 声明大小无效或超过 {MAX_APK_BYTES} 字节")
    digest = asset.get("digest")
    if (
        not isinstance(digest, str)
        or not digest.startswith("sha256:")
        or not HEX_DIGEST.fullmatch(digest[7:])
    ):
        raise VerificationError("旧 APK 缺少有效的 SHA-256 校验值")
    return ReleaseAsset(url, size, digest[7:].lower(), tag)


class ReleaseRedirectHandler(urllib.request.HTTPRedirectHandler):
    max_redirections = 3

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        target = urlsplit(newurl)
        if target.scheme != "https" or target.netloc not in ASSET_HOSTS or target.fragment:
            raise VerificationError("旧 APK 下载跳转超出 GitHub 官方 HTTPS 资产主机范围")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def download_timed_out(_signum, _frame):
    raise RetryableDownloadError(f"旧 APK 下载超过 {DOWNLOAD_TIMEOUT_SECONDS} 秒")


def _http_status_error(code: int) -> VerificationError:
    message = f"旧 APK 下载返回 HTTP {code}"
    if 500 <= code < 600:
        return RetryableDownloadError(message)
    return VerificationError(message)


def _download_apk_once(asset: ReleaseAsset, part: Path) -> None:
    # The Ubuntu runner uses a wall-clock deadline as well as the socket timeout.
    if not hasattr(signal, "SIGALRM"):
        raise VerificationError("旧 APK 下载限时需要支持 SIGALRM 的运行环境")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), ReleaseRedirectHandler())
    sha256 = hashlib.sha256()
    size = 0
    previous_handler = signal.signal(signal.SIGALRM, download_timed_out)
    signal.alarm(DOWNLOAD_TIMEOUT_SECONDS)
    try:
        with opener.open(asset.url, timeout=SOCKET_TIMEOUT_SECONDS) as response:
            if response.status != 200:
                raise _http_status_error(response.status)
            with part.open("wb") as output:
                while chunk := response.read(min(CHUNK_BYTES, asset.size - size + 1)):
                    size += len(chunk)
                    if size > asset.size:
                        raise VerificationError(f"旧 APK 下载超过清单声明的 {asset.size} 字节")
                    sha256.update(chunk)
                    output.write(chunk)
    except urllib.error.HTTPError as error:
        error.close()
        raise _http_status_error(error.code) from error
    except urllib.error.URLError as error:
        raise RetryableDownloadError(f"旧 APK 下载失败（{type(error.reason).__name__}）") from error
    except (OSError, http.client.HTTPException) as error:
        raise RetryableDownloadError(f"旧 APK 下载失败（{type(error).__name__}）") from error
    except ValueError as error:
        raise VerificationError(f"旧 APK 下载失败（{type(error).__name__}）") from error
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous_handler)

    if size != asset.size:
        raise RetryableDownloadError(f"旧 APK 大小不符（预期 {asset.size} 字节，收到 {size} 字节）")
    if sha256.hexdigest() != asset.sha256:
        raise VerificationError("旧 APK SHA-256 校验不符")


def download_verified_apk(asset: ReleaseAsset, destination: Path) -> None:
    """下载旧 APK，先通过大小精确相等与 SHA-256 校验，再原子替换到 destination。

    每次尝试都完整下载到 `<destination>.part`，校验通过才 `os.replace`，绝不降低
    任何安全校验。只对传输类失败（超时 / URLError / HTTP 5xx / 字节数不足）重试，
    最多 DOWNLOAD_RETRIES 次；超过声明大小、SHA-256 不匹配立即失败且不重试。
    """
    part = destination.with_name(f"{destination.name}.part")
    for attempt in range(1, DOWNLOAD_RETRIES + 2):
        try:
            _download_apk_once(asset, part)
            os.replace(part, destination)
            return
        except RetryableDownloadError as error:
            part.unlink(missing_ok=True)
            if attempt > DOWNLOAD_RETRIES:
                raise
            print(
                f"旧 APK 下载第 {attempt} 次失败（{error}），"
                f"{DOWNLOAD_RETRY_DELAY_SECONDS} 秒后重试。",
                file=sys.stderr,
            )
            time.sleep(DOWNLOAD_RETRY_DELAY_SECONDS)
        except VerificationError:
            part.unlink(missing_ok=True)
            raise


def read_signers(apk: Path, label: str) -> set[str]:
    try:
        result = subprocess.run(
            ["apksigner", "verify", "--print-certs", str(apk.resolve())],
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=APKSIGNER_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as error:
        raise VerificationError(f"{label} APK 的 apksigner 验证超时") from error
    except OSError as error:
        raise VerificationError(f"{label} APK 无法调用 apksigner（{error.strerror}）") from error
    if result.returncode != 0:
        details = (result.stderr.strip() or result.stdout.strip())[:1000]
        raise VerificationError(
            f"{label} APK 未通过 apksigner 验证（退出码 {result.returncode}）\n{details}"
        )

    digests = set()
    for line in result.stdout.splitlines():
        if match := SIGNER_CERT.fullmatch(line.strip()):
            digest = match[1]
            if not HEX_DIGEST.fullmatch(digest):
                raise VerificationError(f"{label} APK 的 signer 证书 SHA-256 格式无效")
            digests.add(digest.lower())
    if not digests:
        raise VerificationError(f"{label} APK 的 apksigner 输出缺少 signer 证书 SHA-256")
    return digests


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="比较官方旧 APK 与新 APK 的签名证书集合。")
    parser.add_argument("--apk", type=Path, required=True, help="新 APK 文件")
    parser.add_argument("--manifest", type=Path, required=True, help="已发布版本回退清单（updates/preview.json）")
    parser.add_argument(
        "--allow-debug-migration-from",
        default=None,
        help="允许从该试用版 tag 的 debug 签名首次迁移到正式签名",
    )
    args = parser.parse_args(argv)

    try:
        if not args.apk.is_file():
            raise VerificationError("新 APK 文件不存在或不是普通文件")
        asset = read_release_asset(args.manifest)
        with tempfile.TemporaryDirectory(prefix="legado-android-signers-") as directory:
            old_apk = Path(directory) / APK_NAME
            download_verified_apk(asset, old_apk)
            old_signers = read_signers(old_apk, "旧")
            new_signers = read_signers(args.apk, "新")
    except (VerificationError, OSError) as error:
        print(f"不可验证：{error}", file=sys.stderr)
        return UNVERIFIABLE

    if (
        args.allow_debug_migration_from == asset.tag == LEGACY_DEBUG_TAG
        and old_signers == {LEGACY_DEBUG_SHA256}
        and len(new_signers) == 1
        and LEGACY_DEBUG_SHA256 not in new_signers
    ):
        print("首次正式签名迁移：旧试用版无法直接覆盖更新。")
        return MIGRATION_ALLOWED

    if old_signers != new_signers:
        print("不兼容：新旧 APK 签名证书 SHA-256 集合不同。", file=sys.stderr)
        print(f"旧 APK：{', '.join(sorted(old_signers))}", file=sys.stderr)
        print(f"新 APK：{', '.join(sorted(new_signers))}", file=sys.stderr)
        return INCOMPATIBLE

    print(f"签名匹配：新旧 APK 的 {len(old_signers)} 个 signer 证书 SHA-256 一致。覆盖安装仍需设备验证。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
