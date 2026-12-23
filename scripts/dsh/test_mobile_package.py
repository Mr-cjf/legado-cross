#!/usr/bin/env python3
"""离线测试：手机伴侣打包脚本（精确白名单、内容、重复打包、拒绝混入外部文件）。"""

from __future__ import annotations

import os
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

import package_mobile_companion as pkg  # noqa: E402

FIXTURE = {
    "scripts/dsh/mobile_runtime.py": b"# runtime fixture\n",
    "scripts/dsh/mobile_bridge.py": b"# bridge fixture\n",
    "LICENSE": b"MIT fixture\n",
    "docs/android-dsh.md": b"# android fixture\n",
    "THIRD_PARTY_NOTICES.md": b"notices fixture\n",
    # 以下是不应进入包内的其它文件
    "scripts/dsh/test_mobile_bridge.py": b"# should not be packed\n",
    "scripts/dsh/mobile_interop_smoke.py": b"# should not be packed\n",
    "docs/other.md": b"# other\n",
    "README.md": b"# readme\n",
    "build/old.zip": b"stale\n",
}

EXPECTED = [
    "legado-dsh-mobile/mobile_runtime.py",
    "legado-dsh-mobile/mobile_bridge.py",
    "legado-dsh-mobile/LICENSE",
    "legado-dsh-mobile/android-dsh.md",
    "legado-dsh-mobile/THIRD_PARTY_NOTICES.md",
]


class PackageTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.root = self.tmp / "repo"
        for rel, data in FIXTURE.items():
            target = self.root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        self.out = self.tmp / "out" / "legado-dsh-mobile.zip"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_exact_listing_contents_and_metadata(self) -> None:
        members = pkg.build_package(self.root, self.out)
        self.assertEqual(members, EXPECTED)
        with zipfile.ZipFile(self.out, "r") as zf:
            self.assertEqual(zf.namelist(), EXPECTED)
            self.assertEqual(zf.comment, pkg.PACKAGE_MARKER)
            for arcname, rel in [
                ("mobile_runtime.py", "scripts/dsh/mobile_runtime.py"),
                ("mobile_bridge.py", "scripts/dsh/mobile_bridge.py"),
                ("LICENSE", "LICENSE"),
                ("android-dsh.md", "docs/android-dsh.md"),
                ("THIRD_PARTY_NOTICES.md", "THIRD_PARTY_NOTICES.md"),
            ]:
                info = zf.getinfo(f"legado-dsh-mobile/{arcname}")
                self.assertEqual(zf.read(info), FIXTURE[rel])
                self.assertEqual(info.date_time, pkg.FIXED_DATE)
                self.assertEqual(stat.S_IMODE(info.external_attr >> 16), 0o644)
                self.assertEqual(info.create_system, 3)
            names = set(zf.namelist())
            for bad in [
                "legado-dsh-mobile/test_mobile_bridge.py",
                "legado-dsh-mobile/other.md",
                "legado-dsh-mobile/README.md",
                "legado-dsh-mobile/mobile_interop_smoke.py",
                "legado-dsh-mobile/build/old.zip",
            ]:
                self.assertNotIn(bad, names)

    def test_repack_is_identical_and_overwrites_own_package(self) -> None:
        pkg.build_package(self.root, self.out)
        first = self.out.read_bytes()
        pkg.build_package(self.root, self.out)
        second = self.out.read_bytes()
        self.assertEqual(first, second)
        leftovers = sorted(p.name for p in self.out.parent.iterdir())
        self.assertEqual(leftovers, ["legado-dsh-mobile.zip"])

    def test_refuses_foreign_existing_file(self) -> None:
        self.out.parent.mkdir(parents=True, exist_ok=True)
        self.out.write_bytes(b"not our package")
        with self.assertRaises(pkg.PackageError):
            pkg.build_package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), b"not our package")
        self.assertEqual([p.name for p in self.out.parent.iterdir()], [self.out.name])
        # 显式 --force 才允许覆盖
        pkg.build_package(self.root, self.out, force=True)
        with zipfile.ZipFile(self.out, "r") as zf:
            self.assertEqual(zf.comment, pkg.PACKAGE_MARKER)

    def test_refuses_foreign_zip_without_marker(self) -> None:
        self.out.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(self.out, "w") as zf:
            zf.writestr("legado-dsh-mobile/other.txt", "x")
        before = self.out.read_bytes()
        with self.assertRaises(pkg.PackageError):
            pkg.build_package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), before)

    def test_refuses_directory_as_output(self) -> None:
        self.out.mkdir(parents=True)
        with self.assertRaises(pkg.PackageError):
            pkg.build_package(self.root, self.out, force=True)
        self.assertTrue(self.out.is_dir())

    def test_missing_required_file_rejected(self) -> None:
        (self.root / "docs" / "android-dsh.md").unlink()
        with self.assertRaises(pkg.PackageError):
            pkg.build_package(self.root, self.out)
        self.assertFalse(self.out.exists())

    def test_optional_notices_omitted_when_absent(self) -> None:
        (self.root / "THIRD_PARTY_NOTICES.md").unlink()
        members = pkg.build_package(self.root, self.out)
        self.assertEqual(members, EXPECTED[:-1])
        with zipfile.ZipFile(self.out, "r") as zf:
            self.assertEqual(zf.namelist(), EXPECTED[:-1])

    def test_extra_files_added_later_are_not_packed(self) -> None:
        extra = self.root / "scripts" / "dsh" / "mobile_runtime.py.bak"
        extra.write_bytes(b"backup")
        (self.root / "android-dsh.md").write_bytes(b"root level decoy")
        pkg.build_package(self.root, self.out)
        with zipfile.ZipFile(self.out, "r") as zf:
            self.assertEqual(zf.namelist(), EXPECTED)
            self.assertEqual(
                zf.read("legado-dsh-mobile/android-dsh.md"),
                FIXTURE["docs/android-dsh.md"],
            )

    def test_symlink_source_rejected(self) -> None:
        secret = self.tmp / "outside.txt"
        secret.write_bytes(b"external")
        target = self.root / "LICENSE"
        target.unlink()
        try:
            os.symlink(secret, target)
        except (OSError, NotImplementedError):
            self.skipTest("当前环境无法创建符号链接")
        with self.assertRaises(pkg.PackageError):
            pkg.build_package(self.root, self.out)
        self.assertFalse(self.out.exists())

    def test_cli_reports_failure_and_success(self) -> None:
        code = pkg.main(["--output", str(self.out)])
        self.assertEqual(code, 0)
        self.assertTrue(self.out.is_file())
        foreign = self.tmp / "foreign.zip"
        foreign.write_bytes(b"foreign")
        code = pkg.main(["--output", str(foreign)])
        self.assertEqual(code, 1)
        self.assertEqual(foreign.read_bytes(), b"foreign")


class RealRepoPackageTests(unittest.TestCase):
    def test_real_repository_package(self) -> None:
        root = pkg.default_repo_root()
        required_sources = [
            root / "scripts" / "dsh" / "mobile_runtime.py",
            root / "scripts" / "dsh" / "mobile_bridge.py",
            root / "LICENSE",
            root / "docs" / "android-dsh.md",
        ]
        for path in required_sources:
            self.assertTrue(path.is_file(), f"缺少 {path}")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "legado-dsh-mobile.zip"
            members = pkg.build_package(root, out)
            expected = EXPECTED[:4]
            if (root / "THIRD_PARTY_NOTICES.md").exists():
                expected = EXPECTED
            self.assertEqual(members, expected)
            with zipfile.ZipFile(out, "r") as zf:
                self.assertEqual(zf.namelist(), expected)
                self.assertEqual(
                    zf.read("legado-dsh-mobile/mobile_runtime.py"),
                    (root / "scripts" / "dsh" / "mobile_runtime.py").read_bytes(),
                )
                self.assertEqual(
                    zf.read("legado-dsh-mobile/mobile_bridge.py"),
                    (root / "scripts" / "dsh" / "mobile_bridge.py").read_bytes(),
                )
                self.assertEqual(
                    zf.read("legado-dsh-mobile/android-dsh.md"),
                    (root / "docs" / "android-dsh.md").read_bytes(),
                )
                self.assertEqual(
                    zf.read("legado-dsh-mobile/LICENSE"),
                    (root / "LICENSE").read_bytes(),
                )
                for bad in [
                    "legado-dsh-mobile/test_mobile_bridge.py",
                    "legado-dsh-mobile/test_mobile_package.py",
                    "legado-dsh-mobile/package_mobile_companion.py",
                    "legado-dsh-mobile/runtime-manifest.json",
                ]:
                    self.assertNotIn(bad, zf.namelist())


if __name__ == "__main__":
    unittest.main()
