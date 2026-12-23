#!/usr/bin/env python3
"""移动端 bridge 跨进程互通测试沙箱/预检/运行脚本（仅测试辅助，不改产品）。

互通方案（与 apps/reader/test/integration/mobile_bridge_interop_test.dart 配套）：

1. 沙箱：在系统临时目录创建**独立私有目录** `legado-mobile-interop-*`
   （POSIX 下 chmod 0700），其中含：
   - `root/`：真实 `mobile_bridge.py` 的 `--root` 私有状态目录；
   - `runtime/`：fake runtime 状态（`fake_state.json`：current/previous/installed，
     版本状态可控；`runtime_events.jsonl`、`runtime.pid` 供断言无残留）；
   - `bin/`：fake dsh runtime stub（`mobile_interop_runtime_stub.py`）与其
     可执行启动器（Windows 用本机 .NET `csc.exe` 现场编译的小 exe；POSIX 用
     shebang 脚本），以及 `sandbox.json`（无密钥清单）。
2. 桥的启动方式：
   - 默认（跨进程互通）：`python mobile_interop_fake_runtime.py --root ... --port
     <空闲回环端口>`，加载**未修改的真实 mobile_bridge.py** 与真实
     `MobileBridge`，仅把 `MobileRuntime` 换为同契约的 `FakeRuntime`；配对码
     `LD1.<证书 DER sha256>.<token>` 由真实 bridge 生成，经 stdout 管道一次性
     交给测试进程（不写日志、不经进程参数传递、不写入沙箱文件）。
     真实 TLS 由 bridge 自己调用本机 openssl 生成自签证书，客户端以配对码内
     DER sha256 做 pin（不改系统信任链）。
   - 显式 opt-in `--official-handshake`：以用户环境真实脚本方式启动
     `python mobile_bridge.py --root <sandbox>/official-root`（默认 17636；若被
     占用则跳过），使用真实 `MobileRuntime`，仅做只读 TLS pin 握手 + 一次
     `status` 查询（不 stage/launch、不跑模型、不联网），用于验证官方 runtime
     路径的伴侣握手。
3. Dart 测试（默认 skip，仅 `LEGADO_MOBILE_INTEROP=1`）读取
   `LEGADO_MOBILE_INTEROP_SANDBOX`，用真实 `MobileBridgeClient` /
   `AndroidMobileRuntimeBackend` / `SdkAgentHost` 覆盖：配对前不发密钥 →
   配对 → locate 当前版本 → 经桥 launch fake runtime 并 initialize → close 后
   无残留 → stage（离线夹具，不调用联网的 check）→ activate → 重新
   locate/previous → rollback。默认测试不访问外网、不读用户数据/真实密钥。

沙箱归属：仅接受本脚本创建、带归属标记（`.interop-sandbox.json`）且
`sandbox.json` 清单路径全部落在系统临时目录内该沙箱中的目录；`--prepare`
创建的沙箱会保留（输出路径可配合 `--sandbox` 复用，之后用 `--cleanup` 删除）；
自动清理只删除本次调用自己创建的沙箱，手工 `--cleanup` 必须通过归属与清单校验。

用法（仓库根执行）：
  python3 scripts/dsh/mobile_interop_smoke.py --prepare
  python3 scripts/dsh/mobile_interop_smoke.py --preflight [--sandbox <sandbox>] [--keep]
  python3 scripts/dsh/mobile_interop_smoke.py --run-dart [--sandbox <sandbox>] [--keep]
  python3 scripts/dsh/mobile_interop_smoke.py --official-handshake [--sandbox <sandbox>] [--keep]
  python3 scripts/dsh/mobile_interop_smoke.py --cleanup <sandbox_root>

依赖的并行生产文件（缺失时 `--prepare` 仍可创建沙箱并在 `missing` 中列出）：
  scripts/dsh/mobile_bridge.py
  apps/reader/lib/services/agent_host/mobile_bridge_client.dart
  apps/reader/test/integration/mobile_bridge_interop_test.dart
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

PAIRING_CODE_RE = re.compile(r"LD1\.([0-9a-f]{64})\.([0-9a-f]{64})")
DEFAULT_PORT = 17636
STUB_VERSION = "0.0.0-interop"
SANDBOX_PREFIX = "legado-mobile-interop-"
SANDBOX_SCHEMA = 2
SANDBOX_MARKER_FILE = ".interop-sandbox.json"
SANDBOX_OWNER = "legado-mobile-interop-smoke"

HERE = Path(__file__).resolve().parent
REPO_ROOT = HERE.parent.parent
BRIDGE_PATH = HERE / "mobile_bridge.py"
FAKE_RUNTIME_PATH = HERE / "mobile_interop_fake_runtime.py"
STUB_SOURCE_PATH = HERE / "mobile_interop_runtime_stub.py"
DART_CLIENT_PATH = (
    REPO_ROOT
    / "apps"
    / "reader"
    / "lib"
    / "services"
    / "agent_host"
    / "mobile_bridge_client.dart"
)
DART_TEST_REL = "test/integration/mobile_bridge_interop_test.dart"

_WIN_CSC_CANDIDATES = [
    Path(r"C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
    Path(r"C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe"),
]

_LAUNCHER_CS = r"""
using System;
using System.Diagnostics;
using System.Text;

internal static class InteropLauncher {
    private static string Quote(string value) {
        if (value.Length > 0 && value.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) {
            return value;
        }
        var builder = new StringBuilder();
        builder.Append('"');
        int backslashes = 0;
        foreach (char ch in value) {
            if (ch == '\\') {
                backslashes++;
            } else if (ch == '"') {
                builder.Append('\\', backslashes * 2 + 1);
                builder.Append('"');
                backslashes = 0;
            } else {
                if (backslashes > 0) {
                    builder.Append('\\', backslashes);
                    backslashes = 0;
                }
                builder.Append(ch);
            }
        }
        if (backslashes > 0) {
            builder.Append('\\', backslashes * 2);
        }
        builder.Append('"');
        return builder.ToString();
    }

    private static int Main(string[] args) {
        // ProcessStartInfo(fileName, arguments) 会自动把 fileName 加在命令行最前，
        // 因此 arguments 不能再重复 python 路径，否则 python 会把自身当脚本执行。
        var arguments = new StringBuilder();
        arguments.Append(Quote(__STUB__));
        arguments.Append(" --state-dir ").Append(Quote(__STATE__));
        foreach (string arg in args) {
            arguments.Append(' ').Append(Quote(arg));
        }
        var startInfo = new ProcessStartInfo(__PYTHON__, arguments.ToString());
        startInfo.UseShellExecute = false;
        startInfo.CreateNoWindow = false;
        using (var process = Process.Start(startInfo)) {
            if (process == null) {
                return 127;
            }
            process.WaitForExit();
            return process.ExitCode;
        }
    }
}
"""


def _csharp_string(value: str) -> str:
    return '@"' + value.replace('"', '""') + '"'


def _open_ssl_candidates() -> list[Path]:
    found = shutil.which("openssl")
    candidates: list[Path] = [Path(found)] if found else []
    candidates += [
        Path(r"C:\Program Files\Git\usr\bin\openssl.exe"),
        Path(r"C:\Program Files\Git\mingw64\bin\openssl.exe"),
        Path("/usr/bin/openssl"),
        Path("/usr/local/bin/openssl"),
    ]
    return candidates


def locate_openssl() -> Path | None:
    for candidate in _open_ssl_candidates():
        if candidate.is_file():
            return candidate
    return None


def locate_python() -> str:
    override = os.environ.get("LEGADO_MOBILE_INTEROP_PYTHON", "").strip()
    if override:
        return override
    return sys.executable or shutil.which("python3") or "python3"


def locate_csc() -> Path | None:
    override = os.environ.get("LEGADO_MOBILE_INTEROP_CSC", "").strip()
    if override and Path(override).is_file():
        return Path(override)
    for candidate in _WIN_CSC_CANDIDATES:
        if candidate.is_file():
            return candidate
    found = shutil.which("csc")
    return Path(found) if found else None


def missing_production_files() -> list[str]:
    missing: list[str] = []
    if not BRIDGE_PATH.is_file():
        missing.append(str(BRIDGE_PATH.relative_to(REPO_ROOT)))
    if not DART_CLIENT_PATH.is_file():
        missing.append(str(DART_CLIENT_PATH.relative_to(REPO_ROOT)))
    if not (REPO_ROOT / "apps" / "reader" / DART_TEST_REL).is_file():
        missing.append(str((Path("apps") / "reader" / DART_TEST_REL).as_posix()))
    return missing


def pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def port_is_free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        try:
            sock.bind(("127.0.0.1", port))
        except OSError:
            return False
        return True


def build_runtime_launcher(
    sandbox: Path, python: str, stub: Path, state_dir: Path, openssl_dir: str
) -> Path:
    """生成 fake dsh 可执行启动器：Windows 为 csc 编译的小 exe，POSIX 为 shebang 脚本。"""
    bin_dir = sandbox / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)
    if os.name == "nt":
        csc = locate_csc()
        if csc is None:
            raise RuntimeError(
                "未找到本机 .NET csc.exe（或 LEGADO_MOBILE_INTEROP_CSC）；"
                "Windows 需要它编译 fake runtime 启动器"
            )
        source = (
            _LAUNCHER_CS.replace("__PYTHON__", _csharp_string(python))
            .replace("__STUB__", _csharp_string(str(stub)))
            .replace("__STATE__", _csharp_string(str(state_dir)))
        )
        source_path = bin_dir / "dsh_launcher.cs"
        source_path.write_text(source, encoding="utf-8")
        exe_path = bin_dir / "dsh_launcher.exe"
        completed = subprocess.run(
            [
                str(csc),
                "/nologo",
                "/target:exe",
                "/optimize+",
                "/out:" + str(exe_path),
                str(source_path),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            check=False,
        )
        if completed.returncode != 0 or not exe_path.is_file():
            raise RuntimeError(
                "csc 编译 fake runtime 启动器失败: "
                + completed.stdout.decode("utf-8", errors="replace").strip()
            )
        return exe_path
    launcher = bin_dir / "dsh_launcher.sh"
    quoted_python = "'" + python.replace("'", "'\"'\"'") + "'"
    quoted_stub = "'" + str(stub).replace("'", "'\"'\"'") + "'"
    quoted_state = "'" + str(state_dir).replace("'", "'\"'\"'") + "'"
    launcher.write_text(
        "#!/bin/sh\n"
        f"exec {quoted_python} {quoted_stub} --state-dir {quoted_state} \"$@\"\n",
        encoding="utf-8",
        newline="\n",
    )
    try:
        launcher.chmod(0o755)
    except OSError:
        pass
    return launcher


def create_sandbox() -> Path:
    sandbox = Path(tempfile.mkdtemp(prefix=SANDBOX_PREFIX)).resolve()
    try:
        os.chmod(sandbox, 0o700)
    except OSError:
        pass
    try:
        (sandbox / SANDBOX_MARKER_FILE).write_text(
            json.dumps({"owner": SANDBOX_OWNER, "sandbox": str(sandbox)}, ensure_ascii=True) + "\n",
            encoding="utf-8",
        )
        root = sandbox / "root"
        state = sandbox / "runtime"
        for directory in (root, state, sandbox / "home", sandbox / "tmp"):
            directory.mkdir(parents=True, exist_ok=True)
        openssl = locate_openssl()
        if openssl is None:
            raise RuntimeError(
                "未找到本机 openssl（PATH 或 Git usr/bin）；真实 bridge 生成 TLS 需要本机 openssl"
            )
        python = locate_python()
        stub = sandbox / "bin" / "dsh_stub.py"
        stub.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(STUB_SOURCE_PATH, stub)
        launcher = build_runtime_launcher(sandbox, python, stub, state, str(openssl.parent))
        port = pick_free_port()
        manifest = {
            "schema": SANDBOX_SCHEMA,
            "marker": SANDBOX_OWNER,
            "sandbox": str(sandbox),
            "root": str(root),
            "runtimeStateDir": str(state),
            "port": port,
            "bridge": str(BRIDGE_PATH),
            "bridgeRunner": str(FAKE_RUNTIME_PATH),
            "python": python,
            "openssl": str(openssl),
            "opensslDir": str(openssl.parent),
            "stub": str(stub),
            "launcher": str(launcher),
            "stubVersion": STUB_VERSION,
        }
        (sandbox / "sandbox.json").write_text(
            json.dumps(manifest, indent=2, ensure_ascii=True) + "\n", encoding="utf-8"
        )
        return sandbox
    except Exception:
        shutil.rmtree(sandbox, ignore_errors=True)
        raise


def _is_within(path: Path, parent: Path) -> bool:
    try:
        path.resolve().relative_to(parent.resolve())
        return True
    except ValueError:
        return False


def validate_sandbox(path: str | Path) -> tuple[Path, dict]:
    """仅接受本脚本创建、带归属标记且清单路径全部落在沙箱内的独占临时沙箱。"""
    raw = Path(path)
    if raw.is_symlink():
        raise RuntimeError("拒绝：沙箱路径是符号链接")
    resolved = raw.resolve()
    temp_root = Path(tempfile.gettempdir()).resolve()
    if resolved == temp_root or temp_root not in resolved.parents:
        raise RuntimeError("拒绝：沙箱不在系统临时目录内")
    if not resolved.name.startswith(SANDBOX_PREFIX) or not resolved.is_dir():
        raise RuntimeError("拒绝：不是互通临时沙箱目录")
    marker_path = resolved / SANDBOX_MARKER_FILE
    manifest_path = resolved / "sandbox.json"
    if marker_path.is_symlink() or manifest_path.is_symlink():
        raise RuntimeError("拒绝：沙箱标记或清单不能是符号链接")
    if not marker_path.is_file() or not manifest_path.is_file():
        raise RuntimeError("拒绝：目录缺少互通沙箱标记或清单（不是本脚本创建的沙箱）")
    try:
        marker = json.loads(marker_path.read_text(encoding="utf-8"))
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise RuntimeError("拒绝：沙箱标记或清单不可读") from exc
    if (
        not isinstance(marker, dict)
        or marker.get("owner") != SANDBOX_OWNER
        or marker.get("sandbox") != str(resolved)
    ):
        raise RuntimeError("拒绝：沙箱归属标记与目录不匹配")
    if (
        not isinstance(manifest, dict)
        or manifest.get("schema") != SANDBOX_SCHEMA
        or manifest.get("marker") != SANDBOX_OWNER
        or manifest.get("sandbox") != str(resolved)
    ):
        raise RuntimeError("拒绝：沙箱清单归属标记无效")
    for key in ("root", "runtimeStateDir"):
        value = manifest.get(key)
        if not isinstance(value, str) or not Path(value).is_absolute() or Path(value).is_symlink():
            raise RuntimeError(f"拒绝：清单 {key} 路径非法")
        expected = resolved / ("root" if key == "root" else "runtime")
        if Path(value).resolve() != expected or not expected.is_dir():
            raise RuntimeError(f"拒绝：清单 {key} 不在所属沙箱内")
    for key in ("stub", "launcher"):
        value = manifest.get(key)
        if not isinstance(value, str) or not Path(value).is_absolute() or Path(value).is_symlink():
            raise RuntimeError(f"拒绝：清单 {key} 路径非法")
        if not _is_within(Path(value), resolved):
            raise RuntimeError(f"拒绝：清单 {key} 不在所属沙箱内")
    bridge = manifest.get("bridge")
    runner = manifest.get("bridgeRunner")
    if (
        not isinstance(bridge, str)
        or not isinstance(runner, str)
        or Path(bridge).is_symlink()
        or Path(runner).is_symlink()
        or Path(bridge).resolve() != BRIDGE_PATH.resolve()
        or Path(runner).resolve() != FAKE_RUNTIME_PATH.resolve()
        or not _is_within(Path(runner), HERE)
    ):
        raise RuntimeError("拒绝：清单指定的 bridge/runner 不是本仓库互通脚本")
    return resolved, manifest


def bridge_command(manifest: dict) -> list[str]:
    return [
        manifest["python"],
        manifest["bridgeRunner"],
        "--root",
        manifest["root"],
        "--state-dir",
        manifest["runtimeStateDir"],
        "--port",
        str(manifest["port"]),
        "--launcher",
        manifest["launcher"],
    ]


def minimal_environment(sandbox: Path, python: str, openssl_dir: str) -> dict[str, str]:
    """所需最小环境：不继承宿主凭据/API key/代理变量，HOME 与临时目录隔离进沙箱。"""
    home = sandbox / "home"
    tmp = sandbox / "tmp"
    home.mkdir(parents=True, exist_ok=True)
    tmp.mkdir(parents=True, exist_ok=True)
    path_parts = [openssl_dir, str(Path(python).parent)]
    system_root = os.environ.get("SYSTEMROOT")
    if os.name == "nt" and system_root:
        path_parts.append(str(Path(system_root) / "System32"))
    env = {
        "PATH": os.pathsep.join(path_parts),
        "HOME": str(home),
        "USERPROFILE": str(home),
        "TMP": str(tmp),
        "TEMP": str(tmp),
        "TMPDIR": str(tmp),
        "PYTHONUNBUFFERED": "1",
        "PYTHONIOENCODING": "utf-8",
        "PYTHONDONTWRITEBYTECODE": "1",
        "NO_PROXY": "127.0.0.1,localhost",
        "no_proxy": "127.0.0.1,localhost",
    }
    if os.name == "nt":
        for key in ("SYSTEMROOT", "WINDIR", "COMSPEC", "PATHEXT"):
            value = os.environ.get(key)
            if value:
                env[key] = value
    return env


def bridge_environment(manifest: dict) -> dict[str, str]:
    return minimal_environment(
        Path(manifest["sandbox"]), manifest["python"], manifest["opensslDir"]
    )


def redact_pairing_code(text: str) -> str:
    return PAIRING_CODE_RE.sub(lambda m: f"LD1.{m.group(1)}.<redacted>", text)


class BridgeProcess:
    def __init__(self, manifest: dict) -> None:
        self.manifest = manifest
        self.lines: list[str] = []
        self._code: str | None = None
        self._lock = threading.Lock()
        self._proc = subprocess.Popen(
            bridge_command(manifest),
            cwd=str(HERE),
            env=bridge_environment(manifest),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        self._reader = threading.Thread(target=self._pump, daemon=True)
        self._reader.start()

    def _pump(self) -> None:
        assert self._proc.stdout is not None
        for raw in self._proc.stdout:
            line = raw.decode("utf-8", errors="replace").rstrip("\r\n")
            match = PAIRING_CODE_RE.search(line)
            with self._lock:
                if match and self._code is None:
                    self._code = match.group(0)
                # 日志只保留脱敏行，避免失败路径回显配对码/token。
                self.lines.append(redact_pairing_code(line))

    @property
    def pairing_code(self) -> str | None:
        with self._lock:
            return self._code

    def snapshot(self) -> list[str]:
        with self._lock:
            return list(self.lines)

    def poll(self) -> int | None:
        return self._proc.poll()

    def terminate(self) -> None:
        if self._proc.poll() is not None:
            return
        self._proc.terminate()
        try:
            self._proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                subprocess.run(
                    ["taskkill", "/PID", str(self._proc.pid), "/T", "/F"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
            else:
                self._proc.kill()
            try:
                self._proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass


def mask_code(code: str) -> str:
    return "LD1." + code.split(".")[1] + ".<redacted>"


def discover_pairing_code(marker: str, bridge: BridgeProcess, timeout: float = 25.0) -> str:
    deadline = time.time() + timeout
    while time.time() < deadline:
        code = bridge.pairing_code
        if code:
            return code
        if bridge.poll() is not None:
            tail = " | ".join(bridge.snapshot()[-8:])
            raise RuntimeError(f"{marker} 提前退出（code={bridge.poll()}）: {tail}")
        time.sleep(0.1)
    tail = " | ".join(bridge.snapshot()[-8:])
    raise RuntimeError(f"等待 {marker} 配对码超时: {tail}")


def wait_port(port: int, bridge: BridgeProcess, marker: str, timeout: float = 20.0) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if bridge.poll() is not None:
            tail = " | ".join(bridge.snapshot()[-8:])
            raise RuntimeError(f"{marker} 提前退出（code={bridge.poll()}）: {tail}")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.3)
            try:
                sock.connect(("127.0.0.1", port))
                return
            except OSError:
                pass
        time.sleep(0.1)
    raise RuntimeError(f"等待 {marker} 监听 127.0.0.1:{port} 超时")


def _pinned_tls_socket(port: int, fingerprint: str, timeout: float = 8.0) -> tuple[ssl.SSLSocket, dict]:
    """不经系统 CA 信任链、仅以配对码内 DER sha256 pin 校验的 TLS 握手。"""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    raw = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    try:
        tls = context.wrap_socket(raw, server_hostname="127.0.0.1")
    except Exception:
        raw.close()
        raise
    der = tls.getpeercert(binary_form=True) or b""
    observed = hashlib.sha256(der).hexdigest()
    if observed != fingerprint:
        tls.close()
        raise RuntimeError(
            f"TLS 证书 DER sha256 与配对码指纹不一致: expected={fingerprint} observed={observed}"
        )
    return tls, {"tlsVersion": tls.version(), "certSha256": observed}


def tls_pin_probe(port: int, code: str) -> dict:
    _, fingerprint, token = code.split(".")
    tls, info = _pinned_tls_socket(port, fingerprint)
    try:
        # 只读 status：验证配对码/token 与真实鉴权，不触发任何下载或进程启动。
        request = json.dumps({"v": 1, "token": token, "op": "status"}).encode("utf-8") + b"\n"
        tls.sendall(request)
        buffer = b""
        while b"\n" not in buffer:
            chunk = tls.recv(65536)
            if not chunk:
                break
            buffer += chunk
        line = buffer.split(b"\n", 1)[0]
        response = json.loads(line.decode("utf-8"))
    finally:
        try:
            tls.close()
        except OSError:
            pass
    if response.get("ok") is not True:
        raise RuntimeError(f"status 被拒绝: {response.get('error')!r}")
    info.update(
        {
            "arch": response.get("arch"),
            "current": response.get("current"),
            "previous": response.get("previous"),
        }
    )
    return info


def preflight(manifest: dict) -> dict:
    bridge = BridgeProcess(manifest)
    try:
        code = discover_pairing_code("bridge", bridge)
        wait_port(manifest["port"], bridge, "bridge")
        info = tls_pin_probe(manifest["port"], code)
        info.update(
            {
                "pairingCodeMasked": mask_code(code),
                "port": manifest["port"],
                "bridgeAlive": bridge.poll() is None,
                "mode": "fake-runtime-injected-real-bridge",
            }
        )
        return info
    finally:
        bridge.terminate()


# ---------------------------------------------------------------------------
# 显式 opt-in：官方 runtime 真实脚本只读握手（不跑模型、不联网下载）
# ---------------------------------------------------------------------------

def official_handshake(sandbox: Path, openssl: Path, python: str) -> dict:
    if not port_is_free(DEFAULT_PORT):
        return {
            "ran": False,
            "skipped": f"127.0.0.1:{DEFAULT_PORT} 已被占用，避免影响其它应用/测试，未运行官方握手",
        }
    root = sandbox / "official-root"
    root.mkdir(parents=True, exist_ok=True)
    env = minimal_environment(sandbox, python, str(openssl.parent))
    proc = subprocess.Popen(
        [python, str(BRIDGE_PATH), "--root", str(root)],
        cwd=str(HERE),
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    try:
        token_path = root / "token"
        cert_path = root / "tls" / "cert.pem"
        deadline = time.time() + 25.0
        code = None
        while time.time() < deadline:
            if proc.poll() is not None:
                output = proc.stdout.read().decode("utf-8", errors="replace") if proc.stdout else ""
                safe = redact_pairing_code(output)
                raise RuntimeError(f"官方 bridge 脚本提前退出（code={proc.poll()}）: {safe[-400:]}")
            if token_path.is_file() and cert_path.is_file():
                token = token_path.read_text(encoding="ascii").strip()
                der = subprocess.run(
                    [str(openssl), "x509", "-in", str(cert_path), "-outform", "DER"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    check=False,
                )
                if der.returncode == 0 and der.stdout:
                    pin = hashlib.sha256(der.stdout).hexdigest()
                    if re.fullmatch(r"[0-9a-f]{64}", token):
                        code = f"LD1.{pin}.{token}"
                        break
            time.sleep(0.15)
        if code is None:
            raise RuntimeError("未在超时内得到官方 bridge 的配对码材料（token/cert）")
        port = DEFAULT_PORT
        deadline = time.time() + 20.0
        while time.time() < deadline:
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.3):
                    break
            except OSError:
                time.sleep(0.1)
        else:
            raise RuntimeError(f"官方 bridge 未在 127.0.0.1:{port} 监听")
        info = tls_pin_probe(port, code)
        info.update(
            {
                "ran": True,
                "mode": "official-script-readonly",
                "pairingCodeMasked": mask_code(code),
                "port": port,
                "pairingCodeSource": "root/token + root/tls/cert.pem (bridge 非交互时不打印配对码)",
            }
        )
        return info
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                if os.name == "nt":
                    subprocess.run(
                        ["taskkill", "/PID", str(proc.pid), "/T", "/F"],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        check=False,
                    )
                else:
                    proc.kill()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
        if proc.stdout is not None:
            proc.stdout.close()


def cleanup_sandbox(sandbox: Path) -> None:
    resolved, _manifest = validate_sandbox(sandbox)
    shutil.rmtree(resolved)


def locate_flutter() -> str:
    override = os.environ.get("FLUTTER_BIN", "").strip()
    if override:
        return override
    if os.name == "nt":
        candidate = Path.home() / "sdk" / "flutter-3.50.1" / "bin" / "flutter.bat"
        if candidate.is_file():
            return str(candidate)
    return shutil.which("flutter") or "flutter"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="移动端 bridge 跨进程互通沙箱/预检/运行")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--prepare", action="store_true", help="仅创建沙箱并输出路径/缺失项")
    group.add_argument("--preflight", action="store_true", help="真实 bridge + fake runtime 做 TLS pin/status 预检")
    group.add_argument("--run-dart", action="store_true", help="创建沙箱并显式开启 Dart 互通测试")
    group.add_argument(
        "--official-handshake",
        action="store_true",
        help="显式 opt-in：以真实脚本启动官方 bridge 做只读握手（不跑模型）",
    )
    group.add_argument("--cleanup", metavar="SANDBOX", help="清理指定互通沙箱")
    parser.add_argument("--keep", action="store_true", help="结束后保留沙箱（默认清理）")
    parser.add_argument("--sandbox", metavar="SANDBOX", help="复用已创建的沙箱")
    args = parser.parse_args(argv)

    if args.cleanup:
        try:
            cleanup_sandbox(Path(args.cleanup))
        except RuntimeError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        print("sandbox cleaned")
        return 0

    missing = missing_production_files()
    if missing and args.run_dart:
        raise SystemExit("缺少并行生产文件，暂不能运行 Dart 互通测试: " + ", ".join(missing))

    created: Path | None = None
    try:
        if args.sandbox:
            sandbox, manifest = validate_sandbox(Path(args.sandbox))
        else:
            sandbox = create_sandbox()
            created = sandbox
            sandbox, manifest = validate_sandbox(sandbox)
    except RuntimeError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    try:
        if args.prepare:
            print(
                json.dumps(
                    {"sandbox": str(sandbox), "manifest": str(sandbox / "sandbox.json"), "missing": missing},
                    ensure_ascii=True,
                    indent=2,
                )
            )
            return 0
        if args.preflight:
            report = preflight(manifest)
            print(json.dumps(report, ensure_ascii=True, indent=2))
            return 0
        if args.official_handshake:
            report = official_handshake(sandbox, Path(manifest["openssl"]), manifest["python"])
            print(json.dumps(report, ensure_ascii=True, indent=2))
            return 0
        flutter = locate_flutter()
        env = dict(os.environ)
        env["LEGADO_MOBILE_INTEROP"] = "1"
        env["LEGADO_MOBILE_INTEROP_SANDBOX"] = str(sandbox / "sandbox.json")
        env["PATH"] = manifest["opensslDir"] + os.pathsep + env.get("PATH", "")
        completed = subprocess.run(
            [flutter, "test", DART_TEST_REL],
            cwd=str(REPO_ROOT / "apps" / "reader"),
            env=env,
            check=False,
        )
        return completed.returncode
    finally:
        # 只自动清理本次调用自己创建的沙箱；--prepare 保留路径供后续 --sandbox 复用。
        if created is not None and not args.keep and not args.prepare:
            cleanup_sandbox(created)


if __name__ == "__main__":
    raise SystemExit(main())
