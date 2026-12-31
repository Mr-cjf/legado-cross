"""Integration tests using only synthetic Git history and local remotes."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("ci_changed_targets.py")


class ChangedTargetsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.repo = self.directory / "repo"
        self.repo.mkdir()
        self.env = {
            **os.environ,
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0",
        }
        self.git("init", "--quiet", "--template=", "--initial-branch=main", "--object-format=sha1")
        self.base = self.commit()

    def git(self, *args, repo=None, input_data=None, returncode=0):
        result = subprocess.run(
            ["git", "-c", "user.name=CI Test", "-c", "user.email=ci@example.invalid", *args],
            cwd=repo or self.repo, env=self.env, input=input_data,
            capture_output=True, timeout=10,
        )
        self.assertEqual(result.returncode, returncode, result.stderr.decode(errors="replace"))
        return result.stdout.decode("ascii").strip()

    def commit(self):
        self.git("add", "--all")
        return self.commit_index()

    def commit_index(self):
        self.git("commit", "--quiet", "--allow-empty", "-m", "Synthetic change")
        return self.git("rev-parse", "HEAD")

    def write(self, relative_path, contents="fixture\n"):
        path = self.repo / relative_path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding="utf-8")

    def select(self, before, after, *, repo=None):
        return subprocess.run(
            [sys.executable, SCRIPT, before, after], cwd=repo or self.repo,
            env=self.env, capture_output=True, text=True, timeout=10,
        )

    def assert_targets(self, before, after, expected, *, repo=None):
        result = self.select(before, after, repo=repo)
        android, windows = expected
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(result.stdout, f"android={android}\nwindows={windows}\n")

    def test_path_rules(self):
        cases = {
            ("true", "true"): [
                ".gitattributes", ".gitmodules", ".github/workflows/ci.yml",
                "apps/reader/.metadata", "apps/reader/l10n.yaml", "apps/reader/pubspec.yaml",
                "apps/reader/pubspec.lock", "apps/reader/lib/main.dart",
                "apps/reader/assets/dsh/android-dsh-lock.json",
                "apps/reader/assets/dsh/runtime-manifest.json",
                "packages/shared/lib/shared.dart", "scripts/ci_changed_targets.py",
            ],
            ("true", "false"): [
                ".github/workflows/android-signing.yml", "apps/reader/android/build.gradle.kts",
                "scripts/build.sh", "scripts/check_android_artifact.py",
                "scripts/compare_android_signers.py", "scripts/dsh/android_node/build_android_node.py",
                "scripts/dsh/android_node/check_apk.py", "scripts/dsh/android_node/licenses/NOTICE.txt",
            ],
            ("false", "true"): [
                "apps/reader/windows/runner/main.cpp", "scripts/build.ps1", "scripts/package_windows.py",
            ],
            ("false", "false"): [
                "README.md", "docs/design/config.yaml", "apps/reader/android/README.md",
                "apps/reader/test/widget_test.dart", "apps/reader/test_driver/driver.dart",
                "apps/reader/android/app/src/androidTest/test.kt", "packages/shared/test/example.dart",
                "scripts/test_ci_changed_targets.py", "scripts/test_check_android_artifact.py",
                "scripts/dsh/android_node/test_check_apk.py", "updates/preview.json",
                "scripts/dsh/runtime-manifest.json", "apps/reader/linux/CMakeLists.txt",
                "apps/reader/android-extra/build.gradle.kts", "apps/reader/lib_example/main.dart",
            ],
        }
        before = self.base
        for expected, paths in cases.items():
            for path in paths:
                with self.subTest(path=path):
                    self.write(path)
                    after = self.commit()
                    self.assert_targets(before, after, expected)
                    before = after

    def test_multi_commit_push_and_reverted_change(self):
        self.write("apps/reader/android/gradle.properties")
        android = self.commit()
        self.write("apps/reader/windows/runner/main.cpp")
        both = self.commit()
        self.assert_targets(self.base, both, ("true", "true"))
        self.assert_targets(android, both, ("false", "true"))
        (self.repo / "apps/reader/windows/runner/main.cpp").unlink()
        self.assert_targets(android, self.commit(), ("false", "false"))

    def test_merge_and_divergent_push_compare_endpoint_trees(self):
        self.git("switch", "--quiet", "-c", "feature")
        self.write("apps/reader/windows/runner/main.cpp")
        feature = self.commit()
        self.git("switch", "--quiet", "main")
        self.write("apps/reader/android/gradle.properties")
        main = self.commit()
        self.git("merge", "--quiet", "--no-ff", "--no-edit", "feature")
        merged = self.git("rev-parse", "HEAD")
        self.assert_targets(main, merged, ("false", "true"))
        self.assert_targets(feature, merged, ("true", "false"))
        self.assert_targets(main, feature, ("true", "true"))

    def test_deletion_and_cross_target_rename(self):
        android_path = "apps/reader/android/fixture.txt"
        windows_path = "apps/reader/windows/fixture.txt"
        self.write(android_path)
        android = self.commit()
        self.write(windows_path)
        (self.repo / android_path).unlink()
        windows = self.commit()
        self.assert_targets(android, windows, ("true", "true"))
        (self.repo / windows_path).unlink()
        self.assert_targets(windows, self.commit(), ("false", "true"))

    def test_paths_with_tabs_newlines_and_non_ascii_characters(self):
        blob = self.git("hash-object", "-w", "--stdin", input_data=b"fixture\n")
        paths = [
            "apps/reader/android/空 白\t制表\n换行.kt",
            "docs/synthetic\napps/reader/windows/runner.cpp",
        ]
        records = "".join(f"100644 {blob}\t{path}\0" for path in paths)
        self.git("update-index", "-z", "--index-info", input_data=records.encode("utf-8"))
        self.assert_targets(self.base, self.commit_index(), ("true", "false"))

    def test_first_push_uses_empty_tree_and_ignores_working_copy(self):
        self.write("docs/notes.md")
        docs = self.commit()
        self.assert_targets("0" * 40, docs, ("false", "false"))
        self.write("apps/reader/windows/runner/main.cpp")
        windows = self.commit()
        self.write("apps/reader/lib/main.dart")
        self.assert_targets("0" * 40, windows, ("false", "true"))

    def test_fetches_missing_before_from_local_origin_by_sha(self):
        self.write("apps/reader/android/gradle.properties")
        before = self.commit()
        self.write("apps/reader/windows/runner/main.cpp")
        after = self.commit()
        clone = self.directory / "checkout"
        self.git("clone", "--quiet", "--depth=1", self.repo.as_uri(), str(clone))
        self.assertEqual(self.git("rev-list", "--count", "HEAD", repo=clone), "1")
        self.git("cat-file", "-t", before, repo=clone, returncode=128)
        refs = self.git("show-ref", repo=clone)
        self.assert_targets(before, after, ("false", "true"), repo=clone)
        self.assertEqual(self.git("cat-file", "-t", before, repo=clone), "commit")
        self.assertEqual(self.git("show-ref", repo=clone), refs)
        self.assertFalse((clone / ".git/FETCH_HEAD").exists())

    def test_missing_or_invalid_commit_fails_without_outputs(self):
        self.git("remote", "add", "origin", self.repo.as_uri())
        cases = [
            ("f" * 40, self.base, "BEFORE commit " + "f" * 40 + " is unavailable after fetching from origin"),
            (self.base, "f" * 40, "AFTER commit " + "f" * 40 + " is unavailable in the checkout"),
            ("main", self.base, "BEFORE must be a full 40-digit Git SHA"),
            (self.base, "0" * 40, "AFTER commit " + "0" * 40 + " is unavailable in the checkout"),
        ]
        for before, after, message in cases:
            with self.subTest(before=before, after=after):
                result = self.select(before, after)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertIn(message, result.stderr)


if __name__ == "__main__":
    unittest.main()
