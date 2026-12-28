"""build_android_node.CLI_SOURCE 的离线自测：静态源码断言 +（有 C++ 编译器时）stub node.h 编译与 fd3 实测。

覆盖：
- 源码层面确认仅固定 argv[1] == "--legado-lock-fd" 的短入口、argc != 2 返回 2、
  fstat 常规文件检查、flock(3, LOCK_EX | LOCK_NB)、EINTR 重试、EAGAIN/EWOULDBLOCK -> 1、
  其余错误 -> 2，正常命令保留 node::Start，且不包含文件名/外部命令/addon 入口。
- 有 C++ 编译器时，用 stub node.h/node::Start 编译真实 CLI_SOURCE，并以子进程 fd 3 实测：
  未锁常规文件返回 0、竞争返回 1、dup 同一 open file description 父进程持续持锁、
  非 regular 文件（目录/管道）与缺失 fd 返回 2、flag 带额外参数返回 2 且不调用 node::Start、
  普通命令转发 node::Start 并透传 argv。

不联网、不下载 NDK、不构建 Android 产物、不改仓库文件。
无 C++ 编译器时动态测试显式 skip（skip 原因会出现在 unittest 输出中），静态测试仍执行。
运行：python3 -m unittest discover -s scripts/dsh/android_node -p 'test_android_node_flock.py' -v
"""
from __future__ import annotations

import contextlib
import errno
import fcntl
import importlib.util
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("build_android_node", HERE / "build_android_node.py")
assert _spec is not None and _spec.loader is not None
build_android_node = importlib.util.module_from_spec(_spec)
sys.modules.setdefault("build_android_node", build_android_node)
_spec.loader.exec_module(build_android_node)

CLI_SOURCE = build_android_node.CLI_SOURCE


def _strip_line_comments(src: str) -> str:
    """去掉 // 行注释，避免注释文字干扰计数与关键字断言。"""
    return "\n".join(line.split("//", 1)[0] for line in src.splitlines())


def _find_cxx() -> list[str] | None:
    env = os.environ.get("CXX", "").strip()
    if env:
        parts = shlex.split(env)
        if parts and (shutil.which(parts[0]) or Path(parts[0]).is_file()):
            return parts
    for name in ("c++", "g++", "clang++"):
        found = shutil.which(name)
        if found:
            return [found]
    return None


CXX = _find_cxx()

STUB_NODE_SOURCE = r"""#include <node.h>

#include <cstdio>
#include <cstdlib>

namespace node {
int Start(int argc, char* argv[]) {
    const char* log = std::getenv("STUB_NODE_LOG");
    if (log != nullptr) {
        std::FILE* f = std::fopen(log, "w");
        if (f != nullptr) {
            std::fprintf(f, "argc=%d\n", argc);
            for (int i = 0; i < argc; ++i) {
                std::fprintf(f, "argv[%d]=%s\n", i, argv[i]);
            }
            std::fclose(f);
        }
    }
    return 42;
}
}  // namespace node
"""


@contextlib.contextmanager
def _fd_as_three(fd: int):
    """把 fd 临时 dup 到子进程可见的 fd 3，结束后恢复父进程原来的 fd 3 状态。"""
    try:
        saved = os.dup(3)
    except OSError as exc:
        if exc.errno != errno.EBADF:
            raise
        saved = None
    try:
        was_inheritable = os.get_inheritable(3)
    except OSError:
        was_inheritable = None
    try:
        if fd != 3:
            os.dup2(fd, 3)
        os.set_inheritable(3, True)
        yield
    finally:
        if saved is not None:
            os.dup2(saved, 3)
            os.close(saved)
            if was_inheritable is not None:
                os.set_inheritable(3, was_inheritable)
        elif fd != 3:
            try:
                os.close(3)
            except OSError:
                pass
        # fd == 3 且进入前 fd 3 本就关闭时，3 就是调用者持有的 fd，保持打开。


class CliSourceStaticTests(unittest.TestCase):
    """不依赖编译器的源码约束断言。"""

    def test_required_headers_and_includes(self):
        src = CLI_SOURCE
        self.assertIn("#include <node.h>", src)
        self.assertIn("#include <cerrno>", src)
        self.assertIn("#include <cstring>", src)
        self.assertIn("#include <sys/file.h>", src)
        self.assertIn("#include <sys/stat.h>", src)

    def test_only_fixed_argv1_lock_flag(self):
        src = CLI_SOURCE
        self.assertIn('"--legado-lock-fd"', src)
        self.assertIn('std::strcmp(argv[1], "--legado-lock-fd") == 0', src)
        self.assertIn("if (argc >= 2", src)
        self.assertIn("if (argc != 2)", src)
        # 无任意参数入口：不读 argv[2] 及之后，不接受文件名参数。
        self.assertNotIn("argv[2]", src)
        self.assertNotIn("argv[3]", src)
        self.assertNotIn("optarg", src)

    def test_regular_file_check_and_flock_semantics(self):
        src = _strip_line_comments(CLI_SOURCE)
        self.assertIn("fstat(3, &st)", src)
        self.assertIn("S_ISREG(st.st_mode)", src)
        self.assertEqual(src.count("flock(3, LOCK_EX | LOCK_NB)"), 1)
        self.assertIn("errno == EINTR", src)
        self.assertIn("errno == EAGAIN || errno == EWOULDBLOCK", src)
        self.assertIn("if (rc == 0) {\n        return 0;\n    }", src)
        self.assertIn("return 1;", src)
        # 错误路径至少包含 fstat 失败、非 regular、竞争、其余 errno 的 2 返回。
        self.assertGreaterEqual(src.count("return 2;"), 3)

    def test_normal_command_keeps_node_start(self):
        src = CLI_SOURCE
        self.assertEqual(src.count("node::Start(argc, argv)"), 1)
        self.assertIn("return node::Start(argc, argv);", src)

    def test_no_external_commands_or_addon(self):
        src = CLI_SOURCE
        for banned in ("system(", "popen(", "execv", "execl", "fork(", "getenv(",
                       "fopen(", "open(", "NODE_MODULE", "NODE_API_MODULE",
                       "node_api", "napi_", "addon"):
            self.assertNotIn(banned, src, f"CLI_SOURCE 不应包含 {banned!r}")


class FdHelperTests(unittest.TestCase):
    """_fd_as_three 辅助夹具自身的行为（不需要编译器）。"""

    def test_fd_three_points_to_target_and_is_inheritable(self):
        try:
            pre = os.fstat(3)
        except OSError as exc:
            self.assertEqual(exc.errno, errno.EBADF)
            pre = None
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "lock")
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                before = os.fstat(fd)
                with _fd_as_three(fd):
                    self.assertTrue(os.get_inheritable(3))
                    on_three = os.fstat(3)
                    self.assertEqual((on_three.st_dev, on_three.st_ino),
                                     (before.st_dev, before.st_ino))
                # 离开上下文后恢复进入前的 fd 3 状态（原有指向或 EBADF）。
                if fd == 3 and pre is None:
                    # 进入前 fd 3 关闭，3 就是调用者自己的 fd，仍指向目标文件。
                    after = os.fstat(3)
                    self.assertEqual((after.st_dev, after.st_ino),
                                     (before.st_dev, before.st_ino))
                elif pre is not None:
                    after = os.fstat(3)
                    self.assertEqual((after.st_dev, after.st_ino),
                                     (pre.st_dev, pre.st_ino))
                else:
                    with self.assertRaises(OSError) as ctx:
                        os.fstat(3)
                    self.assertEqual(ctx.exception.errno, errno.EBADF)
            finally:
                os.close(fd)


@unittest.skipUnless(
    CXX,
    "未找到 C++ 编译器（c++/g++/clang++，或 CXX 环境变量），跳过 CLI_SOURCE 编译与 fd3 实测",
)
class CompiledCliFlockTests(unittest.TestCase):
    """用 stub node.h 编译真实 CLI_SOURCE，并以 fd 3 实测锁入口。"""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="legado-node-flock-")
        root = Path(cls.tmp.name)
        inc = root / "include"
        inc.mkdir()
        (inc / "node.h").write_text(
            "#pragma once\nnamespace node {\nint Start(int argc, char* argv[]);\n}\n",
            encoding="utf-8",
        )
        cli = root / "cli.cc"
        cli.write_text(CLI_SOURCE, encoding="utf-8")
        stub = root / "stub_node.cc"
        stub.write_text(STUB_NODE_SOURCE, encoding="utf-8")
        exe = root / "cli"
        cmd = list(CXX or []) + [
            "-std=c++20", "-Wall", "-Wextra", "-I", str(inc),
            str(cli), str(stub), "-o", str(exe),
        ]
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode != 0:
            raise RuntimeError(
                "编译 CLI_SOURCE 失败: " + " ".join(cmd) + "\n" + proc.stdout + proc.stderr
            )
        cls.exe = exe

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def _run(self, args: list[str], pass_fds: tuple[int, ...] = (), env: dict | None = None):
        full_env = os.environ.copy()
        if env:
            full_env.update(env)
        return subprocess.run(
            [str(self.exe), *args],
            pass_fds=pass_fds,
            env=full_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def test_unlocked_regular_file_returns_zero(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "lock")
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                with _fd_as_three(fd):
                    result = self._run(["--legado-lock-fd"], pass_fds=(3,))
                self.assertEqual(result.returncode, 0, result.stderr)
            finally:
                os.close(fd)

    def test_contended_lock_returns_one(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "lock")
            holder = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            other = os.open(path, os.O_RDWR)
            try:
                fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
                with _fd_as_three(other):
                    result = self._run(["--legado-lock-fd"], pass_fds=(3,))
                self.assertEqual(result.returncode, 1, result.stderr)
            finally:
                os.close(other)
                os.close(holder)

    def test_duplicated_holder_keeps_parent_lock(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "lock")
            holder = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
                with _fd_as_three(holder):
                    result = self._run(["--legado-lock-fd"], pass_fds=(3,))
                self.assertEqual(result.returncode, 0, result.stderr)
                # 子进程退出后，父进程 holder 的同一 open file description 仍持锁。
                probe = os.open(path, os.O_RDWR)
                try:
                    with self.assertRaises(OSError) as ctx:
                        fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    self.assertIn(ctx.exception.errno, (errno.EAGAIN, errno.EWOULDBLOCK))
                finally:
                    os.close(probe)
            finally:
                os.close(holder)

    def test_missing_fd_returns_two(self):
        result = self._run(["--legado-lock-fd"])
        self.assertEqual(result.returncode, 2, result.stderr)

    def test_directory_returns_two(self):
        with tempfile.TemporaryDirectory() as d:
            fd = os.open(d, os.O_RDONLY)
            try:
                with _fd_as_three(fd):
                    result = self._run(["--legado-lock-fd"], pass_fds=(3,))
                self.assertEqual(result.returncode, 2, result.stderr)
            finally:
                os.close(fd)

    def test_pipe_returns_two(self):
        rfd, wfd = os.pipe()
        try:
            with _fd_as_three(rfd):
                result = self._run(["--legado-lock-fd"], pass_fds=(3,))
            self.assertEqual(result.returncode, 2, result.stderr)
        finally:
            os.close(rfd)
            os.close(wfd)

    def test_flag_with_extra_arguments_returns_two_without_node_start(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "node.log")
            for extra in (["3"], ["x"], ["--legado-lock-fd"]):
                result = self._run(
                    ["--legado-lock-fd", *extra], env={"STUB_NODE_LOG": log}
                )
                self.assertEqual(result.returncode, 2, f"extra={extra}: {result.stderr}")
                self.assertFalse(
                    os.path.exists(log), f"不应调用 node::Start: extra={extra}"
                )

    def test_normal_commands_forward_to_node_start(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "node.log")
            result = self._run(
                ["script.js", "--flag", "value"], env={"STUB_NODE_LOG": log}
            )
            self.assertEqual(result.returncode, 42, result.stderr)
            text = Path(log).read_text(encoding="utf-8")
            self.assertIn("argc=4\n", text)
            self.assertIn("argv[1]=script.js\n", text)
            self.assertIn("argv[2]=--flag\n", text)
            self.assertIn("argv[3]=value\n", text)

    def test_no_args_and_similar_flag_go_to_node_start(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "node.log")
            no_args = self._run([], env={"STUB_NODE_LOG": log})
            self.assertEqual(no_args.returncode, 42, no_args.stderr)
            self.assertIn("argc=1\n", Path(log).read_text(encoding="utf-8"))
            os.remove(log)
            similar = self._run(
                ["--legado-lock-fd=3"], env={"STUB_NODE_LOG": log}
            )
            self.assertEqual(similar.returncode, 42, similar.stderr)
            text = Path(log).read_text(encoding="utf-8")
            self.assertIn("argc=2\n", text)
            self.assertIn("argv[1]=--legado-lock-fd=3\n", text)


if __name__ == "__main__":
    unittest.main()
