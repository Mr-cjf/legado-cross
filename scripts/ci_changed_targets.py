#!/usr/bin/env python3
"""Select Android, Windows, Linux and macOS packaging jobs from two push commit IDs."""

import argparse
import re
import subprocess


TARGET_NAMES = ("android", "windows", "linux", "macos")

SHARED_FILES = {
    b".gitattributes",
    b".gitmodules",
    b".github/workflows/ci.yml",
    b"apps/reader/.metadata",
    b"apps/reader/l10n.yaml",
    b"apps/reader/pubspec.lock",
    b"apps/reader/pubspec.yaml",
    b"scripts/ci_changed_targets.py",
}
SHARED_DIRS = (b"apps/reader/assets/", b"apps/reader/lib/", b"packages/")
ANDROID_FILES = {
    b".github/workflows/android-signing.yml",
    b"scripts/build.sh",
    b"scripts/check_android_artifact.py",
    b"scripts/compare_android_signers.py",
}
ANDROID_DIRS = (b"apps/reader/android/", b"scripts/dsh/android_node/")
WINDOWS_FILES = {
    b"scripts/build.ps1",
    b"scripts/merge_checksums.py",
    b"scripts/package_windows.py",
}
WINDOWS_DIRS = (b"apps/reader/windows/",)
# 桌面发行脚本与平台工程：Linux/macOS release 作业使用 scripts/build.sh。
LINUX_FILES = {
    b"scripts/build.sh",
    b"scripts/merge_checksums.py",
    b"scripts/package_linux.py",
}
LINUX_DIRS = (b"apps/reader/linux/",)
MACOS_FILES = {
    b"scripts/build.sh",
    b"scripts/merge_checksums.py",
    b"scripts/package_macos.py",
}
MACOS_DIRS = (b"apps/reader/macos/",)
NON_PACKAGING_DIRS = {b"docs", b"test", b"tests", b"test_driver", b"androidTest"}


def git(*args, input_data=None, check=True):
    return subprocess.run(
        ["git", *args], input=input_data, capture_output=True, check=check
    )


def changed_paths(before: str, after: str) -> list[bytes]:
    object_format = git("rev-parse", "--show-object-format").stdout.strip()
    sha_length = {b"sha1": 40, b"sha256": 64}[object_format]
    for label, value in (("BEFORE", before), ("AFTER", after)):
        if len(value) != sha_length or not re.fullmatch(r"[0-9a-fA-F]+", value):
            raise ValueError(f"{label} must be a full {sha_length}-digit Git SHA")

    before, after = before.lower(), after.lower()
    if git("cat-file", "-t", after, check=False).stdout != b"commit\n":
        raise ValueError(f"AFTER commit {after} is unavailable in the checkout")

    after_tree = f"{after}^{{tree}}"
    if before == "0" * sha_length:
        empty_tree = git("hash-object", "-t", "tree", "--stdin", input_data=b"")
        before_tree = empty_tree.stdout.decode("ascii").strip()
    else:
        if git("cat-file", "-t", before, check=False).stdout != b"commit\n":
            fetched = git(
                "fetch", "--no-tags", "--no-write-fetch-head", "--refmap=",
                "--no-recurse-submodules", "origin", before, check=False,
            )
            if git("cat-file", "-t", before, check=False).stdout != b"commit\n":
                detail = fetched.stderr.decode(errors="replace").strip()
                message = f"BEFORE commit {before} is unavailable after fetching from origin"
                raise ValueError(f"{message}\n{detail}" if detail else message)
        before_tree = f"{before}^{{tree}}"

    result = git(
        "diff", "--no-ext-diff", "--no-relative", "--ignore-submodules=none",
        "--no-renames", "--name-only", "-z",
        before_tree, after_tree, "--",
    )
    return result.stdout.split(b"\0")


def packaging_targets(paths: list[bytes]) -> dict[str, bool]:
    targets = dict.fromkeys(TARGET_NAMES, False)
    for path in paths:
        *directories, name = path.split(b"/")
        if (
            NON_PACKAGING_DIRS.intersection(directories)
            or name.endswith((b".md", b".rst", b".adoc", b"_test.dart"))
            or (name.startswith(b"test_") and name.endswith(b".py"))
        ):
            continue
        if path in SHARED_FILES or path.startswith(SHARED_DIRS):
            return dict.fromkeys(TARGET_NAMES, True)
        targets["android"] |= path in ANDROID_FILES or path.startswith(ANDROID_DIRS)
        targets["windows"] |= path in WINDOWS_FILES or path.startswith(WINDOWS_DIRS)
        targets["linux"] |= path in LINUX_FILES or path.startswith(LINUX_DIRS)
        targets["macos"] |= path in MACOS_FILES or path.startswith(MACOS_DIRS)
    return targets


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("BEFORE", help="full push baseline SHA, or all zeros for the first push")
    parser.add_argument("AFTER", help="full push head SHA present in the checkout")
    args = parser.parse_args()
    try:
        targets = packaging_targets(changed_paths(args.BEFORE, args.AFTER))
    except subprocess.CalledProcessError as error:
        detail = error.stderr.decode(errors="replace").strip()
        parser.exit(1, f"Git {error.cmd[1]} failed ({error.returncode}): {detail}\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")

    for name in TARGET_NAMES:
        print(f"{name}={str(targets[name]).lower()}")


if __name__ == "__main__":
    main()
