#!/usr/bin/env python3
"""Offline tests for ``mobile_bridge.py``.

Run either way::

    python3 scripts/dsh/test_mobile_bridge.py -v
    python3 -m unittest scripts/dsh/test_mobile_bridge.py -v

Every test uses a fresh temp root, a fake ``MobileRuntime`` and a fake child
executable that echoes NDJSON; nothing reads local secrets or contacts a
network host. The system ``openssl`` CLI is required (same as the bridge).

On Windows the tests prepend a known Git-for-Windows ``openssl`` directory to
``PATH`` when ``openssl`` is not already resolvable.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import signal
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))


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


def _import_bridge():
    """Import ``mobile_bridge`` without depending on the parallel runtime file."""
    stub = types.ModuleType("mobile_runtime")

    class _StubMobileRuntime:  # pragma: no cover - tests inject FakeRuntime
        def __init__(self, root):
            self.root = Path(root)

        @property
        def arch(self):
            return "x64"

    stub.MobileRuntime = _StubMobileRuntime
    previous = sys.modules.get("mobile_runtime")
    sys.modules["mobile_runtime"] = stub
    try:
        import mobile_bridge  # type: ignore
        return mobile_bridge
    finally:
        if previous is not None:
            sys.modules["mobile_runtime"] = previous
        else:
            sys.modules.pop("mobile_runtime", None)


mb = _import_bridge()


# --------------------------------------------------------------------- helpers


def _wait_until(predicate, *, timeout=10.0, interval=0.02) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(interval)
    return bool(predicate())


def _pid_alive(pid: int) -> bool:
    if os.name == "posix":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
        return True
    import ctypes
    from ctypes import wintypes

    process_query_limited_information = 0x1000
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    handle = kernel32.OpenProcess(process_query_limited_information, False, pid)
    if not handle:
        return False
    try:
        code = wintypes.DWORD()
        if not kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return False
        return code.value == 259  # STILL_ACTIVE
    finally:
        kernel32.CloseHandle(handle)


def _release(runtime_version="0.3.0-rc.2", **overrides):
    rel = {
        "runtimeVersion": runtime_version,
        "distributionVersion": runtime_version + "-1",
        "platform": "linux",
        "arch": "x64",
        "uri": "https://example.invalid/runtime.tar.gz",
        "sizeBytes": 12345678,
        "sha256": "a" * 64,
    }
    rel.update(overrides)
    return rel


FAKE_CHILD_TEMPLATE = '''\
import json
import os
import stat
import subprocess
import sys
import time

OBSERVE = __OBSERVE__
IGNORE_STDIN = __IGNORE_STDIN__


def record(obj):
    with open(OBSERVE, "a", encoding="utf-8") as fh:
        fh.write(json.dumps(obj, ensure_ascii=False) + "\\n")


def emit(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\\n")
    sys.stdout.flush()


args = sys.argv[1:]
patch_path = None
if "--patch" in args:
    index = args.index("--patch")
    if index + 1 < len(args):
        patch_path = args[index + 1]
patch_text = None
patch_mode = None
if patch_path and os.path.isfile(patch_path):
    with open(patch_path, "r", encoding="utf-8") as fh:
        patch_text = fh.read()
    patch_mode = oct(stat.S_IMODE(os.stat(patch_path).st_mode))

record(
    {
        "event": "start",
        "pid": os.getpid(),
        "argv": sys.argv,
        "cwd": os.getcwd(),
        "env": dict(os.environ),
        "patchPath": patch_path,
        "patchText": patch_text,
        "patchMode": patch_mode,
    }
)

if IGNORE_STDIN:
    # Simulates a runtime that never reads stdin: the bridge's stdin pipe
    # fills up and any blocking writer must still be bounded and cleanable.
    record({"event": "ignoring-stdin", "pid": os.getpid()})
    while True:
        time.sleep(0.5)

for raw in sys.stdin.buffer:
    if not raw.strip():
        continue
    try:
        msg = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        continue
    if not isinstance(msg, dict):
        continue
    method = msg.get("method")
    if method == "exit":
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"bye": True}})
        record({"event": "exit"})
        break
    if method == "finish":
        count = int((msg.get("params") or {}).get("n", 0))
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"done": True, "pad": "z" * count}})
        record({"event": "finish"})
        break
    if method == "initialize":
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"received": msg.get("params")}})
    elif method == "echo":
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"echo": msg.get("params")}})
    elif method == "spawn":
        # Start a same-process-group helper that can outlive this process.
        # By default it inherits stdio (holding the bridge stdout pipe open);
        # "detached": true sends its stdio to DEVNULL instead.  "ignoreTerm":
        # true makes it ignore SIGTERM so only SIGKILL removes it.
        params = msg.get("params") or {}
        helper_code = (
            "import signal, sys, time\\n"
            "if len(sys.argv) > 1 and sys.argv[1] == 'ignore_term':\\n"
            "    signal.signal(signal.SIGTERM, signal.SIG_IGN)\\n"
            "time.sleep(600)\\n"
        )
        helper_args = [sys.executable, "-c", helper_code]
        if params.get("ignoreTerm"):
            helper_args.append("ignore_term")
        if params.get("detached"):
            helper = subprocess.Popen(
                helper_args,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        else:
            helper = subprocess.Popen(helper_args)
        record(
            {
                "event": "grandchild",
                "pid": helper.pid,
                "ignoreTerm": bool(params.get("ignoreTerm")),
                "detached": bool(params.get("detached")),
            }
        )
        emit(
            {
                "jsonrpc": "2.0",
                "id": msg.get("id"),
                "result": {"grandchild": helper.pid},
            }
        )
    elif method == "echo_raw":
        sys.stdout.buffer.write(raw)
        sys.stdout.buffer.flush()
    elif method == "stderr":
        sys.stderr.write("noise from fake child\\n")
        sys.stderr.flush()
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"stderr": "sent"}})
    elif method == "big":
        count = int((msg.get("params") or {}).get("n", 0))
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"payload": "x" * count}})
    else:
        emit({"jsonrpc": "2.0", "id": msg.get("id"), "result": {"unknown": method}})

record({"event": "end"})
'''


def _write_fake_runtime(
    directory: Path, observe_path: Path, name: str, *, ignore_stdin: bool = False
) -> Path:
    script = Path(directory) / f"{name}.py"
    text = FAKE_CHILD_TEMPLATE.replace("__OBSERVE__", repr(str(observe_path)))
    text = text.replace("__IGNORE_STDIN__", "True" if ignore_stdin else "False")
    script.write_text(text, encoding="utf-8", newline="\n")
    if os.name == "nt":
        wrapper = Path(directory) / f"{name}.cmd"
        wrapper.write_text(
            f'@echo off\r\n"{sys.executable}" "{script}" %*\r\n',
            encoding="ascii",
        )
        return wrapper
    wrapper = Path(directory) / name
    wrapper.write_text(
        f'#!/bin/sh\nexec "{sys.executable}" "{script}" "$@"\n',
        encoding="utf-8",
        newline="\n",
    )
    wrapper.chmod(0o755)
    return wrapper


def _read_observe(path: Path):
    events = []
    try:
        with open(path, "r", encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    events.append(json.loads(line))
                except ValueError:
                    pass  # a partially written trailing line; retried next poll
    except OSError:
        pass
    return events


def _wait_observe(path: Path, predicate, *, timeout=10.0):
    found = []

    def check():
        for event in _read_observe(path):
            if predicate(event):
                found.append(event)
                return True
        return False

    if not _wait_until(check, timeout=timeout):
        raise AssertionError(
            f"expected observe event not seen within {timeout}s; "
            f"events={_read_observe(path)!r}"
        )
    return found[0]


class FakeRuntime:
    """In-memory MobileRuntime double; records calls and overlap."""

    def __init__(self, arch="x64", executables=None):
        self.arch = arch
        self._current = None
        self._previous = None
        self._executables = dict(executables or {})
        self.calls = []
        self.fail_ops = set()
        self.in_flight = 0
        self.max_in_flight = 0

    def current(self):
        return self._current

    def previous(self):
        return self._previous

    def _enter(self):
        self.in_flight += 1
        if self.in_flight > self.max_in_flight:
            self.max_in_flight = self.in_flight
        time.sleep(0.01)

    def _leave(self):
        self.in_flight -= 1

    def stage(self, release):
        self.calls.append(("stage", dict(release)))
        if "stage" in self.fail_ops:
            raise RuntimeError("stage boom")
        self._enter()
        try:
            return release["runtimeVersion"]
        finally:
            self._leave()

    def activate(self, version):
        self.calls.append(("activate", version))
        if "activate" in self.fail_ops:
            raise RuntimeError("activate boom")
        self._enter()
        try:
            self._previous, self._current = self._current, version
            return version
        finally:
            self._leave()

    def rollback(self):
        self.calls.append(("rollback",))
        if "rollback" in self.fail_ops:
            raise RuntimeError("rollback boom")
        self._enter()
        try:
            if self._previous is None:
                raise RuntimeError("nothing to roll back to")
            self._previous, self._current = self._current, self._previous
            return self._current
        finally:
            self._leave()

    def executable(self, version):
        if version not in self._executables:
            raise KeyError(version)
        return self._executables[version]


class Client:
    """TLS NDJSON client with manual certificate-pin verification."""

    def __init__(self, port: int, cafile: Path, *, timeout: float = 10.0, pin=None):
        raw = socket.create_connection(("127.0.0.1", port), timeout=timeout)
        ctx = ssl.create_default_context(cafile=str(cafile))
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        self.timeout = timeout
        try:
            self.sock = ctx.wrap_socket(raw, server_hostname="127.0.0.1")
        except Exception:
            raw.close()
            raise
        der = self.sock.getpeercert(binary_form=True)
        self.peer_pin = hashlib.sha256(der).hexdigest()
        if pin is not None and self.peer_pin != pin:
            self.close()
            raise AssertionError("server certificate pin mismatch")
        self.reader = self.sock.makefile("rb")

    def send_raw(self, data: bytes) -> None:
        self.sock.sendall(data)

    def send_json(self, obj) -> None:
        data = json.dumps(obj, ensure_ascii=True, separators=(",", ":"))
        self.sock.sendall(data.encode("utf-8") + b"\n")

    def readline(self, *, tolerant: bool = False) -> bytes:
        try:
            return self.reader.readline()
        except (OSError, ssl.SSLError, ValueError):
            if tolerant:
                return b""
            raise

    def read_json(self) -> dict:
        line = self.readline()
        if not line:
            raise AssertionError("connection closed before a response line arrived")
        return json.loads(line.decode("utf-8"))

    def request(self, obj) -> dict:
        self.send_json(obj)
        return self.read_json()

    def settimeout(self, timeout) -> None:
        self.sock.settimeout(timeout)

    def close(self) -> None:
        for closer in (getattr(self, "reader", None), self.sock):
            if closer is None:
                continue
            try:
                closer.close()
            except Exception:
                pass


class Harness:
    """A prepared MobileBridge served on an ephemeral loopback port."""

    def __init__(self, root: Path, runtime, *, rotate: bool = False):
        self.root = Path(root)
        self.runtime = runtime
        self.bridge = mb.MobileBridge(self.root, runtime, port=0)
        self.code = self.bridge.prepare(rotate=rotate)
        self.token = self.bridge._token
        self.pin = self.bridge._cert_sha256
        self.cert_path = self.bridge.cert_path
        self.port = None
        self.thread = threading.Thread(
            target=self._serve, name="test-mobile-bridge", daemon=True
        )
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
            raise RuntimeError("bridge did not start listening")

    def _serve(self):
        try:
            self.bridge.serve_forever()
        except OSError:
            pass  # listener closed by stop()

    def stop(self):
        self.bridge.stop()
        self.thread.join(timeout=5.0)


def _terminate_process(proc):
    if proc.poll() is None:
        try:
            proc.terminate()
        except OSError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                proc.kill()
            except OSError:
                pass
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
    try:
        return proc.communicate(timeout=5)
    except (subprocess.SubprocessError, ValueError, OSError):
        return b"", b""


STUB_RUNTIME_FOR_CLI = '''\
from pathlib import Path


class MobileRuntime:
    def __init__(self, root):
        self.root = Path(root)

    @property
    def arch(self):
        return "arm64"

    def current(self):
        return None

    def previous(self):
        return None
'''


class BridgeTestBase(unittest.TestCase):
    def setUp(self):
        if not _ensure_openssl_path():
            self.skipTest("system openssl CLI is not available")
        self.root = Path(tempfile.mkdtemp(prefix="legado-mbridge-"))
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)
        self.runtime = FakeRuntime()
        self._harnesses = []

    def track(self, client: Client) -> Client:
        self.addCleanup(client.close)
        return client

    def make_harness(self, *, runtime=None, root=None, rotate=False) -> Harness:
        harness = Harness(
            root if root is not None else self.root,
            runtime if runtime is not None else self.runtime,
            rotate=rotate,
        )
        self._harnesses.append(harness)
        self.addCleanup(harness.stop)
        return harness

    def one(self, h: Harness, body: dict, *, timeout: float = 10.0) -> dict:
        payload = {"v": 1, "token": h.token}
        payload.update(body)
        client = Client(h.port, h.cert_path, timeout=timeout)
        try:
            return client.request(payload)
        finally:
            client.close()

    def capture_thread_exceptions(self):
        """Record exceptions that escape bridge worker threads."""
        captured = []
        previous = threading.excepthook

        def hook(args):
            captured.append(args.exc_value)

        threading.excepthook = hook
        self.addCleanup(setattr, threading, "excepthook", previous)
        return captured

    def launch_body(self, h: Harness, **extra) -> dict:
        body = {
            "v": 1,
            "token": h.token,
            "op": "launch",
            "version": "0.3.0-rc.2",
            "patch": "model:\n  provider: deepseek\n  name: deepseek-chat\n",
        }
        body.update(extra)
        return body


# ----------------------------------------------------------------------- tests


class TestDefaultsAndPairing(BridgeTestBase):
    def test_defaults_and_loopback_only(self):
        self.assertEqual(mb.HOST, "127.0.0.1")
        self.assertEqual(mb.PORT, 17636)
        self.assertEqual(
            mb.ALLOWED_ENV_KEYS,
            ("DEEPSEEK_API_KEY", "DEEPSEEK_BASE_URL", "HTTP_PROXY", "HTTPS_PROXY"),
        )
        self.assertGreater(mb.REQUEST_TIMEOUT, 0)
        self.assertLessEqual(mb.REQUEST_TIMEOUT, 30)
        for bad_host in ("0.0.0.0", "::", "192.168.1.5", "localhost", ""):
            with self.subTest(host=bad_host):
                with self.assertRaises(ValueError):
                    mb.MobileBridge(self.root, self.runtime, host=bad_host, port=0)
        args = mb._build_parser().parse_args([])
        self.assertIsNone(args.root)
        self.assertFalse(args.rotate)
        args = mb._build_parser().parse_args(["--root", "/tmp/x", "--rotate"])
        self.assertEqual(args.root, "/tmp/x")
        self.assertTrue(args.rotate)
        # constructing a bridge must not touch the filesystem until prepare()
        fresh = self.root / "not-yet"
        mb.MobileBridge(fresh, self.runtime, port=0)
        self.assertFalse(fresh.exists())

    def test_pairing_code_and_material_permissions(self):
        h = self.make_harness()
        self.assertRegex(h.code, r"^LD1\.[0-9a-f]{64}\.[0-9a-f]{64}$")
        self.assertEqual(len(h.code), 133)
        parts = h.code.split(".")
        pem = h.cert_path.read_text(encoding="ascii")
        der = ssl.PEM_cert_to_DER_cert(pem)
        self.assertEqual(parts[1], hashlib.sha256(der).hexdigest())
        self.assertEqual(parts[1], h.pin)
        self.assertEqual(parts[2], h.token)
        self.assertRegex(h.token, r"^[0-9a-f]{64}$")
        self.assertEqual(
            h.bridge.token_path.read_text(encoding="ascii").strip(), h.token
        )
        # the token file never contains the pairing code
        self.assertNotIn("LD1.", h.bridge.token_path.read_text(encoding="ascii"))

        # prepare() without rotate re-uses the persisted pair (same code)
        again = mb.MobileBridge(self.root, self.runtime, port=0)
        self.assertEqual(again.prepare(), h.code)
        self.assertEqual(again.prepare(rotate=False), h.code)

        # strict hostname verification against IP SAN 127.0.0.1 must succeed,
        # and manual pin verification must report the pair code's digest
        client = self.track(Client(h.port, h.cert_path, pin=h.pin))
        self.assertEqual(client.peer_pin, parts[1])
        reply = client.request({"v": 1, "token": h.token, "op": "status"})
        self.assertTrue(reply["ok"])
        client.close()

        openssl = shutil.which("openssl")
        if openssl:
            out = subprocess.run(
                [openssl, "x509", "-in", str(h.cert_path), "-noout", "-ext", "subjectAltName"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=30,
                check=False,
            )
            self.assertEqual(out.returncode, 0, out.stderr)
            self.assertIn(b"IP Address:127.0.0.1", out.stdout)

        if os.name == "posix":
            for path in (
                self.root,
                h.bridge.tls_dir,
                h.bridge.tmp_dir,
                h.bridge.dsh_home,
                h.bridge.workspace,
            ):
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700, str(path))
            for path in (h.bridge.cert_path, h.bridge.key_path, h.bridge.token_path):
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600, str(path))


class TestAuthenticationAndProtocol(BridgeTestBase):
    def test_wrong_token_bad_version_malformed_and_extra_fields(self):
        h = self.make_harness()
        cases = [
            ({"v": 1, "token": "0" * 64, "op": "status"}, "unauthorized"),
            ({"v": 1, "op": "status"}, "unauthorized"),
            ({"v": 1, "token": 123, "op": "status"}, "unauthorized"),
            ({"v": 1, "token": None, "op": "status"}, "unauthorized"),
            ({"v": 1, "token": h.token[:-1], "op": "status"}, "unauthorized"),
            ({"v": 1, "token": h.token + "0", "op": "status"}, "unauthorized"),
            ({"v": 1, "token": h.token, "op": "nope"}, "unknown_op"),
            ({"v": 1, "token": h.token}, "bad_request"),
            ({"v": 2, "token": h.token, "op": "status"}, "bad_version"),
            ({"v": 0, "token": h.token, "op": "status"}, "bad_version"),
            ({"v": True, "token": h.token, "op": "status"}, "bad_version"),
            ({"v": "1", "token": h.token, "op": "status"}, "bad_version"),
            ({"v": 1, "token": h.token, "op": "status", "extra": 1}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "rollback", "version": "1.0.0"}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "activate"}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "activate", "version": "../evil"}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "activate", "version": ""}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "activate", "version": 2}, "bad_request"),
            ({"v": 1, "token": h.token, "op": "stage"}, "bad_request"),
        ]
        for payload, expected in cases:
            with self.subTest(expected=expected, payload=payload):
                client = Client(h.port, h.cert_path)
                try:
                    reply = client.request(payload)
                    self.assertEqual(reply, {"ok": False, "error": expected})
                    # failure always closes the connection
                    self.assertEqual(client.readline(tolerant=True), b"")
                finally:
                    client.close()

        raw_cases = [
            b"not json\n",
            b"[1,2]\n",
            b'"str"\n',
            b"\n",
            b"{\"v\":1}\x00\n",
            b"\xff\xfe\n",
        ]
        for raw in raw_cases:
            with self.subTest(raw=raw):
                client = Client(h.port, h.cert_path)
                try:
                    client.send_raw(raw)
                    reply = json.loads(client.readline().decode("utf-8"))
                    self.assertEqual(reply, {"ok": False, "error": "bad_request"})
                    self.assertEqual(client.readline(tolerant=True), b"")
                finally:
                    client.close()

        # an oversized first line (> 64 KiB) is refused as bad_request
        client = Client(h.port, h.cert_path)
        try:
            try:
                client.send_raw(b"x" * (mb.MAX_REQUEST_LINE) + b"ab\n")
            except OSError:
                pass
            self.assertEqual(
                client.read_json(), {"ok": False, "error": "bad_request"}
            )
        finally:
            client.close()

        # pin mismatch: digest of a different cert would not match
        self.assertNotEqual(h.pin, "0" * 64)
        client = Client(h.port, h.cert_path)
        try:
            self.assertNotEqual(client.peer_pin, "0" * 64)
        finally:
            client.close()
        with self.assertRaises(AssertionError):
            Client(h.port, h.cert_path, pin="0" * 64)

        # nothing above reached the runtime
        self.assertEqual(self.runtime.calls, [])
        # server still healthy
        self.assertTrue(self.one(h, {"op": "status"})["ok"])


class TestRuntimeOperations(BridgeTestBase):
    def test_status_stage_activate_rollback(self):
        h = self.make_harness()
        self.assertEqual(
            self.one(h, {"op": "status"}),
            {"ok": True, "arch": "x64", "current": None, "previous": None},
        )
        rel = _release("0.3.0-rc.2")
        reply = self.one(h, {"op": "stage", "release": rel})
        self.assertEqual(
            reply,
            {
                "ok": True,
                "arch": "x64",
                "current": None,
                "previous": None,
                "staged": "0.3.0-rc.2",
            },
        )
        self.assertEqual(self.runtime.calls[-1], ("stage", rel))

        reply = self.one(h, {"op": "activate", "version": "0.3.0-rc.2"})
        self.assertEqual(
            reply,
            {"ok": True, "arch": "x64", "current": "0.3.0-rc.2", "previous": None},
        )
        reply = self.one(h, {"op": "activate", "version": "0.3.0-rc.3"})
        self.assertEqual(
            reply,
            {"ok": True, "arch": "x64", "current": "0.3.0-rc.3", "previous": "0.3.0-rc.2"},
        )
        reply = self.one(h, {"op": "rollback"})
        self.assertEqual(
            reply,
            {"ok": True, "arch": "x64", "current": "0.3.0-rc.2", "previous": "0.3.0-rc.3"},
        )
        self.assertEqual(
            self.one(h, {"op": "status"}),
            {"ok": True, "arch": "x64", "current": "0.3.0-rc.2", "previous": "0.3.0-rc.3"},
        )

        # runtime failures map to stable safe error codes
        self.runtime.fail_ops.add("stage")
        self.assertEqual(
            self.one(h, {"op": "stage", "release": _release("0.3.0-rc.4")}),
            {"ok": False, "error": "stage_failed"},
        )
        self.runtime.fail_ops.add("activate")
        self.assertEqual(
            self.one(h, {"op": "activate", "version": "0.3.0-rc.4"}),
            {"ok": False, "error": "activate_failed"},
        )
        self.runtime.fail_ops.add("rollback")
        self.assertEqual(
            self.one(h, {"op": "rollback"}), {"ok": False, "error": "rollback_failed"}
        )

    def test_stage_release_validation(self):
        h = self.make_harness()
        bad_releases = [
            None,
            "not-a-dict",
            [],
            {"runtimeVersion": "0.3.0-rc.2"},
            _release(platform="android"),
            _release(platform="win"),
            _release(arch="arm64"),
            _release(arch="x86"),
            _release(runtimeVersion="../0.3.0"),
            _release(runtimeVersion=""),
            _release(distributionVersion=""),
            _release(uri="file:///etc/passwd"),
            _release(uri="data:text/plain,abc"),
            _release(uri="https://ok.example/a b"),
            _release(uri=""),
            _release(sizeBytes=0),
            _release(sizeBytes=-1),
            _release(sizeBytes=True),
            _release(sizeBytes=1.5),
            _release(sizeBytes="123"),
            _release(sha256="A" * 64),
            _release(sha256="a" * 63),
            _release(sha256="g" * 64),
            _release(sha256=""),
        ]
        missing = _release()
        missing.pop("sha256")
        bad_releases.append(missing)
        extra = _release()
        extra["extra"] = 1
        bad_releases.append(extra)

        for release in bad_releases:
            with self.subTest(release=str(release)[:80]):
                reply = self.one(h, {"op": "stage", "release": release})
                self.assertEqual(reply, {"ok": False, "error": "bad_request"})
        self.assertEqual(self.runtime.calls, [])

        # an arm64 host accepts arm64 and rejects x64 (host arch is checked)
        arm_runtime = FakeRuntime(arch="arm64")
        arm = self.make_harness(runtime=arm_runtime, root=self.root / "armroot")
        reply = self.one(
            arm, {"op": "stage", "release": _release(arch="arm64")}
        )
        self.assertEqual(
            reply,
            {
                "ok": True,
                "arch": "arm64",
                "current": None,
                "previous": None,
                "staged": "0.3.0-rc.2",
            },
        )
        self.assertEqual(
            self.one(arm, {"op": "stage", "release": _release(arch="x64")}),
            {"ok": False, "error": "bad_request"},
        )

    def test_concurrent_mutations_are_serialized(self):
        h = self.make_harness()
        errors = []
        ok_results = []

        def worker(index):
            try:
                for round_index in range(4):
                    version = f"0.3.0-rc.{index}{round_index}"
                    reply = self.one(
                        h, {"op": "stage", "release": _release(version)}
                    )
                    ok_results.append(reply.get("ok"))
                reply = self.one(h, {"op": "activate", "version": f"0.3.0-rc.{index}0"})
                ok_results.append(reply.get("ok"))
            except Exception as exc:  # noqa: BLE001 - collected for assertion
                errors.append(exc)

        threads = [
            threading.Thread(target=worker, args=(i,), daemon=True) for i in range(6)
        ]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=60)
        self.assertEqual(errors, [])
        self.assertTrue(ok_results)
        self.assertTrue(all(ok_results))
        self.assertEqual(self.runtime.max_in_flight, 1)
        self.assertTrue(self.one(h, {"op": "status"})["ok"])


class TestLaunchTunnel(BridgeTestBase):
    def _setup_fake(self, name="fake-child"):
        observe = self.root / "observe.jsonl"
        fake = _write_fake_runtime(self.root, observe, name)
        self.runtime._executables["0.3.0-rc.2"] = fake
        self.runtime._executables["0.3.0-rc.3"] = fake
        return observe, fake

    def test_launch_env_argv_patch_and_tunnel(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()

        parent_secrets = {
            "SECRET_PARENT_TOKEN": "parent-secret-do-not-leak",
            "PYTHONPATH": "/evil/path",
            "NODE_OPTIONS": "--require /evil.js",
            "LD_PRELOAD": "/evil/preload.so",
            "DEEPSEEK_API_KEY": "sk-parent-env-not-used",
        }
        saved = {key: os.environ.get(key) for key in parent_secrets}
        os.environ.update(parent_secrets)

        def restore():
            for key, value in saved.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value

        self.addCleanup(restore)

        patch_yaml = (
            "model:\n"
            "  provider: deepseek\n"
            "  name: deepseek-chat\n"
            "# unique-patch-marker-7f3a\n"
        )
        env = {
            "DEEPSEEK_API_KEY": "sk-test-not-real",
            "DEEPSEEK_BASE_URL": "http://127.0.0.1:9",
            "HTTP_PROXY": "http://127.0.0.1:8",
            "HTTPS_PROXY": "http://127.0.0.1:7",
        }

        client = self.track(Client(h.port, h.cert_path, timeout=20.0, pin=h.pin))
        client.send_json(
            self.launch_body(h, version="0.3.0-rc.2", patch=patch_yaml, env=env)
        )
        self.assertEqual(client.read_json(), {"ok": True})

        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        argv = start["argv"]
        patch_path = Path(start["patchPath"])

        # fixed argv shape: [exe] --profile sdk --patch <private tmp path>
        self.assertEqual(argv[1:], ["--profile", "sdk", "--patch", str(patch_path)])
        self.assertEqual(patch_path.parent.resolve(), h.bridge.tmp_dir.resolve())
        self.assertNotEqual(patch_path.parent.resolve(), h.bridge.workspace.resolve())
        self.assertTrue(patch_path.is_file())
        self.assertEqual(start["patchText"], patch_yaml)

        joined_argv = " ".join(argv)
        self.assertNotIn(h.token, joined_argv)
        self.assertNotIn("LD1.", joined_argv)
        self.assertNotIn("unique-patch-marker-7f3a", joined_argv)
        self.assertNotIn("model:", joined_argv)
        self.assertNotIn("deepseek", joined_argv)
        if os.name == "posix":
            self.assertEqual(start["patchMode"], "0o600")

        self.assertEqual(Path(start["cwd"]).resolve(), h.bridge.workspace.resolve())

        child_env = start["env"]
        for key, value in env.items():
            self.assertEqual(child_env.get(key), value, key)
        self.assertEqual(child_env.get("DSH_HOME"), str(h.bridge.dsh_home))
        self.assertEqual(child_env.get("DSH_TELEMETRY_MODE"), "DISABLED")
        self.assertEqual(child_env.get("HOME"), str(h.bridge.dsh_home))
        self.assertEqual(child_env.get("TMPDIR"), str(h.bridge.tmp_dir))
        for forbidden in parent_secrets:
            if forbidden in env:
                continue
            self.assertNotIn(forbidden, child_env, forbidden)
        allowed_keys = {"PATH", "HOME", "DSH_HOME", "DSH_TELEMETRY_MODE", "TMPDIR"} | set(env)
        extra_keys = set(child_env) - allowed_keys
        if os.name == "nt":
            # cmd.exe (used by the fake .cmd wrapper) injects these itself
            self.assertLessEqual(extra_keys, {"COMSPEC", "PATHEXT", "PROMPT"})
        else:
            # The fake runtime is a /bin/sh wrapper around CPython: /bin/sh
            # exports PWD/SHLVL and CPython's locale coercion (PEP 538) may add
            # LC_CTYPE.  Nothing from the bridge's own parent environment leaks.
            self.assertLessEqual(
                extra_keys, {"PWD", "SHLVL", "_", "LC_CTYPE"}, sorted(extra_keys)
            )
        # no parent-only variable survived regardless of platform
        for forbidden in ("PYTHONPATH", "NODE_OPTIONS", "LD_PRELOAD", "SECRET_PARENT_TOKEN"):
            self.assertNotIn(forbidden, child_env, forbidden)

        # first initialize: only params.cwd is rewritten to the workspace
        client.send_json(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"cwd": "/sdcard/evil", "clientInfo": {"name": "legado"}},
            }
        )
        reply = client.read_json()
        self.assertEqual(reply["id"], 1)
        received = reply["result"]["received"]
        self.assertEqual(received["cwd"], str(h.bridge.workspace))
        self.assertEqual(received["clientInfo"], {"name": "legado"})

        # a second initialize is left untouched (only the first is rewritten)
        client.send_json(
            {"jsonrpc": "2.0", "id": 2, "method": "initialize", "params": {"cwd": "/keep/me"}}
        )
        reply = client.read_json()
        self.assertEqual(reply["result"]["received"]["cwd"], "/keep/me")

        # generic line passes through untouched (raw bytes, spaces and UTF-8)
        raw_line = (
            b'{"jsonrpc":"2.0", "id":3,"method":"echo_raw","params":{"text":"\xe4\xb8\xad\xe6\x96\x87", "n": 1}}\n'
        )
        client.send_raw(raw_line)
        self.assertEqual(client.readline(), raw_line)

        client.send_json({"jsonrpc": "2.0", "id": 4, "method": "echo", "params": {"x": [1, 2]}})
        self.assertEqual(client.read_json()["result"], {"echo": {"x": [1, 2]}})

        # child stderr noise is swallowed and does not corrupt the stream
        client.send_json({"jsonrpc": "2.0", "id": 5, "method": "stderr"})
        self.assertEqual(client.read_json()["result"], {"stderr": "sent"})

        # child exit ends the tunnel; patch file and process are cleaned up
        client.send_json({"jsonrpc": "2.0", "id": 6, "method": "exit"})
        self.assertEqual(
            client.read_json(),
            {"jsonrpc": "2.0", "id": 6, "result": {"bye": True}},
        )
        self.assertEqual(client.readline(tolerant=True), b"")
        _wait_observe(observe, lambda e: e.get("event") == "exit")
        self.assertTrue(
            _wait_until(lambda: not patch_path.exists(), timeout=10), "patch removed"
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start["pid"]), timeout=10),
            "child terminated",
        )
        client.close()
        # bridge still serves new connections
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_launch_env_whitelist_rejections(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        bad_envs = [
            {"LD_PRELOAD": "/tmp/evil.so"},
            {"LD_LIBRARY_PATH": "/tmp/evil"},
            {"PATH": "/tmp/evil"},
            {"DSH_HOME": "/tmp/evil"},
            {"DSH_TELEMETRY_MODE": "ON"},
            {"HOME": "/tmp/evil"},
            {"TMPDIR": "/tmp/evil"},
            {"PYTHONPATH": "/tmp/evil"},
            {"DEEPSEEK_API_KEY": "sk-x", "EVIL": "1"},
            {"deepseek_api_key": "sk-x"},
            {"DEEPSEEK_API_KEY": "line\nbreak"},
            {"DEEPSEEK_API_KEY": "carriage\rreturn"},
            {"DEEPSEEK_API_KEY": "nul\x00byte"},
            {"DEEPSEEK_API_KEY": 123},
            {"DEEPSEEK_API_KEY": None},
            {"DEEPSEEK_API_KEY": "s" * (mb.MAX_ENV_VALUE_BYTES + 1)},
            {123: "x"},
            "not-a-dict",
            ["DEEPSEEK_API_KEY"],
        ]
        for env in bad_envs:
            with self.subTest(env=str(env)[:64]):
                reply = self.one(
                    h,
                    {
                        "v": 1,
                        "token": h.token,
                        "op": "launch",
                        "version": "0.3.0-rc.2",
                        "patch": "model: x\n",
                        "env": env,
                    },
                )
                self.assertEqual(reply, {"ok": False, "error": "bad_env"})

        # no child was ever started and nothing leaked to the observe log
        self.assertFalse(observe.exists())
        self.assertFalse(
            any(h.bridge.tmp_dir.iterdir()), "no patch files left behind"
        )
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_launch_request_validation_and_not_installed(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        cases = [
            {"op": "launch", "version": "0.3.0-rc.2", "patch": "model: x\n", "extra": 1},
            {"op": "launch", "version": "0.3.0-rc.2"},
            {"op": "launch", "patch": "model: x\n"},
            {"op": "launch", "version": 123, "patch": "model: x\n"},
            {"op": "launch", "version": "../0.3.0", "patch": "model: x\n"},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": 123},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": None},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": ""},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": "null\x00byte"},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": "\ud800"},
            {"op": "launch", "version": "0.3.0-rc.2", "patch": "x" * (mb.MAX_PATCH_BYTES + 1)},
        ]
        for body in cases:
            with self.subTest(body=str(body)[:70]):
                reply = self.one(h, body)
                self.assertEqual(reply, {"ok": False, "error": "bad_request"})

        self.assertEqual(
            self.one(h, self.launch_body(h, version="9.9.9")),
            {"ok": False, "error": "not_installed"},
        )
        self.runtime._executables["0.3.0-rc.9"] = self.root / "missing-exe"
        self.assertEqual(
            self.one(h, self.launch_body(h, version="0.3.0-rc.9")),
            {"ok": False, "error": "not_installed"},
        )
        self.assertFalse(observe.exists())
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_disconnect_cleans_only_that_session_and_allows_restart(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()

        a = Client(h.port, h.cert_path, timeout=20.0)
        a.send_json(
            self.launch_body(h, patch="model: a\n", env={"DEEPSEEK_API_KEY": "sk-test-not-real"})
        )
        self.assertEqual(a.read_json(), {"ok": True})
        start_a = _wait_observe(observe, lambda e: e.get("event") == "start")
        patch_a = Path(start_a["patchPath"])
        self.assertTrue(patch_a.is_file())

        b = self.track(Client(h.port, h.cert_path, timeout=20.0))
        b.send_json(self.launch_body(h, patch="model: b\n"))
        self.assertEqual(b.read_json(), {"ok": True})
        start_b = _wait_observe(
            observe, lambda e: e.get("event") == "start" and e.get("pid") != start_a["pid"]
        )
        patch_b = Path(start_b["patchPath"])
        self.assertNotEqual(patch_a, patch_b)
        b.send_json({"jsonrpc": "2.0", "id": 1, "method": "echo", "params": {"v": 1}})
        self.assertEqual(b.read_json()["result"], {"echo": {"v": 1}})

        # A drops abruptly without an exit message
        a.close()
        self.assertTrue(
            _wait_until(lambda: not patch_a.exists(), timeout=10), "A patch removed"
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start_a["pid"]), timeout=10),
            "A child terminated",
        )

        # B is unaffected
        b.send_json({"jsonrpc": "2.0", "id": 2, "method": "echo", "params": {"v": 2}})
        self.assertEqual(b.read_json()["result"], {"echo": {"v": 2}})
        self.assertTrue(patch_b.is_file())
        self.assertTrue(_pid_alive(start_b["pid"]))
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

        # a fresh launch works after the earlier stop
        c = self.track(Client(h.port, h.cert_path, timeout=20.0))
        c.send_json(self.launch_body(h, patch="model: c\n"))
        self.assertEqual(c.read_json(), {"ok": True})
        start_c = _wait_observe(
            observe,
            lambda e: e.get("event") == "start"
            and e.get("pid") not in (start_a["pid"], start_b["pid"]),
        )
        patch_c = Path(start_c["patchPath"])
        c.send_json({"jsonrpc": "2.0", "id": 1, "method": "exit"})
        self.assertEqual(c.read_json()["result"], {"bye": True})
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start_c["pid"]), timeout=10),
            "C child exited",
        )
        self.assertTrue(
            _wait_until(lambda: not patch_c.exists(), timeout=10), "C patch removed"
        )

        # B still functional, then shut down cleanly
        b.send_json({"jsonrpc": "2.0", "id": 3, "method": "echo", "params": {"v": 3}})
        self.assertEqual(b.read_json()["result"], {"echo": {"v": 3}})
        b.send_json({"jsonrpc": "2.0", "id": 4, "method": "exit"})
        self.assertEqual(b.read_json()["result"], {"bye": True})
        self.assertTrue(
            _wait_until(lambda: not patch_b.exists(), timeout=10), "B patch removed"
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start_b["pid"]), timeout=10),
            "B child terminated",
        )

    def test_bridge_stop_terminates_sessions_and_removes_patch(self):
        observe, _fake = self._setup_fake()
        h = Harness(self.root, self.runtime)
        client = Client(h.port, h.cert_path, timeout=20.0)
        try:
            client.send_json(self.launch_body(h))
            self.assertEqual(client.read_json(), {"ok": True})
            start = _wait_observe(observe, lambda e: e.get("event") == "start")
            patch_path = Path(start["patchPath"])
            self.assertTrue(patch_path.is_file())
            h.stop()
            h.stop()  # idempotent
            self.assertTrue(
                _wait_until(lambda: not _pid_alive(start["pid"]), timeout=10),
                "child terminated by bridge stop",
            )
            self.assertTrue(
                _wait_until(lambda: not patch_path.exists(), timeout=10),
                "patch removed by bridge stop",
            )
        finally:
            client.close()
            h.stop()

    def test_oversize_client_frame_tears_down_only_that_session(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=30.0))
        client.send_json(self.launch_body(h, patch="model: big\n"))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        patch_path = Path(start["patchPath"])

        # a single client line larger than 16 MiB must close the tunnel
        big = b"{" + b"x" * (mb.MAX_TUNNEL_FRAME + 16) + b"}\n"
        try:
            client.sock.settimeout(30.0)
            client.send_raw(big)
        except OSError:
            pass
        client.settimeout(5.0)
        self.assertEqual(client.readline(tolerant=True), b"")

        self.assertTrue(
            _wait_until(lambda: not patch_path.exists(), timeout=15), "patch removed"
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start["pid"]), timeout=15),
            "child terminated",
        )
        # the bridge itself keeps serving
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_oversize_child_frame_tears_down_only_that_session(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=30.0))
        client.send_json(self.launch_body(h, patch="model: big\n"))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        patch_path = Path(start["patchPath"])

        client.send_json(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "big",
                "params": {"n": mb.MAX_TUNNEL_FRAME + 16},
            }
        )
        client.settimeout(5.0)
        # no complete frame may reach the client; the tunnel just closes
        while True:
            line = client.readline(tolerant=True)
            if not line:
                break
            self.assertLessEqual(len(line), mb.MAX_TUNNEL_FRAME)

        self.assertTrue(
            _wait_until(lambda: not patch_path.exists(), timeout=15), "patch removed"
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start["pid"]), timeout=15),
            "child terminated",
        )
        self.assertTrue(self.one(h, {"op": "status"})["ok"])


@unittest.skipUnless(os.name == "posix", "POSIX process-group cleanup semantics")
class TestPosixProcessGroupCleanup(BridgeTestBase):
    """A runtime's helpers (same process group) are cleaned up with it.

    A launched runtime may spawn helpers that outlive it.  Whatever ends the
    launch session (normal exit, abrupt disconnect, bridge stop), every process
    in that session's process group must be gone -- including helpers that
    ignore SIGTERM (SIGKILL escalation) -- while other sessions, their helpers
    and unrelated processes stay alive.
    """

    def _setup_fake(self):
        observe = self.root / "observe.jsonl"
        fake = _write_fake_runtime(self.root, observe, "fake-child")
        self.runtime._executables["0.3.0-rc.2"] = fake
        return observe, fake

    def _bystander(self):
        proc = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(120)"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        self.addCleanup(_terminate_process, proc)
        return proc

    @staticmethod
    def _reap_pid_later(pid):
        if _pid_alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass

    def _spawn_helper(self, client, **params):
        client.send_json({"jsonrpc": "2.0", "id": 1, "method": "spawn", "params": params})
        reply = client.read_json()
        pid = reply["result"]["grandchild"]
        self.assertIsInstance(pid, int)
        self.addCleanup(self._reap_pid_later, pid)
        self.assertTrue(_pid_alive(pid), "helper started")
        return pid

    def _start_session(self, h, observe, *, patch, exclude=()):
        client = self.track(Client(h.port, h.cert_path, timeout=25.0))
        client.send_json(self.launch_body(h, patch=patch))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(
            observe,
            lambda e: e.get("event") == "start" and e.get("pid") not in exclude,
        )
        return client, start

    def test_normal_exit_cleans_surviving_detached_group_child(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        bystander = self._bystander()

        # an unrelated session that must stay alive throughout
        b_client, start_b = self._start_session(h, observe, patch="model: b\n")
        helper_b = self._spawn_helper(b_client, ignoreTerm=True, detached=True)

        a_client, start_a = self._start_session(
            h, observe, patch="model: a\n", exclude=(start_b["pid"],)
        )
        patch_a = Path(start_a["patchPath"])
        # a same-group helper that ignores SIGTERM and does not hold the pipes
        helper_a = self._spawn_helper(a_client, ignoreTerm=True, detached=True)

        # the runtime exits normally and leaves its helper behind
        a_client.send_json({"jsonrpc": "2.0", "id": 9, "method": "exit"})
        self.assertEqual(a_client.read_json()["result"], {"bye": True})
        a_client.settimeout(12.0)
        self.assertEqual(a_client.readline(tolerant=True), b"")

        self.assertTrue(
            _wait_until(lambda: not _pid_alive(helper_a), timeout=12),
            "surviving helper cleaned up after the runtime exited normally",
        )
        self.assertTrue(
            _wait_until(lambda: not patch_a.exists(), timeout=10), "patch removed"
        )

        # the other session, its helper and the bystander are untouched
        self.assertTrue(_pid_alive(helper_b))
        self.assertTrue(_pid_alive(start_b["pid"]))
        self.assertIsNone(bystander.poll())
        b_client.send_json({"jsonrpc": "2.0", "id": 2, "method": "echo", "params": {"v": 1}})
        self.assertEqual(b_client.read_json()["result"], {"echo": {"v": 1}})
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_normal_exit_cleans_pipe_holding_group_child(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        bystander = self._bystander()

        a_client, start_a = self._start_session(h, observe, patch="model: a\n")
        patch_a = Path(start_a["patchPath"])
        # helper inherits the bridge's stdout pipe, so the pipe stays open even
        # after the runtime exits; it also ignores SIGTERM
        helper_a = self._spawn_helper(a_client, ignoreTerm=True)

        a_client.send_json({"jsonrpc": "2.0", "id": 9, "method": "exit"})
        self.assertEqual(a_client.read_json()["result"], {"bye": True})
        # the bridge drains briefly, then ends the session and its group
        a_client.settimeout(15.0)
        self.assertEqual(a_client.readline(tolerant=True), b"")

        self.assertTrue(
            _wait_until(lambda: not _pid_alive(helper_a), timeout=15),
            "pipe-holding helper cleaned up after the runtime exited normally",
        )
        self.assertTrue(
            _wait_until(lambda: not patch_a.exists(), timeout=10), "patch removed"
        )
        self.assertIsNone(bystander.poll())
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_abrupt_disconnect_kills_group_children_with_sigkill(self):
        observe, _fake = self._setup_fake()
        h = self.make_harness()
        bystander = self._bystander()

        b_client, start_b = self._start_session(h, observe, patch="model: b\n")
        helper_b = self._spawn_helper(b_client, ignoreTerm=True, detached=True)

        a_client, start_a = self._start_session(
            h, observe, patch="model: a\n", exclude=(start_b["pid"],)
        )
        patch_a = Path(start_a["patchPath"])
        helper_a = self._spawn_helper(a_client, ignoreTerm=True, detached=True)

        # abrupt disconnect: no exit message, no TLS shutdown
        a_client.close()

        self.assertTrue(
            _wait_until(lambda: not _pid_alive(helper_a), timeout=15),
            "helper killed after abrupt disconnect",
        )
        self.assertTrue(
            _wait_until(lambda: not _pid_alive(start_a["pid"]), timeout=10),
            "runtime killed after abrupt disconnect",
        )
        self.assertTrue(
            _wait_until(lambda: not patch_a.exists(), timeout=10),
            "patch removed after abrupt disconnect",
        )

        # the other session, its helper and the bystander are untouched
        self.assertTrue(_pid_alive(helper_b))
        self.assertTrue(_pid_alive(start_b["pid"]))
        self.assertIsNone(bystander.poll())
        b_client.send_json({"jsonrpc": "2.0", "id": 2, "method": "echo", "params": {"v": 1}})
        self.assertEqual(b_client.read_json()["result"], {"echo": {"v": 1}})
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_bridge_stop_kills_group_children(self):
        observe, _fake = self._setup_fake()
        h = Harness(self.root, self.runtime)
        client = Client(h.port, h.cert_path, timeout=25.0)
        try:
            client.send_json(self.launch_body(h, patch="model: a\n"))
            self.assertEqual(client.read_json(), {"ok": True})
            start = _wait_observe(observe, lambda e: e.get("event") == "start")
            patch_path = Path(start["patchPath"])
            helper_pid = self._spawn_helper(client, ignoreTerm=True, detached=True)

            h.stop()

            self.assertTrue(
                _wait_until(lambda: not _pid_alive(helper_pid), timeout=15),
                "helper killed by bridge stop",
            )
            self.assertTrue(
                _wait_until(lambda: not _pid_alive(start["pid"]), timeout=10),
                "runtime killed by bridge stop",
            )
            self.assertTrue(
                _wait_until(lambda: not patch_path.exists(), timeout=15),
                "patch removed by bridge stop",
            )
        finally:
            client.close()
            h.stop()


class TestTunnelHardening(BridgeTestBase):
    """Adversarial lifecycle cases: half frames, stalled stdin, stop, last frame."""

    def _setup_fake(self, name="fake-child", *, ignore_stdin=False):
        observe = self.root / "observe.jsonl"
        fake = _write_fake_runtime(self.root, observe, name, ignore_stdin=ignore_stdin)
        self.runtime._executables["0.3.0-rc.2"] = fake
        return observe, fake

    def _threads_done(self, h):
        return not h.bridge._threads and not h.bridge._sockets

    def test_partial_first_frame_timeout_closes_quietly(self):
        h = self.make_harness()
        captured = self.capture_thread_exceptions()
        saved = mb.REQUEST_TIMEOUT
        mb.REQUEST_TIMEOUT = 0.4
        self.addCleanup(setattr, mb, "REQUEST_TIMEOUT", saved)

        client = self.track(Client(h.port, h.cert_path, timeout=8.0))
        client.send_raw(b'{"v":1,"token":"half')
        # No LF: the bridge times out on the partial first frame and drops the
        # connection without an error frame or a thread traceback.
        self.assertEqual(client.readline(tolerant=True), b"")
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=8.0))
        self.assertEqual(captured, [])
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_stop_with_partial_handshaken_frame_is_quiet(self):
        h = self.make_harness()
        captured = self.capture_thread_exceptions()
        client = self.track(Client(h.port, h.cert_path, timeout=8.0))
        client.send_raw(b'{"v":1,')
        time.sleep(0.2)
        h.stop()
        self.assertEqual(client.readline(tolerant=True), b"")
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=8.0))
        self.assertEqual(captured, [])

    def test_child_not_reading_stdin_large_frame_then_disconnect_cleans(self):
        observe, fake = self._setup_fake("fake-no-stdin", ignore_stdin=True)
        del fake
        captured = self.capture_thread_exceptions()
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=20.0, pin=h.pin))
        client.send_json(self.launch_body(h))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        child_pid = start["pid"]
        patch_path = Path(start["patchPath"])
        _wait_observe(observe, lambda e: e.get("event") == "ignoring-stdin")

        # A frame larger than the stdin pipe buffer; the child never reads.
        big = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "echo",
            "params": {"blob": "q" * (256 * 1024)},
        }
        try:
            client.send_raw(
                json.dumps(big, separators=(",", ":")).encode("utf-8") + b"\n"
            )
        except (OSError, ssl.SSLError, ValueError):
            pass
        time.sleep(0.3)
        client.close()
        self.assertTrue(_wait_until(lambda: not _pid_alive(child_pid), timeout=15.0))
        self.assertTrue(_wait_until(lambda: not patch_path.exists(), timeout=10.0))
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=10.0))
        self.assertEqual(captured, [])
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_slow_stdin_overload_ends_only_that_session(self):
        observe, fake = self._setup_fake("fake-no-stdin", ignore_stdin=True)
        del fake
        captured = self.capture_thread_exceptions()
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=20.0, pin=h.pin))
        client.send_json(self.launch_body(h))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        child_pid = start["pid"]
        patch_path = Path(start["patchPath"])
        _wait_observe(observe, lambda e: e.get("event") == "ignoring-stdin")

        # Keep sending frames the child never drains: once the bounded queue
        # fills, the bridge must end that session on its own.
        blob = "r" * (64 * 1024)
        try:
            for i in range(mb.STDIN_QUEUE_FRAMES + 8):
                client.send_json(
                    {"jsonrpc": "2.0", "id": i, "method": "echo", "params": {"blob": blob}}
                )
        except (OSError, ssl.SSLError, ValueError):
            pass
        chunks = 0
        while True:
            try:
                chunk = client.readline()
            except (ssl.SSLError, ConnectionError):
                chunk = b""
            if chunk == b"":
                break
            chunks += 1
            self.assertLess(chunks, 20, "tunnel was not closed after stdin overload")
        self.assertTrue(_wait_until(lambda: not _pid_alive(child_pid), timeout=15.0))
        self.assertTrue(_wait_until(lambda: not patch_path.exists(), timeout=10.0))
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=10.0))
        self.assertEqual(captured, [])
        self.assertTrue(self.one(h, {"op": "status"})["ok"])

    def test_stop_during_active_transfer_is_bounded(self):
        observe, fake = self._setup_fake()
        del fake
        captured = self.capture_thread_exceptions()
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=20.0, pin=h.pin))
        client.send_json(self.launch_body(h))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        child_pid = start["pid"]
        patch_path = Path(start["patchPath"])

        # Ask for a large response and do not read it: the tunnel writer blocks
        # in sendall while stop() runs concurrently.
        client.send_json(
            {"jsonrpc": "2.0", "id": 1, "method": "big", "params": {"n": 12 * 1024 * 1024}}
        )
        time.sleep(0.5)
        stop_thread = threading.Thread(target=h.stop, daemon=True)
        started = time.monotonic()
        stop_thread.start()
        stop_thread.join(timeout=15.0)
        elapsed = time.monotonic() - started
        self.assertFalse(stop_thread.is_alive(), "stop() did not return in bounded time")
        self.assertLess(elapsed, 12.0)
        # The client may still drain what was already buffered; it must reach
        # a clean EOF (no hang, no timeout) after stop().
        chunks = 0
        while True:
            try:
                chunk = client.readline()
            except ssl.SSLError:
                chunk = b""
            if chunk == b"":
                break
            chunks += 1
            self.assertLess(chunks, 20, "client never reached EOF after stop()")
        self.assertTrue(_wait_until(lambda: not _pid_alive(child_pid), timeout=10.0))
        self.assertTrue(_wait_until(lambda: not patch_path.exists(), timeout=10.0))
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=10.0))
        self.assertEqual(captured, [])

    def test_final_frame_before_child_exit_is_delivered(self):
        observe, fake = self._setup_fake()
        del fake
        h = self.make_harness()
        client = self.track(Client(h.port, h.cert_path, timeout=20.0, pin=h.pin))
        client.send_json(self.launch_body(h))
        self.assertEqual(client.read_json(), {"ok": True})
        start = _wait_observe(observe, lambda e: e.get("event") == "start")
        child_pid = start["pid"]
        patch_path = Path(start["patchPath"])
        pad = 300 * 1024
        client.send_json(
            {"jsonrpc": "2.0", "id": 7, "method": "finish", "params": {"n": pad}}
        )
        final = client.read_json()
        self.assertEqual(final["id"], 7)
        self.assertTrue(final["result"]["done"])
        self.assertEqual(len(final["result"]["pad"]), pad)
        self.assertEqual(client.readline(tolerant=True), b"")
        self.assertTrue(_wait_until(lambda: not _pid_alive(child_pid), timeout=10.0))
        self.assertTrue(_wait_until(lambda: not patch_path.exists(), timeout=10.0))
        self.assertTrue(_wait_until(lambda: self._threads_done(h), timeout=10.0))
        self.assertTrue(self.one(h, {"op": "status"})["ok"])


class TestRotation(BridgeTestBase):
    def test_rotate_invalidates_old_token_but_keeps_cert_pin(self):
        h1 = self.make_harness()
        old_token = h1.token
        old_code = h1.code
        old_pin = h1.pin
        h1.stop()

        # restart without --rotate: token and code persist
        h2 = self.make_harness(root=self.root, rotate=False)
        self.assertEqual(h2.token, old_token)
        self.assertEqual(h2.code, old_code)
        self.assertEqual(h2.pin, old_pin)
        h2.stop()

        # --rotate replaces the token, keeps the certificate, old token fails
        h3 = self.make_harness(root=self.root, rotate=True)
        self.assertNotEqual(h3.token, old_token)
        self.assertNotEqual(h3.code, old_code)
        self.assertEqual(h3.pin, old_pin)
        self.assertEqual(h3.code.split(".")[1], old_pin)
        self.assertEqual(
            h3.bridge.token_path.read_text(encoding="ascii").strip(), h3.token
        )

        client = Client(h3.port, h3.cert_path)
        try:
            reply = client.request({"v": 1, "token": old_token, "op": "status"})
            self.assertEqual(reply, {"ok": False, "error": "unauthorized"})
        finally:
            client.close()
        self.assertTrue(self.one(h3, {"op": "status"})["ok"])
        self.assertTrue(
            self.one(h3, {"v": 1, "token": h3.token, "op": "status"})["ok"]
        )

        # rotating again while serving invalidates the previous token
        newer_code = h3.bridge.prepare(rotate=True)
        new_token = newer_code.split(".")[2]
        self.assertNotEqual(new_token, h3.token)
        self.assertEqual(newer_code.split(".")[1], old_pin)
        client = Client(h3.port, h3.cert_path)
        try:
            reply = client.request({"v": 1, "token": h3.token, "op": "status"})
            self.assertEqual(reply, {"ok": False, "error": "unauthorized"})
        finally:
            client.close()
        client = Client(h3.port, h3.cert_path)
        try:
            reply = client.request({"v": 1, "token": new_token, "op": "status"})
            self.assertTrue(reply["ok"])
        finally:
            client.close()


class TestCli(BridgeTestBase):
    def test_non_interactive_cli_hides_pairing_code(self):
        cli_dir = Path(tempfile.mkdtemp(prefix="legado-mbridge-cli-"))
        self.addCleanup(shutil.rmtree, cli_dir, ignore_errors=True)
        script = cli_dir / "mobile_bridge.py"
        shutil.copyfile(Path(mb.__file__), script)
        (cli_dir / "mobile_runtime.py").write_text(
            STUB_RUNTIME_FOR_CLI, encoding="utf-8"
        )
        root = cli_dir / "root"
        proc = subprocess.Popen(
            [sys.executable, str(script), "--root", str(root), "--rotate"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(cli_dir),
            env=dict(os.environ),
        )
        self.addCleanup(_terminate_process, proc)

        cert_path = root / "tls" / "cert.pem"
        token_path = root / "token"
        reply = None
        last_error = None
        deadline = time.monotonic() + 30.0
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                out, err = _terminate_process(proc)
                if b"cannot listen" in err:
                    self.skipTest("127.0.0.1:17636 is already in use")
                self.fail(
                    f"bridge exited early rc={proc.returncode} out={out!r} err={err!r}"
                )
            try:
                token = token_path.read_text(encoding="ascii")
                client = Client(mb.PORT, cert_path, timeout=5.0)
                try:
                    reply = client.request({"v": 1, "token": token, "op": "status"})
                finally:
                    client.close()
                break
            except (OSError, ssl.SSLError, ValueError, AssertionError) as exc:
                last_error = exc
                time.sleep(0.1)
        if reply is None:
            self.fail(
                f"CLI bridge never answered on 127.0.0.1:{mb.PORT}: {last_error!r}"
            )
        self.assertEqual(
            reply, {"ok": True, "arch": "arm64", "current": None, "previous": None}
        )

        out, err = _terminate_process(proc)
        token = token_path.read_text(encoding="ascii").strip()
        self.assertNotIn(b"LD1.", out)
        self.assertNotIn(b"LD1.", err)
        self.assertNotIn(token.encode("ascii"), out)
        self.assertNotIn(token.encode("ascii"), err)
        self.assertIn(b"hidden", out.lower())
        # private directory permissions on POSIX
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(root.stat().st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(cert_path.stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE(token_path.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main(verbosity=2)
