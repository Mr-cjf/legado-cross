#!/usr/bin/env python3
"""离线整体测试：真实 MobileRuntime + 真实 mobile_bridge 请求处理联动。

只验证服务层与真实管理器之间的状态/落盘/复用联动，不联网、不读用户配置、
不启动真实 runtime 子进程（``_open_url`` / ``_probe_version`` / ``_detect_arch``
在测试内注入）。所有状态、token、TLS 材料均位于临时目录并在结束时清理。
"""

from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import shutil
import socket
import ssl
import sys
import tempfile
import threading
import time
import unittest
import warnings
import zipfile
from pathlib import Path
from unittest import mock

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import mobile_runtime as mr  # noqa: E402
import mobile_bridge as mb  # noqa: E402

PACKAGE = "deepseek-harness-runtime-bin"
ARCH = "x64"
V1 = "0.4.0"
D1 = "0.4.0"
V2 = "0.4.1"
D2 = "0.4.1"


def _ensure_openssl_path() -> bool:
    if shutil.which("openssl"):
        return True
    candidates = (
        r"C:\Program Files\Git\usr\bin\openssl.exe",
        r"C:\Program Files\Git\ucrt64\bin\openssl.exe",
        r"C:\Program Files\Git\mingw64\bin\openssl.exe",
        "/usr/bin/openssl",
        "/usr/local/bin/openssl",
        "/opt/homebrew/bin/openssl",
    )
    for candidate in candidates:
        if os.path.isfile(candidate):
            os.environ["PATH"] = (
                os.path.dirname(candidate)
                + os.pathsep
                + os.environ.get("PATH", "")
            )
            return True
    return False


# ---------------------------------------------------------------- 假 wheel 构造


def _build_wheel(path: Path, dist: str, arch: str, marker: bytes) -> None:
    _, entry_rel, rg_rel, dist_info = mr._expected_files(dist, arch)
    files: dict[str, bytes] = {
        "deepseek_harness_runtime/__init__.py": b"# offline roundtrip fixture\n",
        "deepseek_harness_runtime/_resources.py": b"# offline roundtrip fixture\n",
        "deepseek_harness_runtime/deepseek-harness-runtime.json": (
            b'{"name":"deepseek-harness-runtime-bin","version":"0.0.0-test"}\n'
        ),
        entry_rel: b"#!/bin/sh\n# offline fixture " + marker + b"\n",
        rg_rel: b"offline-ripgrep-fixture\n",
        f"deepseek_harness_runtime/runtime/linux-{arch}/downloads.json": b"{}\n",
        f"{dist_info}/METADATA": (
            "Metadata-Version: 2.4\n"
            f"Name: {PACKAGE}\n"
            f"Version: {dist}\n"
            "License-Expression: MIT\n"
            "License-File: LICENSE\n"
            "License-File: THIRD_PARTY_NOTICES.md\n"
            "Requires-Python: >=3.10\n"
            "\n"
            "# offline roundtrip fixture\n"
        ).encode("ascii"),
        f"{dist_info}/WHEEL": (
            "Wheel-Version: 1.0\n"
            "Generator: legado-test\n"
            "Root-Is-Purelib: false\n"
            f"Tag: py3-none-manylinux_2_28_{mr._WHEEL_ARCH_TAG[arch]}\n"
        ).encode("ascii"),
        f"{dist_info}/entry_points.txt": b"[console_scripts]\ndsh = deepseek_harness_runtime:main\n",
        f"{dist_info}/licenses/LICENSE": b"MIT License\n\nCopyright (c) offline fixture\n",
        f"{dist_info}/licenses/THIRD_PARTY_NOTICES.md": b"# Third Party Notices\n\noffline\n",
    }
    lines = []
    for name in sorted(files):
        data = files[name]
        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
        lines.append(f"{name},sha256={digest},{len(data)}")
    lines.append(f"{dist_info}/RECORD,,")
    files[f"{dist_info}/RECORD"] = ("\n".join(lines) + "\n").encode("ascii")

    modes = {entry_rel: 0o100755, rg_rel: 0o100755}
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, data in files.items():
                info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
                info.external_attr = modes.get(name, 0o100644) << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(info, data)


def _release(wheel: Path, runtime_version: str, dist_version: str) -> dict:
    data = wheel.read_bytes()
    filename = mr._expected_wheel_filename(dist_version, ARCH)
    return {
        "runtimeVersion": runtime_version,
        "distributionVersion": dist_version,
        "platform": "linux",
        "arch": ARCH,
        "uri": "https://files.pythonhosted.org/packages/aa/bb/" + "a" * 60 + "/" + filename,
        "sizeBytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
    }


class _FakeResponse:
    def __init__(self, data: bytes):
        self._stream = io.BytesIO(data)
        self.status = 200
        self.headers = {"Content-Length": str(len(data))}

    def read(self, size: int = -1) -> bytes:
        return self._stream.read(size)

    def __enter__(self) -> "_FakeResponse":
        return self

    def __exit__(self, *exc) -> bool:
        return False


# --------------------------------------------------------- TLS 客户端与服务端


def _request(port: int, fingerprint: str, token: str, body: dict, timeout: float = 15.0) -> dict:
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    raw = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    try:
        tls = ctx.wrap_socket(raw, server_hostname="127.0.0.1")
    except Exception:
        raw.close()
        raise
    try:
        der = tls.getpeercert(binary_form=True) or b""
        observed = hashlib.sha256(der).hexdigest()
        if observed != fingerprint:
            raise AssertionError(f"TLS pin 不匹配: expected={fingerprint} observed={observed}")
        payload = {"v": 1, "token": token}
        payload.update(body)
        tls.sendall(json.dumps(payload, separators=(",", ":"), ensure_ascii=True).encode("utf-8") + b"\n")
        buffer = b""
        while b"\n" not in buffer:
            chunk = tls.recv(65536)
            if not chunk:
                break
            buffer += chunk
        line = buffer.split(b"\n", 1)[0]
        if not line:
            raise AssertionError("bridge 在返回响应前关闭了连接")
        return json.loads(line.decode("utf-8"))
    finally:
        try:
            tls.close()
        except OSError:
            pass


class _Served:
    """在同一 root 上启动一个真实 MobileBridge 服务实例。"""

    def __init__(self, root: Path):
        self.runtime = mr.MobileRuntime(root)
        self.bridge = mb.MobileBridge(root, self.runtime, port=0)
        self.code = self.bridge.prepare()
        _tag, self.fingerprint, self.token = self.code.split(".")
        self.port: int | None = None
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()
        deadline = time.monotonic() + 10.0
        while time.monotonic() < deadline:
            sock = self.bridge._listen_sock
            if sock is not None:
                try:
                    self.port = sock.getsockname()[1]
                    break
                except OSError:
                    pass
            time.sleep(0.01)
        if self.port is None:
            self.stop()
            raise RuntimeError("bridge 未开始监听")

    def _serve(self) -> None:
        try:
            self.bridge.serve_forever()
        except OSError:
            pass

    def call(self, **body) -> dict:
        assert self.port is not None
        return _request(self.port, self.fingerprint, self.token, body)

    def stop(self) -> None:
        self.bridge.stop()
        self.thread.join(timeout=5.0)


# ------------------------------------------------------------------ 整体测试


class TestMobileUpdateRoundtrip(unittest.TestCase):
    def setUp(self) -> None:
        if not _ensure_openssl_path():
            self.skipTest("system openssl CLI is not available")
        tmp = tempfile.TemporaryDirectory(prefix="legado-mobile-roundtrip-")
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.root = self.base / "root"
        self.wheels: dict[str, bytes] = {}
        self.metadata: dict[str, bytes] = {}
        self.downloads: list[str] = []
        self.metadata_calls: list[str] = []
        self.probes: list[tuple[str, str]] = []
        self._served: list[_Served] = []

        arch_patch = mock.patch.object(mr, "_detect_arch", return_value=ARCH)
        arch_patch.start()
        self.addCleanup(arch_patch.stop)
        probe_patch = mock.patch.object(mr, "_probe_version", side_effect=self._fake_probe)
        probe_patch.start()
        self.addCleanup(probe_patch.stop)
        url_patch = mock.patch.object(mr, "_open_url", side_effect=self._fake_open_url)
        url_patch.start()
        self.addCleanup(url_patch.stop)

    def _fake_probe(self, executable, expected):
        path = Path(executable)
        self.assertTrue(path.is_file(), f"probe 目标不存在: {path}")
        self.assertIn("payload", path.parts)
        self.assertEqual(path.name, f"deepseek-harness-sdk-runtime-linux-{ARCH}")
        self.probes.append((path.name, expected))

    def _fake_open_url(self, url, timeout):
        if url in self.metadata:
            self.metadata_calls.append(url)
            return _FakeResponse(self.metadata[url])
        if url in self.wheels:
            self.downloads.append(url)
            return _FakeResponse(self.wheels[url])
        raise AssertionError(f"离线测试收到未预期 URL 请求: {url}")

    def _serve(self) -> _Served:
        served = _Served(self.root)
        self._served.append(served)
        self.addCleanup(served.stop)
        return served

    def _state(self) -> dict:
        path = self.root / "state.json"
        if not path.exists():
            # 未激活任何版本前真实 MobileRuntime 不创建 state.json，语义等同未配置。
            return {"current": None, "previous": None}
        self.assertTrue(path.is_file(), "state.json 应由真实 MobileRuntime 写入")
        return json.loads(path.read_text(encoding="utf-8"))

    def _release_for(self, version: str, dist: str) -> dict:
        wheel = self.base / f"wheel-{version}.whl"
        _build_wheel(wheel, dist, ARCH, version.encode("ascii"))
        release = _release(wheel, version, dist)
        self.wheels[release["uri"]] = wheel.read_bytes()
        meta_url = mr.PYPI_JSON_URL_TEMPLATE.format(distribution=dist)
        self.metadata[meta_url] = json.dumps(
            {
                "info": {
                    "name": PACKAGE,
                    "version": dist,
                    "yanked": False,
                    "license_expression": "MIT",
                    "requires_python": ">=3.10",
                },
                "urls": [
                    {
                        "filename": mr._expected_wheel_filename(dist, ARCH),
                        "yanked": False,
                        "packagetype": "bdist_wheel",
                        "requires_python": ">=3.10",
                        "size": release["sizeBytes"],
                        "digests": {"sha256": release["sha256"]},
                        "url": release["uri"],
                    }
                ],
            },
            separators=(",", ":"),
        ).encode("utf-8")
        return release

    def test_status_stage_activate_reopen_rollback_restage_reuse(self) -> None:
        rel1 = self._release_for(V1, D1)
        rel2 = self._release_for(V2, D2)

        # ---- 服务实例 1 ----
        served1 = self._serve()
        self.assertEqual(
            served1.call(op="status"),
            {"ok": True, "arch": ARCH, "current": None, "previous": None},
        )

        # stage 只落盘不激活：服务状态与真实 state.json 都保持未配置
        staged = served1.call(op="stage", release=rel1)
        self.assertEqual(
            staged,
            {"ok": True, "arch": ARCH, "current": None, "previous": None, "staged": V1},
        )
        self.assertEqual(self._state(), {"current": None, "previous": None})
        self.assertEqual(len(self.downloads), 1)
        installed1 = self.root / "runtimes" / V1
        self.assertTrue((installed1 / "install.json").is_file())
        self.assertTrue(
            (
                installed1
                / "payload"
                / "deepseek_harness_runtime"
                / "runtime"
                / f"deepseek-harness-sdk-runtime-linux-{ARCH}"
            ).is_file()
        )

        # activate：真实解包产物经 probe 校验后写入状态
        self.assertEqual(
            served1.call(op="activate", version=V1),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )
        self.assertEqual(self._state(), {"current": V1, "previous": None})
        self.assertTrue((self.root / "state.json").is_file())
        self.assertIn(V1, [expected for _name, expected in self.probes])

        # stage 新版本不改变当前已激活版本
        self.assertEqual(
            served1.call(op="stage", release=rel2),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None, "staged": V2},
        )
        self.assertEqual(len(self.downloads), 2)
        self.assertTrue((self.root / "runtimes" / V2 / "install.json").is_file())
        self.assertEqual(self._state(), {"current": V1, "previous": None})
        self.assertEqual(
            served1.call(op="status"),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )

        # 重复 activate 同一版本：幂等，current/previous 不变
        self.assertEqual(
            served1.call(op="activate", version=V1),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )
        self.assertEqual(self._state(), {"current": V1, "previous": None})

        # 切换到新版本：previous 记录旧版本
        self.assertEqual(
            served1.call(op="activate", version=V2),
            {"ok": True, "arch": ARCH, "current": V2, "previous": V1},
        )
        self.assertEqual(self._state(), {"current": V2, "previous": V1})
        self.assertEqual(
            served1.call(op="status"),
            {"ok": True, "arch": ARCH, "current": V2, "previous": V1},
        )
        served1.stop()

        # ---- 服务实例 2：同一 root 重新构造服务与管理器 ----
        served2 = self._serve()
        self.assertEqual(served2.code, served1.code, "重开应复用同一配对码（token 与证书）")
        self.assertEqual(
            served2.call(op="status"),
            {"ok": True, "arch": ARCH, "current": V2, "previous": V1},
            "跨服务实例重开后应读取到持久化的真实状态",
        )

        # rollback：回到 V1，previous 清空
        self.assertEqual(
            served2.call(op="rollback"),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )
        self.assertEqual(self._state(), {"current": V1, "previous": None})
        self.assertEqual(
            served2.call(op="status"),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )

        # 重新 stage 已存在的 V2：整树+摘要复用，不再下载、不激活、状态不变
        downloads_before = len(self.downloads)
        metadata_before = len(self.metadata_calls)
        self.assertEqual(
            served2.call(op="stage", release=rel2),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None, "staged": V2},
        )
        self.assertEqual(
            len(self.downloads),
            downloads_before,
            "已安装版本重新 stage 应复用，不应触发下载",
        )
        self.assertEqual(
            len(self.metadata_calls),
            metadata_before,
            "已安装版本重新 stage 应复用，不应重新请求官方元数据",
        )
        self.assertGreaterEqual(len(self.metadata_calls), 2)
        self.assertEqual(self._state(), {"current": V1, "previous": None})
        self.assertEqual(
            served2.call(op="status"),
            {"ok": True, "arch": ARCH, "current": V1, "previous": None},
        )
        served2.stop()


if __name__ == "__main__":
    unittest.main()
