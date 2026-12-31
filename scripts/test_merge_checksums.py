import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("merge_checksums.py")
H1 = "a" * 64
H2 = "b" * 64
H3 = "c" * 64


class MergeChecksumsTest(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.root = Path(self.temp_dir.name)
        self.output = self.root / "merged" / "SHA256SUMS.txt"

    def write_sums(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def run_merge(self, *inputs, output=None):
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPT),
                "--output",
                str(output or self.output),
                *map(str, inputs),
            ],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_merges_sorts_and_deduplicates(self):
        first = self.write_sums(
            "android.txt",
            f"{H2}  legado-cross-windows-x64.zip\n"
            f"{H1}  legado-cross-android.apk\n",
        )
        second = self.write_sums(
            "macos.txt",
            f"{H1.upper()}  legado-cross-android.apk\n"
            f"{H3}  legado-cross-macos-universal.zip\n",
        )
        result = self.run_merge(first, second)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.output.read_text(encoding="utf-8"),
            f"{H1}  legado-cross-android.apk\n"
            f"{H3}  legado-cross-macos-universal.zip\n"
            f"{H2}  legado-cross-windows-x64.zip\n",
        )

    def test_ignores_blank_lines_and_accepts_binary_marker(self):
        source = self.write_sums(
            "sums.txt",
            f"\n{H1}  a.zip\n{H2} *b.zip\n\n",
        )
        result = self.run_merge(source)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.output.read_text(encoding="utf-8"),
            f"{H1}  a.zip\n{H2}  b.zip\n",
        )

    def test_rejects_conflicting_hashes(self):
        first = self.write_sums("a.txt", f"{H1}  asset.zip\n")
        second = self.write_sums("b.txt", f"{H2}  asset.zip\n")
        result = self.run_merge(first, second)
        self.assertEqual(result.returncode, 1)
        self.assertIn("asset.zip", result.stderr)
        self.assertIn(H1, result.stderr)
        self.assertIn(H2, result.stderr)
        self.assertFalse(self.output.exists())
        self.assertFalse(self.output.parent.exists())

    def test_rejects_conflicting_duplicates_in_one_file(self):
        source = self.write_sums(
            "a.txt", f"{H1}  asset.zip\n{H2}  asset.zip\n"
        )
        result = self.run_merge(source)
        self.assertEqual(result.returncode, 1)
        self.assertIn("asset.zip", result.stderr)
        self.assertFalse(self.output.exists())

    def test_rejects_missing_input(self):
        valid = self.write_sums("a.txt", f"{H1}  a.zip\n")
        missing = self.root / "missing.txt"
        result = self.run_merge(valid, missing)
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing.txt", result.stderr)
        self.assertFalse(self.output.exists())

    def test_rejects_malformed_line_and_asset_paths(self):
        bad = self.write_sums("bad.txt", "not a checksum\n")
        result = self.run_merge(bad)
        self.assertEqual(result.returncode, 1)
        self.assertIn("invalid checksum line", result.stderr)
        self.assertFalse(self.output.exists())

        unsafe = self.write_sums("path.txt", f"{H1}  ../asset.zip\n")
        result = self.run_merge(unsafe)
        self.assertEqual(result.returncode, 1)
        self.assertIn("invalid asset name", result.stderr)
        self.assertFalse(self.output.exists())

    def test_rejects_empty_input(self):
        empty = self.write_sums("empty.txt", "\n\n")
        result = self.run_merge(empty)
        self.assertEqual(result.returncode, 1)
        self.assertIn("no checksum entries", result.stderr)
        self.assertFalse(self.output.exists())

    def test_refuses_existing_output(self):
        self.output.parent.mkdir(parents=True)
        self.output.write_text("keep", encoding="utf-8")
        source = self.write_sums("a.txt", f"{H1}  a.zip\n")
        result = self.run_merge(source)
        self.assertEqual(result.returncode, 1)
        self.assertIn("already exists", result.stderr)
        self.assertEqual(self.output.read_text(encoding="utf-8"), "keep")

    def test_help(self):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("--output", result.stdout)
        self.assertIn("INPUT", result.stdout)


if __name__ == "__main__":
    unittest.main()
