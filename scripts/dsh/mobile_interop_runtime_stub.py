#!/usr/bin/env python3
"""互通测试用可控 fake dsh runtime（仅测试夹具，不是产品 runtime）。

由 SdkAgentHost 通过 mobile_bridge 启动，实现测试所需的最小 NDJSON JSON-RPC：
- `initialize` -> `{"result": {"serverInfo": {"name": ..., "version": ...}}}`
- `shutdown`  -> `{"result": {}}` 后退出 0
- 其它请求   -> `{"result": {}}`（不回显 params，避免任何密钥进入输出/日志）

版本状态可控：每次 `initialize` 时按以下优先级读取版本：
1. `<state_dir>/stub_version.txt`（若存在，strip 后非空）
2. 环境变量 `LEGADO_MOBILE_INTEROP_STUB_VERSION`
3. 默认 `0.0.0-interop`

状态/残留观测（仅当设置环境变量 `LEGADO_MOBILE_INTEROP_STATE_DIR`）：
- 追加 `<state>/runtime_events.jsonl`：started / request(method) / stopped 事件（不含参数）。
- `<state>/runtime.pid` 保存当前进程 pid，优雅退出时删除；测试以此断言 close 后
  没有残留 runtime 进程（未收到 shutdown/EOF 的泄漏进程不会删除/记录 stopped）。

用法：兼容任意额外参数（SdkAgentHost 会传 `--profile sdk --patch <file>`，忽略即可）。
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

import time


def _state_dir() -> Path | None:
    argv = sys.argv[1:]
    for index, item in enumerate(argv):
        if item == "--state-dir" and index + 1 < len(argv):
            value = argv[index + 1].strip()
            if value:
                return Path(value)
        if item.startswith("--state-dir="):
            value = item.split("=", 1)[1].strip()
            if value:
                return Path(value)
    raw = os.environ.get("LEGADO_MOBILE_INTEROP_STATE_DIR", "").strip()
    return Path(raw) if raw else None


def _append_event(state: Path | None, event: dict) -> None:
    if state is None:
        return
    try:
        state.mkdir(parents=True, exist_ok=True)
        line = json.dumps(event, ensure_ascii=True)
        with (state / "runtime_events.jsonl").open("a", encoding="utf-8") as handle:
            handle.write(line + "\n")
            handle.flush()
    except OSError:
        pass


def _current_version(state: Path | None) -> str:
    if state is not None:
        try:
            text = (state / "stub_version.txt").read_text(encoding="utf-8").strip()
            if text:
                return text
        except OSError:
            pass
    env_version = os.environ.get("LEGADO_MOBILE_INTEROP_STUB_VERSION", "").strip()
    if env_version:
        return env_version
    return "0.0.0-interop"


def _write_reply(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=True) + "\n")
    sys.stdout.flush()


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
        sys.stdin.reconfigure(encoding="utf-8")
    except (AttributeError, ValueError):
        pass

    state = _state_dir()
    pid = os.getpid()
    pid_file = None
    if state is not None:
        try:
            state.mkdir(parents=True, exist_ok=True)
            pid_file = state / "runtime.pid"
            pid_file.write_text(str(pid), encoding="utf-8")
        except OSError:
            pid_file = None
        _append_event(state, {"event": "started", "pid": pid, "at": round(time.time(), 3)})

    argv = sys.argv[1:]
    _append_event(
        state,
        {
            "event": "args",
            "pid": pid,
            "profileArg": "--profile" in argv,
            "patchArg": "--patch" in argv,
        },
    )

    exit_code = 0
    try:
        for raw in sys.stdin:
            line = raw.strip()
            if not line:
                continue
            try:
                message = json.loads(line)
            except ValueError:
                _append_event(state, {"event": "invalid_json", "pid": pid})
                continue
            if not isinstance(message, dict):
                continue
            method = message.get("method")
            raw_id = message.get("id")
            if not isinstance(method, str):
                # 响应或通知：测试 stub 不发起请求，忽略。
                continue
            _append_event(state, {"event": "request", "pid": pid, "method": method})
            if raw_id is None:
                # 通知无需响应。
                continue
            if method == "initialize":
                version = _current_version(state)
                _write_reply(
                    {
                        "jsonrpc": "2.0",
                        "id": raw_id,
                        "result": {
                            "serverInfo": {
                                "name": "legado-mobile-interop-stub",
                                "version": version,
                            }
                        },
                    }
                )
                continue
            if method == "shutdown":
                _write_reply({"jsonrpc": "2.0", "id": raw_id, "result": {}})
                break
            _write_reply({"jsonrpc": "2.0", "id": raw_id, "result": {}})
    except KeyboardInterrupt:
        exit_code = 130
    finally:
        if pid_file is not None:
            try:
                pid_file.unlink()
            except OSError:
                pass
        _append_event(
            state,
            {"event": "stopped", "pid": pid, "exitCode": exit_code, "at": round(time.time(), 3)},
        )
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
