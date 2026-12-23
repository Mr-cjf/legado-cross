#!/usr/bin/env python3
"""mobile_runtime.py 单元测试（纯标准库，临时目录 + 小假 wheel，不访问网络）。

默认测试不联网：``_open_url`` / ``_probe_version`` / ``_detect_arch`` 均通过 mock 注入；
stage 的官方 PyPI 版本元数据核对默认由 mock 跳过（OfficialMetadataTests 用假元数据完整覆盖）。
可选在线核对：``LEGADO_TEST_PYPI=1 python -m unittest scripts/dsh/test_mobile_runtime.py``。
"""

from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import mobile_runtime as mr  # noqa: E402

PACKAGE = "deepseek-harness-runtime-bin"
DIST_RC1 = "0.3.0rc1"
RUNTIME_RC1 = "0.3.0-rc.1"
DIST_RC2 = "0.3.0rc2"
RUNTIME_RC2 = "0.3.0-rc.2"
DIST_RC3 = "0.3.0rc3"
RUNTIME_RC3 = "0.3.0-rc.3"
DIST_STABLE = "0.4.0"
RUNTIME_STABLE = "0.4.0"


# ---------------------------------------------------------------------------
# 假 wheel 构造辅助
# ---------------------------------------------------------------------------


def _default_metadata(dist: str) -> str:
    return (
        "Metadata-Version: 2.4\n"
        f"Name: {PACKAGE}\n"
        f"Version: {dist}\n"
        "License-Expression: MIT\n"
        "License-File: LICENSE\n"
        "License-File: THIRD_PARTY_NOTICES.md\n"
        "Requires-Python: >=3.10\n"
        "\n"
        "# fake mobile runtime wheel\n"
    )


def _default_wheel_text(arch: str) -> str:
    return (
        "Wheel-Version: 1.0\n"
        "Generator: legado-test\n"
        "Root-Is-Purelib: false\n"
        f"Tag: py3-none-manylinux_2_28_{mr._WHEEL_ARCH_TAG[arch]}\n"
    )


def _record_text(files: dict[str, bytes], dist_info: str) -> str:
    lines = []
    for name in sorted(files):
        data = files[name]
        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
        lines.append(f"{name},sha256={digest},{len(data)}")
    lines.append(f"{dist_info}/RECORD,,")
    return "\n".join(lines) + "\n"


def _default_entries(
    dist: str,
    arch: str,
    *,
    metadata: str | None = None,
    wheel_text: str | None = None,
    entry_points: str | None = None,
    omit: frozenset[str] | set[str] = frozenset(),
    replace: dict[str, tuple[bytes, int]] | None = None,
    extra: list[tuple[str, bytes, int]] | None = None,
    record_mutator=None,
    omit_record: bool = False,
) -> list[tuple[str, bytes, int]]:
    _, entry_rel, rg_rel, dist_info = mr._expected_files(dist, arch)
    files: dict[str, bytes] = {
        "deepseek_harness_runtime/__init__.py": b"# fake runtime module\n",
        "deepseek_harness_runtime/_resources.py": b"# fake resources\n",
        "deepseek_harness_runtime/deepseek-harness-runtime.json": (
            b'{"name":"deepseek-harness-runtime-bin","version":"0.0.0-dev"}\n'
        ),
        entry_rel: b"#!/bin/sh\necho fake-mobile-runtime\n",
        rg_rel: b"fake-ripgrep-binary\n",
        f"deepseek_harness_runtime/runtime/linux-{arch}/downloads.json": b"{}\n",
        f"{dist_info}/METADATA": (metadata if metadata is not None else _default_metadata(dist)).encode(),
        f"{dist_info}/WHEEL": (
            wheel_text if wheel_text is not None else _default_wheel_text(arch)
        ).encode(),
        f"{dist_info}/entry_points.txt": (
            entry_points
            if entry_points is not None
            else "[console_scripts]\ndsh = deepseek_harness_runtime:main\n"
        ).encode(),
        f"{dist_info}/licenses/LICENSE": b"MIT License\n\nCopyright (c) fake\n",
        f"{dist_info}/licenses/THIRD_PARTY_NOTICES.md": b"# Third Party Notices\n\nfake\n",
    }
    modes = {entry_rel: 0o100755, rg_rel: 0o100755}
    for name in omit:
        files.pop(name, None)
    if replace:
        for name, (data, mode) in replace.items():
            files[name] = data
            modes[name] = mode
    if not omit_record:
        record = _record_text(files, dist_info)
        if record_mutator is not None:
            record = record_mutator(record, dist_info)
        files[f"{dist_info}/RECORD"] = record.encode() if isinstance(record, str) else record
    entries = [(name, data, modes.get(name, 0o100644)) for name, data in files.items()]
    if extra:
        entries.extend(extra)
    return entries


def _write_wheel(path: Path, entries: list[tuple[str, bytes, int]]) -> None:
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name, data, mode in entries:
                info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
                info.external_attr = mode << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(info, data)


def _release_for(
    wheel: Path,
    runtime_version: str,
    dist_version: str,
    arch: str,
    *,
    uri: str | None = None,
    sha256: str | None = None,
    size_bytes: int | None = None,
) -> dict:
    data = wheel.read_bytes()
    filename = mr._expected_wheel_filename(dist_version, arch)
    if uri is None:
        uri = (
            "https://files.pythonhosted.org/packages/aa/bb/"
            + "a" * 60
            + "/"
            + filename
        )
    return {
        "runtimeVersion": runtime_version,
        "distributionVersion": dist_version,
        "platform": "linux",
        "arch": arch,
        "uri": uri,
        "sizeBytes": len(data) if size_bytes is None else size_bytes,
        "sha256": hashlib.sha256(data).hexdigest() if sha256 is None else sha256,
    }


class FakeResponse:
    def __init__(self, data: bytes, *, status: int = 200, headers: dict | None = None):
        self._stream = io.BytesIO(data)
        self.status = status
        self.headers = {"Content-Length": str(len(data))} if headers is None else headers

    def read(self, size: int = -1) -> bytes:
        return self._stream.read(size)

    def __enter__(self) -> "FakeResponse":
        return self

    def __exit__(self, *exc) -> bool:
        return False


class _StagedRuntimeCase(unittest.TestCase):
    # 默认跳过 stage 的官方 PyPI 版本元数据联网核对（假 wheel 不在官方元数据里）；
    # 官方元数据核对逻辑由 OfficialMetadataTests 用假元数据单独覆盖。
    PATCH_OFFICIAL = True

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="legado-mobile-runtime-test-")
        self.addCleanup(self._tmp.cleanup)
        self.base = Path(self._tmp.name)
        self.root = self.base / "root"
        arch_patch = mock.patch.object(mr, "_detect_arch", return_value="x64")
        arch_patch.start()
        self.addCleanup(arch_patch.stop)
        probe_patch = mock.patch.object(mr, "_probe_version", return_value=None)
        self.probe_mock = probe_patch.start()
        self.addCleanup(probe_patch.stop)
        # 假 wheel 内容与真实首装基线 pin 不同：非基线场景用空基线避免 pin 校验干扰
        # （真实基线常量由 BaselineTests / InstallFlowTests 单独覆盖）。
        baseline_patch = mock.patch.object(
            mr, "BASELINE", {"runtimeVersion": "0.0.0", "distributionVersion": "0.0.0", "archs": {}}
        )
        baseline_patch.start()
        self.addCleanup(baseline_patch.stop)
        if self.PATCH_OFFICIAL:
            official_patch = mock.patch.object(
                mr, "_verify_official_release", return_value=None
            )
            official_patch.start()
            self.addCleanup(official_patch.stop)

    def make_runtime(self, arch: str = "x64") -> mr.MobileRuntime:
        with mock.patch.object(mr, "_detect_arch", return_value=arch):
            return mr.MobileRuntime(self.root)

    def make_wheel(
        self,
        name: str,
        *,
        runtime_version: str = RUNTIME_RC1,
        dist_version: str | None = None,
        arch: str = "x64",
        **entry_kwargs,
    ) -> Path:
        dist = dist_version or mr._parse_version(runtime_version).distribution_version()
        path = self.base / name
        _write_wheel(path, _default_entries(dist, arch, **entry_kwargs))
        return path

    def stage(
        self,
        runtime: mr.MobileRuntime,
        wheel: Path,
        *,
        runtime_version: str = RUNTIME_RC1,
        dist_version: str | None = None,
        arch: str = "x64",
        release_overrides: dict | None = None,
        response: FakeResponse | None = None,
    ) -> str:
        dist = dist_version or mr._parse_version(runtime_version).distribution_version()
        release = _release_for(wheel, runtime_version, dist, arch)
        if release_overrides:
            release.update(release_overrides)
        if response is None:
            response = FakeResponse(wheel.read_bytes())
        with mock.patch.object(mr, "_open_url", return_value=response):
            return runtime.stage(release)

    def activate_fresh(self, arch: str = "x64", runtime_version: str = RUNTIME_RC1) -> tuple:
        runtime = self.make_runtime(arch)
        wheel = self.make_wheel(
            f"w-{arch}-{runtime_version}.whl", runtime_version=runtime_version, arch=arch
        )
        version = self.stage(runtime, wheel, runtime_version=runtime_version, arch=arch)
        runtime.activate(version)
        return runtime, version

    def assert_no_stage_leftovers(self) -> None:
        if self.root.exists():
            leftovers = list(self.root.glob(".stage-*"))
            self.assertEqual(leftovers, [], f"残留临时目录: {leftovers}")


# ---------------------------------------------------------------------------
# 版本与 release 校验
# ---------------------------------------------------------------------------


class VersionTests(unittest.TestCase):
    def test_ordering_and_distribution_version(self) -> None:
        p = mr._parse_version
        self.assertLess(p("0.3.0-rc.2"), p("0.3.0-rc.10"))
        self.assertLess(p("0.3.0-rc.10"), p("0.3.0"))
        self.assertLess(p("0.3.0"), p("0.4.0-rc.1"))
        self.assertLess(p("0.4.0-rc.1"), p("0.4.0"))
        self.assertEqual(p("0.3.0-rc.2").distribution_version(), "0.3.0rc2")
        self.assertEqual(p("0.4.0").distribution_version(), "0.4.0")

    def test_invalid_versions_rejected(self) -> None:
        for bad in (
            "",
            "v0.3.0",
            "0.3",
            "0.3.0-rc1",
            "0.3.0-rc.02",
            "0.3.0-rc.2\n",
            "0.3.0-beta.1",
            " 0.3.0",
            "0.03.0",
            "0.3.0-rc.2-extra",
            "0.3.0/../../x",
            3,
            None,
        ):
            with self.subTest(value=bad):
                with self.assertRaises(mr.MobileRuntimeError):
                    mr._parse_version(bad)


class ReleaseValidationTests(_StagedRuntimeCase):
    def setUp(self) -> None:
        super().setUp()
        self.runtime = self.make_runtime()
        self.wheel = self.make_wheel("valid.whl", runtime_version=RUNTIME_RC3)
        self.release = _release_for(self.wheel, RUNTIME_RC3, DIST_RC3, "x64")

    def _assert_rejected(self, **overrides) -> None:
        release = dict(self.release)
        for key, value in overrides.items():
            if value is _MISSING:
                release.pop(key, None)
            else:
                release[key] = value
        with self.assertRaises(mr.MobileRuntimeError):
            mr._validate_release(release, "x64")

    def test_valid_release(self) -> None:
        validated = mr._validate_release(self.release, "x64")
        self.assertEqual(validated, self.release)

    def test_invalid_fields(self) -> None:
        cases = {
            "missing_key": {"sha256": _MISSING},
            "extra_key": {"claim": "x"},
            "not_https": {"uri": self.release["uri"].replace("https://", "http://")},
            "other_host": {
                "uri": self.release["uri"].replace("files.pythonhosted.org", "evil.example.com")
            },
            "userinfo": {"uri": "https://u:p@files.pythonhosted.org" + mr.urlsplit_path(self.release["uri"])}
            if hasattr(mr, "urlsplit_path")
            else {"uri": self.release["uri"].replace("https://", "https://u:p@")},
            "port": {"uri": self.release["uri"].replace("files.pythonhosted.org", "files.pythonhosted.org:444")},
            "query": {"uri": self.release["uri"] + "?x=1"},
            "fragment": {"uri": self.release["uri"] + "#frag"},
            "bad_path": {
                "uri": self.release["uri"].replace("/packages/aa/bb/", "/packages/aa/bb/zz/")
            },
            "short_path_hash": {
                "uri": self.release["uri"].replace("a" * 60, "a" * 59)
            },
            "long_path_hash": {
                "uri": self.release["uri"].replace("a" * 60, "a" * 64)
            },
            "upper_path_hash": {
                "uri": self.release["uri"].replace("aa/bb/" + "a" * 60, "AA/BB/" + "a" * 60)
            },
            "filename_mismatch": {
                "uri": self.release["uri"].replace("x86_64.whl", "aarch64.whl")
            },
            "platform_win": {"platform": "win"},
            "arch_arm64": {"arch": "arm64"},
            "arch_riscv": {"arch": "riscv64"},
            "sha_upper": {"sha256": self.release["sha256"].upper()},
            "sha_short": {"sha256": self.release["sha256"][:-1]},
            "sha_newline": {"sha256": self.release["sha256"] + "\n"},
            "sha_nonhex": {"sha256": "g" * 64},
            "size_zero": {"sizeBytes": 0},
            "size_negative": {"sizeBytes": -1},
            "size_bool": {"sizeBytes": True},
            "size_str": {"sizeBytes": "123"},
            "size_huge": {"sizeBytes": mr.MAX_WHEEL_BYTES + 1},
            "bad_runtime_version": {"runtimeVersion": "0.3.0-rc.03", "distributionVersion": "0.3.0rc3"},
            "bad_distribution_version": {"distributionVersion": "0.3.0.rc3"},
            "dist_mismatch": {"distributionVersion": "0.3.0rc2"},
            "stable_with_rc_dist": {
                "runtimeVersion": "0.3.0",
                "distributionVersion": "0.3.0rc2",
            },
            "runtime_non_str": {"runtimeVersion": 302},
            "uri_non_str": {"uri": None},
        }
        for name, overrides in cases.items():
            with self.subTest(case=name):
                self._assert_rejected(**overrides)

    def test_release_not_dict(self) -> None:
        for bad in (None, [], "x", 3):
            with self.assertRaises(mr.MobileRuntimeError):
                mr._validate_release(bad, "x64")


_MISSING = object()


# ---------------------------------------------------------------------------
# stage / activate / executable / rollback
# ---------------------------------------------------------------------------


class StageActivateTests(_StagedRuntimeCase):
    def test_stage_does_not_activate_then_activate_and_persist(self) -> None:
        runtime = self.make_runtime()
        self.assertIsNone(runtime.current())
        self.assertIsNone(runtime.previous())
        wheel = self.make_wheel("rc1.whl", runtime_version=RUNTIME_RC1)
        version = self.stage(runtime, wheel, runtime_version=RUNTIME_RC1)
        self.assertEqual(version, RUNTIME_RC1)
        # stage 不激活
        self.assertIsNone(runtime.current())
        self.assertIsNone(runtime.previous())
        self.assert_no_stage_leftovers()
        target = self.root / "runtimes" / RUNTIME_RC1
        self.assertTrue(target.is_dir())
        self.assertTrue((target / "install.json").is_file())
        exe = runtime.executable(version)
        self.assertEqual(
            exe,
            target
            / "payload"
            / "deepseek_harness_runtime"
            / "runtime"
            / "deepseek-harness-sdk-runtime-linux-x64",
        )
        self.assertTrue(exe.is_file())
        # 许可与必要资源保留
        payload = target / "payload"
        dist_info = f"deepseek_harness_runtime_bin-{DIST_RC1}.dist-info"
        self.assertTrue((payload / dist_info / "licenses" / "LICENSE").is_file())
        self.assertTrue((payload / dist_info / "licenses" / "THIRD_PARTY_NOTICES.md").is_file())
        self.assertTrue((payload / dist_info / "METADATA").is_file())
        self.assertTrue(runtime.executable(version).stat().st_size > 0)
        self.assertEqual(runtime.activate(version), version)
        self.assertEqual(runtime.current(), version)
        self.assertIsNone(runtime.previous())
        # 持久化：新实例读取一致
        reopened = self.make_runtime()
        self.assertEqual(reopened.current(), version)
        self.assertIsNone(reopened.previous())
        self.assertTrue(reopened.executable(version).is_file())
        self.probe_mock.assert_called_with(exe, version)

    def test_stage_new_version_keeps_old_untouched(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        old_exe = runtime.executable(v1)
        old_bytes = old_exe.read_bytes()
        old_mtime = old_exe.stat().st_mtime_ns
        wheel2 = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel2, runtime_version=RUNTIME_RC2)
        self.assertEqual(v2, RUNTIME_RC2)
        self.assertEqual(runtime.current(), v1)
        self.assertEqual(old_exe.read_bytes(), old_bytes)
        self.assertEqual(old_exe.stat().st_mtime_ns, old_mtime)
        self.assertEqual(runtime.activate(v2), v2)
        self.assertEqual(runtime.current(), v2)
        self.assertEqual(runtime.previous(), v1)
        self.assertEqual(old_exe.read_bytes(), old_bytes)

    def test_arm64_wheel_and_cross_arch_rejected(self) -> None:
        runtime = self.make_runtime("arm64")
        wheel = self.make_wheel("arm.whl", runtime_version=RUNTIME_RC1, arch="arm64")
        v = self.stage(runtime, wheel, runtime_version=RUNTIME_RC1, arch="arm64")
        self.assertEqual(runtime.activate(v), v)
        exe = runtime.executable(v)
        self.assertTrue(exe.name.endswith("deepseek-harness-sdk-runtime-linux-arm64"))
        self.assertTrue(exe.is_file())
        self.assertTrue((exe.parent / (exe.name + "-rg")).is_file())

        x64_wheel = self.make_wheel("x64-for-arm.whl", runtime_version=RUNTIME_RC2, arch="x64")
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(runtime, x64_wheel, runtime_version=RUNTIME_RC2, arch="x64")
        self.assertEqual(runtime.current(), v)
        self.assertFalse((self.root / "runtimes" / RUNTIME_RC2).exists())
        self.assert_no_stage_leftovers()

        x64_runtime = self.make_runtime("x64")
        arm_wheel = self.make_wheel("arm-for-x64.whl", runtime_version=RUNTIME_RC2, arch="arm64")
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(x64_runtime, arm_wheel, runtime_version=RUNTIME_RC2, arch="arm64")

    def test_stage_requires_newer_and_stable_never_auto_rc(self) -> None:
        # rc 通道
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC2)
        self.assertEqual(v1, RUNTIME_RC2)
        lower = self.make_wheel("rc1-later.whl", runtime_version=RUNTIME_RC1)
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(runtime, lower, runtime_version=RUNTIME_RC1)
        same = self.make_wheel("rc2-again.whl", runtime_version=RUNTIME_RC2)
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(runtime, same, runtime_version=RUNTIME_RC2)
        higher = self.make_wheel("rc3.whl", runtime_version=RUNTIME_RC3)
        self.assertEqual(
            self.stage(runtime, higher, runtime_version=RUNTIME_RC3), RUNTIME_RC3
        )
        self.assertEqual(runtime.current(), RUNTIME_RC2)

        # rc -> 同版本稳定版允许
        runtime2 = self.make_runtime()
        root2 = self.base / "root2"
        runtime2 = self._runtime_at(root2, "x64")
        w_rc = self._wheel_at("r2-rc2.whl", runtime_version=RUNTIME_RC2)
        self._stage_at(runtime2, w_rc, RUNTIME_RC2)
        runtime2.activate(RUNTIME_RC2)
        w_stable = self._wheel_at("r2-stable.whl", runtime_version=RUNTIME_RC2.replace("rc2", "") if False else "0.3.0")
        self.assertEqual(
            self._stage_at(runtime2, w_stable, "0.3.0", dist_version="0.3.0"),
            "0.3.0",
        )
        runtime2.activate("0.3.0")
        w_rc_next = self._wheel_at("r2-rcnext.whl", runtime_version="0.3.1-rc.1")
        with self.assertRaises(mr.MobileRuntimeError):
            self._stage_at(runtime2, w_rc_next, "0.3.1-rc.1")
        w_patch = self._wheel_at("r2-patch.whl", runtime_version="0.3.1")
        self.assertEqual(self._stage_at(runtime2, w_patch, "0.3.1"), "0.3.1")

    def _runtime_at(self, root: Path, arch: str) -> mr.MobileRuntime:
        with mock.patch.object(mr, "_detect_arch", return_value=arch):
            return mr.MobileRuntime(root)

    def _wheel_at(self, name: str, *, runtime_version: str) -> Path:
        dist = mr._parse_version(runtime_version).distribution_version()
        path = self.base / name
        _write_wheel(path, _default_entries(dist, "x64"))
        return path

    def _stage_at(
        self,
        runtime: mr.MobileRuntime,
        wheel: Path,
        runtime_version: str,
        *,
        dist_version: str | None = None,
    ) -> str:
        dist = dist_version or mr._parse_version(runtime_version).distribution_version()
        release = _release_for(wheel, runtime_version, dist, "x64")
        with mock.patch.object(mr, "_open_url", return_value=FakeResponse(wheel.read_bytes())):
            return runtime.stage(release)

    def test_sha_size_status_and_redirect_failures_are_atomic(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        state_before = (self.root / "state.json").read_bytes()
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        size = wheel.stat().st_size

        # sha 不匹配
        bad_sha = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64", sha256="0" * 64)
        with mock.patch.object(mr, "_open_url", return_value=FakeResponse(wheel.read_bytes())):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(bad_sha)
        # size 与真实不符（Content-Length 与 release 不符）
        bad_size = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64", size_bytes=size - 1)
        with mock.patch.object(mr, "_open_url", return_value=FakeResponse(wheel.read_bytes())):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(bad_size)
        # 无 Content-Length、流超出大小限制
        short = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64", size_bytes=size - 1)
        with mock.patch.object(
            mr, "_open_url", return_value=FakeResponse(wheel.read_bytes(), headers={})
        ):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(short)
        # 无 Content-Length、流不足
        long = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64", size_bytes=size + 10)
        with mock.patch.object(
            mr, "_open_url", return_value=FakeResponse(wheel.read_bytes(), headers={})
        ):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(long)
        # 响应状态异常
        bad_status = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64")
        with mock.patch.object(
            mr, "_open_url", return_value=FakeResponse(wheel.read_bytes(), status=500)
        ):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(bad_status)
        # 重定向拒绝（真实 handler 与下载路径两层）
        handler = mr._NoRedirect()
        with self.assertRaises(mr.MobileRuntimeError):
            handler.redirect_request(None, None, 302, "Found", {}, "https://evil.example/x")
        redirect_release = _release_for(wheel, RUNTIME_RC2, DIST_RC2, "x64")
        with mock.patch.object(
            mr, "_open_url", side_effect=mr.MobileRuntimeError("禁止重定向（HTTP 302）")
        ):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(redirect_release)
        # 非 https 直连 _open_url 拒绝
        with self.assertRaises(mr.MobileRuntimeError):
            mr._open_url("http://files.pythonhosted.org/x", 1)
        # 全部失败后状态不变、无残留
        self.assertEqual(runtime.current(), v1)
        self.assertEqual((self.root / "state.json").read_bytes(), state_before)
        self.assertFalse((self.root / "runtimes" / RUNTIME_RC2).exists())
        self.assert_no_stage_leftovers()
        self.assertTrue(runtime.executable(v1).is_file())

    def test_probe_failure_aborts_stage_atomically(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        self.probe_mock.side_effect = mr.MobileRuntimeError("--version 输出不符")
        try:
            with self.assertRaises(mr.MobileRuntimeError):
                self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        finally:
            self.probe_mock.side_effect = None
        self.assertFalse((self.root / "runtimes" / RUNTIME_RC2).exists())
        self.assertEqual(runtime.current(), v1)
        self.assert_no_stage_leftovers()

    def test_existing_target_reuse_and_conflict(self) -> None:
        runtime = self.make_runtime()
        wheel = self.make_wheel("rc1.whl", runtime_version=RUNTIME_RC1)
        self.assertEqual(self.stage(runtime, wheel, runtime_version=RUNTIME_RC1), RUNTIME_RC1)
        first_exe = runtime.executable(RUNTIME_RC1).read_bytes()
        # 相同 release 重复 stage：幂等
        self.assertEqual(self.stage(runtime, wheel, runtime_version=RUNTIME_RC1), RUNTIME_RC1)
        self.assertEqual(runtime.executable(RUNTIME_RC1).read_bytes(), first_exe)
        # 同版本不同 wheel 内容：拒绝覆盖
        other = self.make_wheel(
            "rc1-other.whl",
            runtime_version=RUNTIME_RC1,
            replace={"deepseek_harness_runtime/__init__.py": (b"# changed\n", 0o100644)},
        )
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(runtime, other, runtime_version=RUNTIME_RC1)
        self.assertEqual(runtime.executable(RUNTIME_RC1).read_bytes(), first_exe)
        # 已安装内容被篡改：拒绝复用
        exe = runtime.executable(RUNTIME_RC1)
        exe.write_bytes(b"tampered")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(RUNTIME_RC1)
        with self.assertRaises(mr.MobileRuntimeError):
            self.stage(runtime, wheel, runtime_version=RUNTIME_RC1)
        self.assert_no_stage_leftovers()


class WheelStructureTests(_StagedRuntimeCase):
    def _expect_reject(self, wheel: Path, *, arch: str = "x64", runtime_version: str = RUNTIME_RC1) -> None:
        shutil.rmtree(self.root, ignore_errors=True)
        runtime = self.make_runtime(arch)
        dist = mr._parse_version(runtime_version).distribution_version()
        release = _release_for(wheel, runtime_version, dist, arch)
        with mock.patch.object(mr, "_open_url", return_value=FakeResponse(wheel.read_bytes())):
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(release)
        self.assertFalse((self.root / "runtimes" / runtime_version).exists())
        self.assertIsNone(runtime.current())
        self.assert_no_stage_leftovers()

    def test_bad_wheels_rejected(self) -> None:
        dist = DIST_RC1
        _, entry_rel, rg_rel, dist_info = mr._expected_files(dist, "x64")
        downloads = f"deepseek_harness_runtime/runtime/linux-x64/downloads.json"

        def record_bad_digest(text: str, _dist_info: str) -> str:
            lines = text.splitlines()
            lines.sort(key=lambda line: 0 if "deepseek_harness_runtime/__init__.py" in line else 1)
            lines[0] = lines[0].split(",")[0] + ",sha256=" + "A" * 43 + "," + lines[0].split(",")[2]
            return "\n".join(lines) + "\n"

        def record_missing_row(text: str, _dist_info: str) -> str:
            return "\n".join(l for l in text.splitlines() if rg_rel not in l) + "\n"

        def record_extra_row(text: str, _dist_info: str) -> str:
            return text + "deepseek_harness_runtime/runtime/evil,sha256=" + "A" * 43 + ",1\n"

        def record_bad_size(text: str, _dist_info: str) -> str:
            out = []
            for line in text.splitlines():
                if rg_rel in line:
                    parts = line.split(",")
                    parts[2] = str(int(parts[2]) + 1)
                    line = ",".join(parts)
                out.append(line)
            return "\n".join(out) + "\n"

        def record_missing_hash(text: str, _dist_info: str) -> str:
            out = []
            for line in text.splitlines():
                if "__init__.py" in line:
                    parts = line.split(",")
                    line = parts[0] + ",," + parts[2]
                out.append(line)
            return "\n".join(out) + "\n"

        cases: dict[str, list[tuple[str, bytes, int]]] = {
            "path_traversal": _default_entries(dist, "x64", extra=[("../evil.txt", b"x", 0o100644)]),
            "path_traversal_inner": _default_entries(
                dist, "x64", extra=[("deepseek_harness_runtime/../../evil", b"x", 0o100644)]
            ),
            "absolute_path": _default_entries(dist, "x64", extra=[("/etc/evil", b"x", 0o100644)]),
            "backslash": _default_entries(
                dist, "x64", extra=[("deepseek_harness_runtime\\evil.py", b"x", 0o100644)]
            ),
            "colon": _default_entries(dist, "x64", extra=[("c:evil", b"x", 0o100644)]),
            "duplicate": _default_entries(
                dist,
                "x64",
                extra=[("deepseek_harness_runtime/__init__.py", b"dup", 0o100644)],
            ),
            "unknown_dir": _default_entries(dist, "x64", extra=[("evil/", b"", stat.S_IFDIR | 0o755)]),
            "symlink": _default_entries(
                dist,
                "x64",
                replace={downloads: (b"/etc/passwd", stat.S_IFLNK | 0o777)},
            ),
            "unknown_executable": _default_entries(
                dist,
                "x64",
                extra=[("deepseek_harness_runtime/runtime/evil-bin", b"x", 0o100755)],
            ),
            "unknown_py": _default_entries(
                dist, "x64", extra=[("deepseek_harness_runtime/evil.py", b"x", 0o100644)]
            ),
            "missing_rg": _default_entries(dist, "x64", omit={rg_rel}),
            "missing_entry": _default_entries(dist, "x64", omit={entry_rel}),
            "missing_license": _default_entries(
                dist, "x64", omit={f"{dist_info}/licenses/LICENSE"}
            ),
            "missing_notices": _default_entries(
                dist, "x64", omit={f"{dist_info}/licenses/THIRD_PARTY_NOTICES.md"}
            ),
            "missing_record": _default_entries(dist, "x64", omit_record=True),
            "metadata_wrong_name": _default_entries(
                dist, "x64", metadata=_default_metadata(dist).replace(PACKAGE, "evil-pkg")
            ),
            "metadata_wrong_version": _default_entries(
                dist, "x64", metadata=_default_metadata(dist).replace(f"Version: {dist}", "Version: 9.9.9")
            ),
            "metadata_wrong_license": _default_entries(
                dist, "x64", metadata=_default_metadata(dist).replace("License-Expression: MIT", "License-Expression: GPL-3.0")
            ),
            "metadata_missing_license_file": _default_entries(
                dist, "x64", metadata=_default_metadata(dist).replace("License-File: LICENSE\n", "")
            ),
            "metadata_missing_requires_python": _default_entries(
                dist, "x64", metadata=_default_metadata(dist).replace("Requires-Python: >=3.10\n", "")
            ),
            "wheel_wrong_tag": _default_entries(
                dist,
                "x64",
                wheel_text=_default_wheel_text("x64").replace("x86_64", "aarch64"),
            ),
            "record_bad_digest": _default_entries(dist, "x64", record_mutator=record_bad_digest),
            "record_missing_row": _default_entries(dist, "x64", record_mutator=record_missing_row),
            "record_extra_row": _default_entries(dist, "x64", record_mutator=record_extra_row),
            "record_bad_size": _default_entries(dist, "x64", record_mutator=record_bad_size),
            "record_missing_hash": _default_entries(dist, "x64", record_mutator=record_missing_hash),
        }
        for name, entries in cases.items():
            with self.subTest(case=name):
                wheel = self.base / f"bad-{name}.whl"
                _write_wheel(wheel, entries)
                self._expect_reject(wheel)
                if wheel.exists():
                    wheel.unlink()

    def test_not_a_zip_rejected(self) -> None:
        wheel = self.base / "not-zip.whl"
        wheel.write_bytes(b"this is not a zip archive")
        self._expect_reject(wheel)

    def test_arm64_structure_unknown_and_missing_rejected(self) -> None:
        dist = DIST_RC1
        _, _, rg_rel, _ = mr._expected_files(dist, "arm64")
        wheel = self.base / "arm-missing-rg.whl"
        _write_wheel(wheel, _default_entries(dist, "arm64", omit={rg_rel}))
        self._expect_reject(wheel, arch="arm64")
        wheel2 = self.base / "arm-extra.whl"
        _write_wheel(
            wheel2,
            _default_entries(
                dist, "arm64", extra=[("deepseek_harness_runtime/runtime/evil", b"x", 0o100755)]
            ),
        )
        self._expect_reject(wheel2, arch="arm64")


class ExecutableAndSwitchTests(_StagedRuntimeCase):
    def test_executable_rejects_custom_paths_and_unvalidated(self) -> None:
        runtime, version = self.activate_fresh("x64", RUNTIME_RC1)
        for bad in (
            "",
            "../0.3.0-rc.1",
            str(runtime.executable(version)),
            "/usr/bin/dsh",
            "0.3.0-rc.1/../../x",
            "C:\\runtime.exe",
            "0.3.0-rc.2",
            "0.3.0-rc.01",
            None,
            3,
            Path("/tmp/x"),
        ):
            with self.subTest(value=bad):
                with self.assertRaises(mr.MobileRuntimeError):
                    runtime.executable(bad)  # type: ignore[arg-type]

    def test_executable_detects_tampering(self) -> None:
        runtime, version = self.activate_fresh("x64", RUNTIME_RC1)
        exe = runtime.executable(version)
        original_exe = exe.read_bytes()
        rg = exe.parent / (exe.name + "-rg")
        original_rg = rg.read_bytes()

        exe.write_bytes(b"tampered")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)
        exe.write_bytes(original_exe)

        rg.write_bytes(b"tampered")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)
        rg.write_bytes(original_rg)

        install_meta = self.root / "runtimes" / version / "install.json"
        original_meta = install_meta.read_text(encoding="utf-8")
        data = json.loads(original_meta)
        data["files"][0]["sha256"] = "0" * 64
        install_meta.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)
        data = json.loads(original_meta)
        data["entry"] = "evil"
        install_meta.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)
        data = json.loads(original_meta)
        data["extra"] = True
        install_meta.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)
        install_meta.write_text(original_meta, encoding="utf-8")
        self.assertTrue(runtime.executable(version).is_file())

        # 删除文件
        exe.unlink()
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(version)

    def test_activate_verifies_before_switch(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        state_before = (self.root / "state.json").read_bytes()
        self.probe_mock.side_effect = mr.MobileRuntimeError("--version 输出不符")
        try:
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.activate(v2)
        finally:
            self.probe_mock.side_effect = None
        self.assertEqual(runtime.current(), v1)
        self.assertIsNone(runtime.previous())
        self.assertEqual((self.root / "state.json").read_bytes(), state_before)
        # 未安装版本不能激活
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.activate("9.9.9")
        self.assertEqual(runtime.current(), v1)
        # 源码篡改也不能激活
        exe2 = runtime.executable(v2)
        exe2.write_bytes(b"tampered")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.activate(v2)
        self.assertEqual(runtime.current(), v1)
        # 恢复后可激活
        wheel_again = self.make_wheel("rc2b.whl", runtime_version=RUNTIME_RC2)
        self.assertEqual(exe2.read_bytes(), b"tampered")
        self.assertNotEqual(wheel_again.read_bytes(), b"tampered")
        runtime = self.make_runtime()
        self.assertEqual(runtime.current(), v1)

    def test_activate_is_idempotent_and_probe_used(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        self.probe_mock.reset_mock()
        self.assertEqual(runtime.activate(v1), v1)
        self.assertEqual(runtime.current(), v1)
        self.assertIsNone(runtime.previous())
        self.probe_mock.assert_called_once()

    def test_rollback(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        runtime.activate(v2)
        self.assertEqual(runtime.current(), v2)
        self.assertEqual(runtime.previous(), v1)
        self.assertEqual(runtime.rollback(), v1)
        self.assertEqual(runtime.current(), v1)
        self.assertIsNone(runtime.previous())
        state_before = (self.root / "state.json").read_bytes()
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.rollback()
        self.assertEqual((self.root / "state.json").read_bytes(), state_before)
        self.assertEqual(self.make_runtime().current(), v1)

    def test_rollback_without_previous_raises(self) -> None:
        runtime = self.make_runtime()
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.rollback()
        runtime, _ = self.activate_fresh("x64", RUNTIME_RC1)
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.rollback()
        self.assertEqual(runtime.current(), RUNTIME_RC1)

    def test_rollback_verifies_previous_before_switch(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        runtime.activate(v2)
        state_before = (self.root / "state.json").read_bytes()
        self.probe_mock.side_effect = mr.MobileRuntimeError("--version 输出不符")
        try:
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.rollback()
        finally:
            self.probe_mock.side_effect = None
        self.assertEqual(runtime.current(), v2)
        self.assertEqual(runtime.previous(), v1)
        self.assertEqual((self.root / "state.json").read_bytes(), state_before)
        # 上一版被篡改也拒绝回退
        runtime.executable(v1).write_bytes(b"tampered")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.rollback()
        self.assertEqual(runtime.current(), v2)

    def test_state_corruption_self_heals_without_lockout(self) -> None:
        runtime = self.make_runtime()
        state_path = self.root / "state.json"
        backup_path = self.root / "state.json.bak"
        self.root.mkdir(parents=True, exist_ok=True)
        for content in (
            "not json",
            "[]",
            "{}",
            json.dumps({"current": "0.3.0-rc.1"}),
            json.dumps({"current": "bad", "previous": None}),
            json.dumps({"current": None, "previous": "0.3.0-rc.1", "extra": 1}),
            json.dumps({"current": 3, "previous": None}),
            json.dumps({"current": "0.3.0-rc.1\n", "previous": None}),
        ):
            with self.subTest(content=content):
                for old in self.root.glob("state.json.corrupt-*"):
                    old.unlink()
                backup_path.unlink(missing_ok=True)
                state_path.write_text(content, encoding="utf-8")
                # 无有效备份：归档损坏文件并视为未配置，不抛错锁死
                self.assertIsNone(runtime.current())
                self.assertIsNone(runtime.previous())
                self.assertFalse(state_path.exists())
                self.assertEqual(len(list(self.root.glob("state.json.corrupt-*"))), 1)
        self.assertIsNone(runtime.current())


# ---------------------------------------------------------------------------
# 握手失败/重启/回退后的同版本重试复用
# ---------------------------------------------------------------------------


class RetryReuseTests(_StagedRuntimeCase):
    def _release(self, wheel: Path, runtime_version: str) -> dict:
        dist = mr._parse_version(runtime_version).distribution_version()
        return _release_for(wheel, runtime_version, dist, "x64")

    def _snapshot(self, path: Path) -> dict:
        out: dict[str, tuple] = {}
        for item in sorted(path.rglob("*")):
            rel = item.relative_to(path).as_posix()
            st = item.lstat()
            if stat.S_ISLNK(st.st_mode):
                out[rel] = ("link", os.readlink(item))
            elif item.is_dir():
                out[rel] = ("dir",)
            else:
                out[rel] = (
                    "file",
                    st.st_size,
                    st.st_mtime_ns,
                    hashlib.sha256(item.read_bytes()).hexdigest(),
                )
        return out

    def test_retry_after_stage_before_restart_reuses_same_version(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        release = self._release(wheel, RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        self.assertEqual(runtime.current(), v1)
        target = self.root / "runtimes" / v2
        snapshot = self._snapshot(target)

        # 模拟 App 重启：新实例、同版本同 release 重试，不下载、不探测、不改动目录
        restarted = self.make_runtime()
        self.probe_mock.reset_mock()
        with mock.patch.object(mr, "_open_url") as open_mock:
            self.assertEqual(restarted.stage(release), v2)
        open_mock.assert_not_called()
        self.probe_mock.assert_not_called()
        self.assertEqual(self._snapshot(target), snapshot)
        self.assertEqual(restarted.current(), v1)
        self.assertIsNone(restarted.previous())
        self.assert_no_stage_leftovers()
        # 随后手工激活同一新版
        self.assertEqual(restarted.activate(v2), v2)
        self.assertEqual(restarted.current(), v2)
        self.assertEqual(restarted.previous(), v1)
        self.assertTrue(restarted.executable(v2).is_file())

    def test_retry_same_version_after_rollback(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        release = self._release(wheel, RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        runtime.activate(v2)
        self.assertEqual(runtime.rollback(), v1)
        self.assertEqual(runtime.current(), v1)
        self.assertIsNone(runtime.previous())
        target = self.root / "runtimes" / v2
        snapshot = self._snapshot(target)

        fresh = self.make_runtime()
        self.probe_mock.reset_mock()
        with mock.patch.object(mr, "_open_url") as open_mock:
            self.assertEqual(fresh.stage(release), v2)
        open_mock.assert_not_called()
        self.probe_mock.assert_not_called()
        self.assertEqual(self._snapshot(target), snapshot)
        self.assertEqual(fresh.current(), v1)
        self.assertIsNone(fresh.previous())
        self.assertEqual(fresh.activate(v2), v2)
        self.assertEqual(fresh.current(), v2)
        self.assertEqual(fresh.previous(), v1)
        # 可再次回退
        self.assertEqual(fresh.rollback(), v1)
        self.assertEqual(fresh.current(), v1)

    def test_retry_same_version_with_different_wheel_digest_rejected(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        target = self.root / "runtimes" / v2
        snapshot = self._snapshot(target)
        other = self.make_wheel(
            "rc2-other.whl",
            runtime_version=RUNTIME_RC2,
            replace={"deepseek_harness_runtime/__init__.py": (b"# other\n", 0o100644)},
        )
        other_release = self._release(other, RUNTIME_RC2)
        self.assertNotEqual(other_release["sha256"], self._release(wheel, RUNTIME_RC2)["sha256"])
        with mock.patch.object(mr, "_open_url") as open_mock:
            with self.assertRaises(mr.MobileRuntimeError):
                runtime.stage(other_release)
        open_mock.assert_not_called()
        self.assertEqual(self._snapshot(target), snapshot)
        self.assertEqual(runtime.current(), v1)
        self.assertEqual(runtime.activate(v2), v2)

    def _corruptions(self, target: Path, v2: str):
        payload = target / "payload"
        entry = payload / "deepseek_harness_runtime" / "runtime" / "deepseek-harness-sdk-runtime-linux-x64"
        rg = entry.parent / (entry.name + "-rg")
        meta = target / "install.json"

        def extra_payload_file() -> None:
            (entry.parent / "evil").write_bytes(b"x")

        def missing_file() -> None:
            rg.unlink()

        def tampered_entry() -> None:
            entry.write_bytes(b"tampered")

        def extra_top_level() -> None:
            (target / "evil.txt").write_bytes(b"x")

        def unknown_dir() -> None:
            (payload / "evil" / "sub").mkdir(parents=True)

        def extra_install_meta_key() -> None:
            data = json.loads(meta.read_text(encoding="utf-8"))
            data["extra"] = True
            meta.write_text(json.dumps(data), encoding="utf-8")

        def meta_file_hash_tamper() -> None:
            data = json.loads(meta.read_text(encoding="utf-8"))
            data["files"][0]["sha256"] = "0" * 64
            meta.write_text(json.dumps(data), encoding="utf-8")

        def symlink_in_payload() -> None:
            try:
                os.symlink(str(entry), str(entry.parent / "evil-link"))
            except (OSError, NotImplementedError) as exc:
                raise unittest.SkipTest(f"无法创建符号链接: {exc}") from exc

        return {
            "extra_payload_file": extra_payload_file,
            "missing_file": missing_file,
            "tampered_entry": tampered_entry,
            "extra_top_level": extra_top_level,
            "unknown_dir": unknown_dir,
            "extra_install_meta_key": extra_install_meta_key,
            "meta_file_hash_tamper": meta_file_hash_tamper,
            "symlink_in_payload": symlink_in_payload,
        }

    def test_corrupted_existing_target_is_not_reused_nor_overwritten(self) -> None:
        for name in (
            "extra_payload_file",
            "missing_file",
            "tampered_entry",
            "extra_top_level",
            "unknown_dir",
            "extra_install_meta_key",
            "meta_file_hash_tamper",
            "symlink_in_payload",
        ):
            with self.subTest(case=name):
                shutil.rmtree(self.root, ignore_errors=True)
                runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
                wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
                release = self._release(wheel, RUNTIME_RC2)
                v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
                target = self.root / "runtimes" / v2
                self._corruptions(target, v2)[name]()
                corrupted = self._snapshot(target)
                with mock.patch.object(mr, "_open_url") as open_mock:
                    with self.assertRaises(mr.MobileRuntimeError):
                        runtime.stage(release)
                open_mock.assert_not_called()
                # 不覆盖已有目录：损坏内容原样保留
                self.assertEqual(self._snapshot(target), corrupted)
                self.assertEqual(runtime.current(), v1)
                self.assertIsNone(runtime.previous())
                self.assert_no_stage_leftovers()
                # 不返回、不激活、不启动损坏版本
                with self.assertRaises(mr.MobileRuntimeError):
                    runtime.executable(v2)
                with self.assertRaises(mr.MobileRuntimeError):
                    runtime.activate(v2)
                self.assertEqual(runtime.current(), v1)

    def test_executable_rejects_extra_files_and_top_level_entries(self) -> None:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        exe = runtime.executable(v1)
        extra = exe.parent / "evil"
        extra.write_bytes(b"x")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(v1)
        extra.unlink()
        self.assertTrue(runtime.executable(v1).is_file())
        target = self.root / "runtimes" / v1
        (target / "evil.txt").write_bytes(b"x")
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.executable(v1)
        with self.assertRaises(mr.MobileRuntimeError):
            runtime.activate(v1)
        (target / "evil.txt").unlink()
        self.assertTrue(runtime.executable(v1).is_file())


# ---------------------------------------------------------------------------
# stage 独立核对官方 PyPI 版本元数据
# ---------------------------------------------------------------------------


def _metadata_for_release(release: dict) -> dict:
    filename = mr._expected_wheel_filename(release["distributionVersion"], release["arch"])
    return {
        "info": {
            "name": PACKAGE,
            "version": release["distributionVersion"],
            "yanked": False,
            "license_expression": "MIT",
            "requires_python": ">=3.10",
        },
        "urls": [
            {
                "filename": filename,
                "url": release["uri"],
                "size": release["sizeBytes"],
                "digests": {"sha256": release["sha256"]},
                "packagetype": "bdist_wheel",
                "requires_python": ">=3.10",
                "yanked": False,
            }
        ],
    }


class OfficialMetadataTests(_StagedRuntimeCase):
    PATCH_OFFICIAL = False

    def setUp(self) -> None:
        super().setUp()
        self.runtime = self.make_runtime()
        self.wheel = self.make_wheel("rc3.whl", runtime_version=RUNTIME_RC3)
        self.release = _release_for(self.wheel, RUNTIME_RC3, DIST_RC3, "x64")
        self.meta = _metadata_for_release(self.release)
        self.meta_url = mr.PYPI_JSON_URL_TEMPLATE.format(distribution=DIST_RC3)
        self.wheel_bytes = self.wheel.read_bytes()
        self.calls: list[str] = []

    def _install_fake_open(self, meta_bytes: bytes):
        def fake_open(url: str, timeout: float) -> FakeResponse:
            self.calls.append(url)
            if url == self.meta_url:
                return FakeResponse(meta_bytes)
            if url == self.release["uri"]:
                return FakeResponse(self.wheel_bytes)
            raise AssertionError(f"unexpected url {url}")

        return mock.patch.object(mr, "_open_url", side_effect=fake_open)

    def test_stage_checks_official_version_metadata_before_download(self) -> None:
        meta_bytes = json.dumps(self.meta).encode("utf-8")
        with self._install_fake_open(meta_bytes):
            self.assertEqual(self.runtime.stage(self.release), RUNTIME_RC3)
        self.assertEqual(self.calls, [self.meta_url, self.release["uri"]])
        self.runtime.activate(RUNTIME_RC3)
        self.assertTrue(self.runtime.executable(RUNTIME_RC3).is_file())
        self.assert_no_stage_leftovers()

    def test_release_mismatching_official_metadata_rejected_before_download(self) -> None:
        meta_bytes = json.dumps(self.meta).encode("utf-8")
        cases = {
            "sha": {"sha256": "0" * 64},
            "size": {"sizeBytes": self.release["sizeBytes"] + 1},
            "uri_path": {
                "uri": self.release["uri"].replace("/packages/aa/bb/", "/packages/cc/dd/")
            },
        }
        for name, override in cases.items():
            with self.subTest(case=name):
                shutil.rmtree(self.root, ignore_errors=True)
                self.calls.clear()
                candidate = dict(self.release)
                candidate.update(override)
                with self._install_fake_open(meta_bytes):
                    with self.assertRaises(mr.MobileRuntimeError):
                        self.runtime.stage(candidate)
                self.assertEqual(self.calls, [self.meta_url])
                self.assertFalse((self.root / "runtimes" / RUNTIME_RC3).exists())
                self.assert_no_stage_leftovers()

    def test_tampered_official_metadata_rejected(self) -> None:
        def mutate(fn) -> dict:
            meta = json.loads(json.dumps(self.meta))
            fn(meta)
            return meta

        def item(meta: dict) -> dict:
            return meta["urls"][0]

        cases = {
            "info_name": mutate(lambda m: m["info"].update(name="evil")),
            "info_version": mutate(lambda m: m["info"].update(version=DIST_RC2)),
            "info_yanked": mutate(lambda m: m["info"].update(yanked=True)),
            "info_license": mutate(lambda m: m["info"].update(license_expression="Apache-2.0")),
            "info_requires_python": mutate(lambda m: m["info"].update(requires_python=">=3.8")),
            "file_yanked": mutate(lambda m: item(m).update(yanked=True)),
            "file_sha": mutate(lambda m: item(m)["digests"].update(sha256="0" * 64)),
            "file_sha_missing": mutate(lambda m: item(m).pop("digests")),
            "file_size": mutate(lambda m: item(m).update(size=item(m)["size"] - 1)),
            "file_size_zero": mutate(lambda m: item(m).update(size=0)),
            "file_url_http": mutate(
                lambda m: item(m).update(url=item(m)["url"].replace("https://", "http://"))
            ),
            "file_url_other_host": mutate(
                lambda m: item(m).update(
                    url=item(m)["url"].replace("files.pythonhosted.org", "evil.example.com")
                )
            ),
            "file_url_query": mutate(lambda m: item(m).update(url=item(m)["url"] + "?mirror=1")),
            "file_packagetype": mutate(lambda m: item(m).update(packagetype="sdist")),
            "file_requires_python": mutate(lambda m: item(m).update(requires_python=">=3.12")),
            "file_missing": mutate(lambda m: m.update(urls=[])),
            "file_duplicated": mutate(lambda m: m["urls"].append(dict(item(m)))),
            "no_urls": mutate(lambda m: m.update(urls="x")),
            "no_info": mutate(lambda m: m.pop("info")),
        }
        for name, meta in cases.items():
            with self.subTest(case=name):
                self.calls.clear()
                with self._install_fake_open(json.dumps(meta).encode("utf-8")):
                    with self.assertRaises(mr.MobileRuntimeError):
                        self.runtime.stage(self.release)
                self.assertEqual(self.calls, [self.meta_url])
                self.assertFalse((self.root / "runtimes" / RUNTIME_RC3).exists())
                self.assert_no_stage_leftovers()

    def test_official_metadata_network_failure_aborts_before_download(self) -> None:
        with mock.patch.object(mr, "_open_url", side_effect=mr.MobileRuntimeError("请求失败")):
            with self.assertRaises(mr.MobileRuntimeError):
                self.runtime.stage(self.release)
        self.assertFalse((self.root / "runtimes" / RUNTIME_RC3).exists())
        self.assert_no_stage_leftovers()

    def test_retry_reuse_of_existing_target_does_not_need_network(self) -> None:
        meta_bytes = json.dumps(self.meta).encode("utf-8")
        with self._install_fake_open(meta_bytes):
            self.runtime.stage(self.release)
        self.assertEqual(self.calls, [self.meta_url, self.release["uri"]])
        # 首次落盘前已按官方元数据核对；stage 后未激活（如 App 重启）重试同版本不再联网/下载
        self.calls.clear()
        fresh = self.make_runtime()
        with mock.patch.object(mr, "_open_url", side_effect=AssertionError("复用不应联网")):
            self.assertEqual(fresh.stage(self.release), RUNTIME_RC3)
        self.assertEqual(self.calls, [])
        self.assertIsNone(fresh.current())
        fresh.activate(RUNTIME_RC3)
        self.assertEqual(fresh.current(), RUNTIME_RC3)


# ---------------------------------------------------------------------------
# state.json 引用目录损坏 / 损坏 state 恢复 / 备份与 rollback
# ---------------------------------------------------------------------------


class StateRecoveryTests(_StagedRuntimeCase):
    def _two_versions(self) -> tuple[mr.MobileRuntime, str, str]:
        runtime, v1 = self.activate_fresh("x64", RUNTIME_RC1)
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        v2 = self.stage(runtime, wheel, runtime_version=RUNTIME_RC2)
        runtime.activate(v2)
        self.assertEqual(runtime.current(), v2)
        self.assertEqual(runtime.previous(), v1)
        return runtime, v1, v2

    def _break_version(self, version: str) -> None:
        exe = (
            self.root
            / "runtimes"
            / version
            / "payload"
            / "deepseek_harness_runtime"
            / "runtime"
            / "deepseek-harness-sdk-runtime-linux-x64"
        )
        self.assertTrue(exe.is_file())
        exe.write_bytes(b"broken-version")

    def _state_bytes(self) -> bytes:
        return (self.root / "state.json").read_bytes()

    def test_corrupt_current_with_good_previous_rolls_back(self) -> None:
        _runtime, v1, v2 = self._two_versions()
        self._break_version(v2)
        fresh = self.make_runtime()
        # current()/previous() 只读状态，不因引用目录损坏而抛错/锁死
        self.assertEqual(fresh.current(), v2)
        self.assertEqual(fresh.previous(), v1)
        with self.assertRaises(mr.MobileRuntimeError):
            fresh.executable(v2)
        self.assertEqual(fresh.rollback(), v1)
        self.assertEqual(fresh.current(), v1)
        self.assertIsNone(fresh.previous())
        reopened = self.make_runtime()
        self.assertEqual(reopened.current(), v1)
        self.assertIsNone(reopened.previous())
        self.assertTrue(reopened.executable(v1).is_file())

    def test_corrupt_previous_does_not_harm_current_or_block_upgrade(self) -> None:
        _runtime, v1, v2 = self._two_versions()
        self._break_version(v1)
        state_before = self._state_bytes()
        fresh = self.make_runtime()
        self.assertEqual(fresh.current(), v2)
        self.assertEqual(fresh.previous(), v1)
        self.assertTrue(fresh.executable(v2).is_file())
        # previous 损坏：rollback 失败但不改动 current/state
        with self.assertRaises(mr.MobileRuntimeError):
            fresh.rollback()
        self.assertEqual(self._state_bytes(), state_before)
        self.assertEqual(fresh.current(), v2)
        self.assertEqual(fresh.previous(), v1)
        # 下一次升级不被损坏的 previous 阻止；激活后 previous 更新为已校验的 current
        wheel3 = self.make_wheel("rc3.whl", runtime_version=RUNTIME_RC3)
        v3 = self.stage(fresh, wheel3, runtime_version=RUNTIME_RC3)
        fresh.activate(v3)
        self.assertEqual(fresh.current(), v3)
        self.assertEqual(fresh.previous(), v2)
        self.assertTrue(fresh.executable(v3).is_file())
        self.assertEqual(fresh.rollback(), v2)
        self.assertEqual(fresh.current(), v2)

    def test_missing_referenced_directories_do_not_lock_next_upgrade(self) -> None:
        _runtime, v1, v2 = self._two_versions()
        shutil.rmtree(self.root / "runtimes")
        fresh = self.make_runtime()
        self.assertEqual(fresh.current(), v2)
        self.assertEqual(fresh.previous(), v1)
        with self.assertRaises(mr.MobileRuntimeError):
            fresh.executable(v2)
        with self.assertRaises(mr.MobileRuntimeError):
            fresh.rollback()
        self.assertEqual(fresh.current(), v2)
        wheel3 = self.make_wheel("rc3.whl", runtime_version=RUNTIME_RC3)
        v3 = self.stage(fresh, wheel3, runtime_version=RUNTIME_RC3)
        fresh.activate(v3)
        self.assertEqual(fresh.current(), v3)
        self.assertTrue(fresh.executable(v3).is_file())

    def test_corrupt_state_after_rollback_recovers_to_rolled_back_version(self) -> None:
        runtime, v1, v2 = self._two_versions()
        self.assertEqual(runtime.rollback(), v1)
        self.assertEqual(runtime.current(), v1)
        self.assertIsNone(runtime.previous())
        expected = {"current": v1, "previous": None}
        self.assertEqual(json.loads(self._state_bytes()), expected)
        self.assertEqual(json.loads((self.root / "state.json.bak").read_text()), expected)
        # 回退后 state.json 损坏：从备份恢复，绝不恢复到已损坏的 v2
        (self.root / "state.json").write_text("{corrupt", encoding="utf-8")
        fresh = self.make_runtime()
        self.assertEqual(fresh.current(), v1)
        self.assertIsNone(fresh.previous())
        self.assertNotEqual(fresh.current(), v2)
        self.assertEqual(json.loads(self._state_bytes()), expected)
        self.assertEqual(len(list(self.root.glob("state.json.corrupt-*"))), 1)
        self.assertTrue(fresh.executable(v1).is_file())
        # 恢复后仍可继续升级（state 未被损坏文件卡死）
        wheel3 = self.make_wheel("rc3.whl", runtime_version=RUNTIME_RC3)
        v3 = self.stage(fresh, wheel3, runtime_version=RUNTIME_RC3)
        fresh.activate(v3)
        self.assertEqual(fresh.current(), v3)
        self.assertEqual(fresh.previous(), v1)

    def test_unparseable_state_without_usable_backup_resets_and_allows_recovery(self) -> None:
        _runtime, v1, v2 = self._two_versions()
        backup = self.root / "state.json.bak"
        for backup_mode in ("missing", "corrupt", "symlink"):
            with self.subTest(backup=backup_mode):
                (self.root / "state.json").write_text(
                    json.dumps({"current": v2, "previous": v1}), encoding="utf-8"
                )
                backup.unlink(missing_ok=True)
                if backup_mode == "corrupt":
                    backup.write_text("{also-corrupt", encoding="utf-8")
                elif backup_mode == "symlink":
                    try:
                        os.symlink(self.base / "does-not-exist", backup)
                    except (OSError, NotImplementedError):
                        continue
                for old in self.root.glob("state.json.corrupt-*"):
                    old.unlink()
                raw = b"\x00\xffnot json"
                (self.root / "state.json").write_bytes(raw)
                fresh = self.make_runtime()
                self.assertIsNone(fresh.current())
                self.assertIsNone(fresh.previous())
                archived = list(self.root.glob("state.json.corrupt-*"))
                self.assertEqual(len(archived), 1)
                self.assertEqual(archived[0].read_bytes(), raw)
                # 多次读取不重复归档
                self.assertIsNone(fresh.current())
                self.assertEqual(len(list(self.root.glob("state.json.corrupt-*"))), 1)
                self.assertTrue(archived[0].exists())
                # 不锁死：未配置状态下可 stage + activate 恢复服务，备份随后有效
                wheel3 = self.make_wheel(
                    f"rc3-{backup_mode}.whl", runtime_version=RUNTIME_RC3
                )
                v3 = self.stage(fresh, wheel3, runtime_version=RUNTIME_RC3)
                fresh.activate(v3)
                self.assertEqual(fresh.current(), v3)
                self.assertIsNone(fresh.previous())
                self.assertTrue(fresh.executable(v3).is_file())
                self.assertEqual(
                    json.loads((self.root / "state.json.bak").read_text()),
                    {"current": v3, "previous": None},
                )
                shutil.rmtree(self.root / "runtimes" / v3)


class DownloadTimeoutTests(_StagedRuntimeCase):
    def test_download_deadline_enforced(self) -> None:
        wheel = self.make_wheel("rc2.whl", runtime_version=RUNTIME_RC2)
        big = b"x" * (mr._READ_CHUNK + 10)
        release = _release_for(
            wheel, RUNTIME_RC2, DIST_RC2, "x64", size_bytes=len(big) + 100
        )
        response = FakeResponse(big, headers={})
        dest = self.base / "dl.whl"
        with mock.patch.object(mr, "_open_url", return_value=response), mock.patch.object(
            mr.time, "monotonic", side_effect=[0.0, 0.0, 1e9]
        ):
            with self.assertRaisesRegex(mr.MobileRuntimeError, "下载超时"):
                mr._download_wheel(release, dest)


# ---------------------------------------------------------------------------
# 首装基线 / PyPI 元数据 / CLI
# ---------------------------------------------------------------------------


def _official_like_metadata() -> dict:
    urls = []
    for arch, base in mr.BASELINE["archs"].items():
        urls.append(
            {
                "filename": base["wheel"],
                "url": base["uri"],
                "size": base["sizeBytes"],
                "digests": {"sha256": base["sha256"]},
                "packagetype": "bdist_wheel",
                "requires_python": ">=3.10",
                "yanked": False,
            }
        )
    urls.append(
        {
            "filename": "deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl",
            "url": "https://files.pythonhosted.org/packages/08/8b/14c50463b89eb3da57555e471ed0a1051a85d4bb48da967fe6538f5c1082/deepseek_harness_runtime_bin-0.3.0rc2-py3-none-win_amd64.whl",
            "size": 91234085,
            "digests": {"sha256": "869fa6783aaf9034771276c6550729380be4cb2414c80a53f5443f076ee1884c"},
            "packagetype": "bdist_wheel",
            "requires_python": ">=3.10",
            "yanked": False,
        }
    )
    return {
        "info": {
            "name": PACKAGE,
            "version": "0.3.0rc2",
            "yanked": False,
            "license_expression": "MIT",
            "requires_python": ">=3.10",
        },
        "urls": urls,
    }


class BaselineTests(unittest.TestCase):
    def test_baseline_constants_pinned_for_both_archs(self) -> None:
        self.assertEqual(mr.BASELINE["runtimeVersion"], RUNTIME_RC2)
        self.assertEqual(mr.BASELINE["distributionVersion"], DIST_RC2)
        expected = {
            "x64": (
                "deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_x86_64.whl",
                101623730,
                "3f51e90feff92d57b19ddc9a4efbd353c03fef077c4541cc7a6f51ae2c9d44a6",
            ),
            "arm64": (
                "deepseek_harness_runtime_bin-0.3.0rc2-py3-none-manylinux_2_28_aarch64.whl",
                103499228,
                "b6225ac93026a9ca7099cf0b16a14334d1204f22bf60c51b7424cf880d118361",
            ),
        }
        for arch, (filename, size, sha) in expected.items():
            base = mr.BASELINE["archs"][arch]
            self.assertEqual(base["wheel"], filename)
            self.assertEqual(base["sizeBytes"], size)
            self.assertEqual(base["sha256"], sha)
            self.assertEqual(base["uri"].rsplit("/", 1)[1], filename)
            self.assertTrue(base["uri"].startswith("https://files.pythonhosted.org/packages/"))
            release = {
                "runtimeVersion": RUNTIME_RC2,
                "distributionVersion": DIST_RC2,
                "platform": "linux",
                "arch": arch,
                "uri": base["uri"],
                "sizeBytes": size,
                "sha256": sha,
            }
            validated = mr._validate_release(release, arch)
            self.assertEqual(validated, release)
            files, entry, rg, dist = mr._expected_files(DIST_RC2, arch)
            self.assertEqual(base["entry"]["path"], entry)
            self.assertEqual(base["ripgrep"]["path"], rg)
            self.assertIn(entry, files)
            self.assertIn(rg, files)
            self.assertIn(f"{dist}/licenses/LICENSE", files)
            self.assertIn(f"{dist}/licenses/THIRD_PARTY_NOTICES.md", files)
            self.assertEqual(mr._expected_wheel_filename(DIST_RC2, arch), filename)
            self.assertLessEqual(size, mr.MAX_WHEEL_BYTES)

    def test_baseline_release_from_metadata(self) -> None:
        meta = _official_like_metadata()
        for arch in ("x64", "arm64"):
            release = mr._baseline_release(meta, arch)
            base = mr.BASELINE["archs"][arch]
            self.assertEqual(release["runtimeVersion"], RUNTIME_RC2)
            self.assertEqual(release["distributionVersion"], DIST_RC2)
            self.assertEqual(release["platform"], "linux")
            self.assertEqual(release["arch"], arch)
            self.assertEqual(release["uri"], base["uri"])
            self.assertEqual(release["sizeBytes"], base["sizeBytes"])
            self.assertEqual(release["sha256"], base["sha256"])

    def test_baseline_release_rejects_metadata_tampering(self) -> None:
        def mutate(mutator) -> dict:
            meta = json.loads(json.dumps(_official_like_metadata()))
            mutator(meta)
            return meta

        def idx(meta: dict) -> dict:
            return next(u for u in meta["urls"] if u["filename"].endswith("x86_64.whl"))

        cases = {
            "info_name": mutate(lambda m: m["info"].update(name="evil")),
            "info_version": mutate(lambda m: m["info"].update(version="0.3.0rc3")),
            "info_yanked": mutate(lambda m: m["info"].update(yanked=True)),
            "info_license": mutate(lambda m: m["info"].update(license_expression="Apache-2.0")),
            "info_requires_python": mutate(lambda m: m["info"].update(requires_python=">=3.8")),
            "file_yanked": mutate(lambda m: idx(m).update(yanked=True)),
            "file_sha": mutate(lambda m: idx(m)["digests"].update(sha256="0" * 64)),
            "file_size": mutate(lambda m: idx(m).update(size=idx(m)["size"] - 1)),
            "file_url": mutate(lambda m: idx(m).update(url=idx(m)["url"] + "?mirror=1")),
            "file_packagetype": mutate(lambda m: idx(m).update(packagetype="sdist")),
            "file_requires_python": mutate(lambda m: idx(m).update(requires_python=">=3.12")),
            "file_missing": mutate(
                lambda m: m.update(urls=[u for u in m["urls"] if not u["filename"].endswith("x86_64.whl")])
            ),
            "file_duplicated": mutate(
                lambda m: m["urls"].append(dict(idx(m)))
            ),
            "no_urls": mutate(lambda m: m.update(urls="x")),
            "no_info": mutate(lambda m: m.pop("info")),
        }
        for name, meta in cases.items():
            with self.subTest(case=name):
                with self.assertRaises(mr.MobileRuntimeError):
                    mr._baseline_release(meta, "x64")
        for bad in (None, [], "x"):
            with self.assertRaises(mr.MobileRuntimeError):
                mr._baseline_release(bad, "x64")


class ProbeParsingTests(unittest.TestCase):
    def test_parse_version_output(self) -> None:
        self.assertTrue(mr._parse_version_output("0.3.0-rc.2\n", "0.3.0-rc.2"))
        self.assertTrue(mr._parse_version_output("banner\n0.3.0-rc.2\n\n", "0.3.0-rc.2"))
        self.assertFalse(mr._parse_version_output("0.3.0-rc.1\n", "0.3.0-rc.2"))
        self.assertFalse(mr._parse_version_output("", "0.3.0-rc.2"))
        self.assertFalse(mr._parse_version_output("0.3.0-rc.2 extra\n", "0.3.0-rc.2"))
        self.assertFalse(mr._parse_version_output("0.3.0-rc.2\nbanner after\n", "0.3.0-rc.2"))


class InstallFlowTests(_StagedRuntimeCase):
    def _fake_baseline(self, arch: str = "x64") -> tuple[dict, Path, dict]:
        wheel = self.make_wheel(
            f"baseline-{arch}.whl", runtime_version=RUNTIME_RC2, arch=arch
        )
        rel = _release_for(wheel, RUNTIME_RC2, DIST_RC2, arch)
        data = wheel.read_bytes()
        _, entry_rel, rg_rel, _ = mr._expected_files(DIST_RC2, arch)
        entries = {name: content for name, content, _mode in _default_entries(DIST_RC2, arch)}
        baseline = {
            "runtimeVersion": RUNTIME_RC2,
            "distributionVersion": DIST_RC2,
            "archs": {
                arch: {
                    "wheel": mr._expected_wheel_filename(DIST_RC2, arch),
                    "uri": rel["uri"],
                    "sizeBytes": rel["sizeBytes"],
                    "sha256": rel["sha256"],
                    "entry": {
                        "path": entry_rel,
                        "sha256": hashlib.sha256(entries[entry_rel]).hexdigest(),
                    },
                    "ripgrep": {
                        "path": rg_rel,
                        "sha256": hashlib.sha256(entries[rg_rel]).hexdigest(),
                    },
                }
            },
        }
        meta = {
            "info": {
                "name": PACKAGE,
                "version": DIST_RC2,
                "yanked": False,
                "license_expression": "MIT",
                "requires_python": ">=3.10",
            },
            "urls": [
                {
                    "filename": baseline["archs"][arch]["wheel"],
                    "url": rel["uri"],
                    "size": rel["sizeBytes"],
                    "digests": {"sha256": rel["sha256"]},
                    "packagetype": "bdist_wheel",
                    "requires_python": ">=3.10",
                    "yanked": False,
                }
            ],
        }
        return baseline, wheel, meta

    def test_install_baseline_end_to_end_with_fake_metadata(self) -> None:
        baseline, wheel, meta = self._fake_baseline("x64")
        wheel_bytes = wheel.read_bytes()
        meta_bytes = json.dumps(meta).encode("utf-8")
        calls: list[str] = []

        def fake_open(url: str, timeout: float) -> FakeResponse:
            calls.append(url)
            if url == mr.PYPI_BASELINE_JSON_URL:
                return FakeResponse(meta_bytes)
            if url == baseline["archs"]["x64"]["uri"]:
                return FakeResponse(wheel_bytes)
            raise AssertionError(f"unexpected url {url}")

        with mock.patch.object(mr, "BASELINE", baseline), mock.patch.object(
            mr, "_is_linux", return_value=True
        ), mock.patch.object(mr, "_open_url", side_effect=fake_open):
            exe = mr._install_baseline(self.root)
            runtime = self.make_runtime()
            self.assertEqual(runtime.current(), RUNTIME_RC2)
            self.assertIsNone(runtime.previous())
            self.assertEqual(exe, runtime.executable(RUNTIME_RC2))
            self.assertTrue(exe.is_file())
            self.assertEqual(calls[0], mr.PYPI_BASELINE_JSON_URL)
            # 再次运行：已激活则只校验，不重新下载
            calls.clear()
            exe2 = mr._install_baseline(self.root)
            self.assertEqual(exe2, exe)
            self.assertEqual(calls, [])
            # CLI 入口
            rc = mr.main(["install", "--root", str(self.root)])
            self.assertEqual(rc, 0)
            self.assertEqual(calls, [])

    def test_install_refuses_non_linux_and_existing_other_version(self) -> None:
        with mock.patch.object(mr, "_is_linux", return_value=False):
            with self.assertRaises(mr.MobileRuntimeError):
                mr._install_baseline(self.root)
            self.assertEqual(mr.main(["install", "--root", str(self.root)]), 1)
        self.root.mkdir(parents=True, exist_ok=True)
        (self.root / "state.json").write_text(
            json.dumps({"current": RUNTIME_STABLE, "previous": None}), encoding="utf-8"
        )
        with mock.patch.object(mr, "_is_linux", return_value=True), mock.patch.object(
            mr, "_open_url", side_effect=AssertionError("不应联网")
        ):
            with self.assertRaises(mr.MobileRuntimeError):
                mr._install_baseline(self.root)
        self.assertEqual(self.make_runtime().current(), RUNTIME_STABLE)

    def test_install_corrupted_existing_baseline_rejected(self) -> None:
        baseline, wheel, meta = self._fake_baseline("x64")
        wheel_bytes = wheel.read_bytes()
        meta_bytes = json.dumps(meta).encode("utf-8")

        def fake_open(url: str, timeout: float) -> FakeResponse:
            if url == mr.PYPI_BASELINE_JSON_URL:
                return FakeResponse(meta_bytes)
            if url == baseline["archs"]["x64"]["uri"]:
                return FakeResponse(wheel_bytes)
            raise AssertionError(url)

        with mock.patch.object(mr, "BASELINE", baseline), mock.patch.object(
            mr, "_is_linux", return_value=True
        ), mock.patch.object(mr, "_open_url", side_effect=fake_open):
            mr._install_baseline(self.root)
            runtime = self.make_runtime()
            exe = runtime.executable(RUNTIME_RC2)
            exe.write_bytes(b"tampered")
            with self.assertRaises(mr.MobileRuntimeError):
                mr._install_baseline(self.root)


@unittest.skipUnless(
    __import__("os").environ.get("LEGADO_TEST_PYPI") == "1",
    "默认不联网；设置 LEGADO_TEST_PYPI=1 核对官方 PyPI 元数据",
)
class LivePyPITests(unittest.TestCase):
    def test_official_metadata_matches_pinned_baseline(self) -> None:
        meta = mr._fetch_json(mr.PYPI_BASELINE_JSON_URL, mr.MAX_JSON_BYTES)
        for arch in ("x64", "arm64"):
            release = mr._baseline_release(meta, arch)
            base = mr.BASELINE["archs"][arch]
            self.assertEqual(release["sha256"], base["sha256"])
            self.assertEqual(release["sizeBytes"], base["sizeBytes"])
            self.assertEqual(release["uri"], base["uri"])
            # release.uri 与生产 live catalog 完全兼容：严格校验通过且字段原样保留
            self.assertEqual(mr._validate_release(release, arch), release)
        # 生产 live catalog 精确字节（非约数）：x64 101623730 / arm64 103499228
        self.assertEqual(mr.BASELINE["archs"]["x64"]["sizeBytes"], 101623730)
        self.assertEqual(mr.BASELINE["archs"]["arm64"]["sizeBytes"], 103499228)


if __name__ == "__main__":
    unittest.main()
