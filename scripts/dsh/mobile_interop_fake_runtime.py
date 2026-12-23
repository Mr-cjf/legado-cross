#!/usr/bin/env python3
"""互通测试夹具：把可控 fake runtime 注入真实 mobile_bridge（仅测试用）。

用法（由沙箱生成器/互通测试启动）：
  python mobile_interop_fake_runtime.py --root <root> --state-dir <dir> \
      --port <port> --launcher <fake dsh 启动器路径>

行为：
- `import mobile_bridge` 加载 **未修改的真实** mobile_bridge.py，只用实现同一
  公开契约（`arch` / `current()` / `previous()` / `stage()` / `activate()` /
  `rollback()` / `executable()`）的 `FakeRuntime` 替代 `MobileRuntime`，实际
  走真实 `MobileBridge(root, runtime, port=port).prepare()` 与
  `serve_forever()`（真实 TLS、配对码、鉴权、stage/activate/rollback/launch
  隧道全部为生产代码）。
- 端口由调用方指定（测试自选空闲回环端口），避免与其它应用/测试冲突。
- 状态（current/previous、已 stage 版本）保存在 `<state-dir>/fake_state.json`，
  测试可直接预置/检查，实现“版本状态可控”；不访问外网、不读取用户数据。
- 启动后向 stdout 打印一行 `pairing code: LD1.<pin>.<token>`（一次性测试配对
  码，仅经管道交给测试进程；测试不得写入日志或用进程参数传码）。
"""
from __future__ import annotations

import argparse
import json
import os
import re
import signal
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import mobile_bridge  # noqa: E402  (真实生产模块，不修改)

VERSION_RE = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-rc\.(0|[1-9]\d*))?$")
RELEASE_KEYS = frozenset(
    {"runtimeVersion", "distributionVersion", "platform", "arch", "uri", "sizeBytes", "sha256"}
)


class FakeRuntimeError(RuntimeError):
    pass


def _version_key(version: str) -> tuple[int, int, int, int, int]:
    match = VERSION_RE.match(version)
    if match is None:
        raise FakeRuntimeError(f"invalid version: {version!r}")
    major, minor, patch, rc = match.groups()
    if rc is None:
        return (int(major), int(minor), int(patch), 1, 0)
    return (int(major), int(minor), int(patch), 0, int(rc))


class FakeRuntime:
    """与 mobile_runtime.MobileRuntime 公开契约一致的测试替身。"""

    def __init__(self, root: Path, state_dir: Path, launcher: Path):
        self.root = Path(root)
        self.state_dir = Path(state_dir)
        self.launcher = Path(launcher)
        self.arch = "x64"

    # ---- 状态 -------------------------------------------------------------
    def _state_path(self) -> Path:
        return self.state_dir / "fake_state.json"

    def _load(self) -> dict:
        path = self._state_path()
        if not path.exists():
            return {"current": None, "previous": None, "installed": []}
        data = json.loads(path.read_text(encoding="utf-8"))
        return {
            "current": data.get("current"),
            "previous": data.get("previous"),
            "installed": list(data.get("installed") or []),
        }

    def _save(self, state: dict) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        payload = json.dumps(state, ensure_ascii=True, sort_keys=True, indent=2)
        handle, temp_name = tempfile.mkstemp(prefix=".fake-", dir=str(self.state_dir))
        with os.fdopen(handle, "w", encoding="utf-8", newline="\n") as out:
            out.write(payload + "\n")
        os.replace(temp_name, self._state_path())

    def current(self) -> str | None:
        return self._load()["current"]

    def previous(self) -> str | None:
        return self._load()["previous"]

    # ---- 契约 -------------------------------------------------------------
    def _validate_release(self, release: dict) -> dict:
        if not isinstance(release, dict):
            raise FakeRuntimeError("release must be dict")
        if set(release) != RELEASE_KEYS:
            raise FakeRuntimeError("release keys mismatch")
        runtime_version = release["runtimeVersion"]
        distribution_version = release["distributionVersion"]
        _version_key(runtime_version)
        match = VERSION_RE.match(distribution_version)
        if match is None:
            # 接受 rc 形式 distributionVersion：X.Y.ZrcN
            dist_match = re.match(r"^(\d+)\.(\d+)\.(\d+)rc(\d+)$", distribution_version)
            if dist_match is None:
                raise FakeRuntimeError("distributionVersion invalid")
            dist = f"{dist_match.group(1)}.{dist_match.group(2)}.{dist_match.group(3)}-rc.{dist_match.group(4)}"
        else:
            major, minor, patch, rc = match.groups()
            dist = runtime_version if rc is None else f"{major}.{minor}.{patch}-rc.{rc}"
        if dist != runtime_version:
            raise FakeRuntimeError("distributionVersion mismatch")
        if release["platform"] != "linux" or release["arch"] != self.arch:
            raise FakeRuntimeError("platform/arch mismatch")
        if not isinstance(release["uri"], str) or not release["uri"].startswith(("https://", "http://")):
            raise FakeRuntimeError("uri invalid")
        if not isinstance(release["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", release["sha256"]):
            raise FakeRuntimeError("sha256 invalid")
        size = release["sizeBytes"]
        if isinstance(size, bool) or not isinstance(size, int) or not (0 < size <= 256 * 1024 * 1024):
            raise FakeRuntimeError("sizeBytes invalid")
        return dict(release)

    def stage(self, release: dict) -> str:
        validated = self._validate_release(release)
        version = validated["runtimeVersion"]
        state = self._load()
        current = state["current"]
        if current is not None and _version_key(version) <= _version_key(current):
            raise FakeRuntimeError(f"refuse non-upgrade install: {version} <= {current}")
        if version not in state["installed"]:
            state["installed"].append(version)
        self._save(state)
        return version

    def activate(self, version: str) -> str:
        _version_key(version)
        state = self._load()
        if version not in state["installed"] and state["current"] != version:
            raise FakeRuntimeError(f"not installed: {version}")
        if state["current"] == version:
            return version
        state["previous"] = state["current"]
        state["current"] = version
        self._save(state)
        return version

    def rollback(self) -> str:
        state = self._load()
        previous = state["previous"]
        if previous is None:
            raise FakeRuntimeError("no previous version to roll back to")
        if previous not in state["installed"]:
            raise FakeRuntimeError(f"previous not installed: {previous}")
        state["current"] = previous
        state["previous"] = None
        self._save(state)
        return previous

    def executable(self, version: str) -> Path:
        _version_key(version)
        state = self._load()
        if version not in state["installed"] and state["current"] != version:
            raise FakeRuntimeError(f"not installed: {version}")
        if not self.launcher.is_file():
            raise FakeRuntimeError("launcher missing")
        return self.launcher


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="mobile_interop_fake_runtime.py")
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--launcher", type=Path, required=True)
    args = parser.parse_args(argv)

    root = args.root.expanduser()
    runtime = FakeRuntime(root, args.state_dir, args.launcher)
    bridge = mobile_bridge.MobileBridge(root, runtime, port=args.port)

    def _stop(_signum, _frame):
        bridge.request_stop()

    for sig_name in ("SIGINT", "SIGTERM"):
        sig = getattr(signal, sig_name, None)
        if sig is not None:
            try:
                signal.signal(sig, _stop)
            except (OSError, ValueError):
                pass

    try:
        pairing_code = bridge.prepare()
    except Exception as exc:  # noqa: BLE001
        print(f"mobile_interop_bridge: setup failed: {exc}", file=sys.stderr, flush=True)
        return 1
    print(f"pairing code: {pairing_code}", flush=True)
    try:
        bridge.serve_forever()
    finally:
        bridge.stop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
