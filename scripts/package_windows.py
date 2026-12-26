#!/usr/bin/env python3
"""Package a completed Flutter Windows x64 Release using the standard library."""

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import tempfile
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


ARCHIVE_NAME = "legado-cross-windows-x64.zip"
CHECKSUM_NAME = "SHA256SUMS.txt"
REQUIRED_FILES = {
    "legado_cross.exe",
    "flutter_windows.dll",
    "dartjni.dll",
    "data/app.so",
    "data/icudtl.dat",
    "data/flutter_assets/AssetManifest.bin",
}
ROOT_FILES = {"legado_cross.exe", "native_assets.json", "license", "third_party_notices.md"}
EXCLUDED_NAMES = {
    "agent_store", "appdata", "cache", "crashdumps", "debug", "diagnostics",
    "dsh_home", "fixtures", "local-storage", "local_storage", "logs", "node_modules", "reader_store",
    "secrets", "sessions", "test", "test_data", "testdata", "tests", "userdata",
    "user_data", "key.properties", "local.properties", "shared_preferences.json",
}
EXCLUDED_SUFFIXES = {
    ".bak", ".db", ".dump", ".dmp", ".etl", ".hive", ".jks", ".jsonl", ".key",
    ".keystore", ".ldb", ".lnk", ".local", ".log", ".p12", ".pdb", ".pem", ".pfx",
    ".sqlite", ".sqlite3", ".tmp", ".trace", ".url",
}
EXCLUDED_STEM = re.compile(
    r"^(?:book[-_ ]?sources?|sources|cookies|drafts|tokens|config\.v\d+|"
    r"mobile-pairing|model-credentials|runtime-state|diagnostics?|crash[-_ ]?reports?)"
    r"(?:[._ -]|$)"
)
WINDOWS_UNSAFE_NAME = re.compile(
    r'[\x00-\x1f<>:"/\\|?*]|[. ]$|^(?:con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³])(?:\.|$)',
    re.IGNORECASE,
)
BOOK_SOURCE_KEYS = {"booksourceurl", "booksourcename"}
LOCAL_FILE_VARIANT = re.compile(r"\.(?:db|sqlite3?)-(?:shm|wal|journal)$|\.log\.[0-9]+$")
TEST_NAME = re.compile(r"(?:^|[._-])tests?(?:[._-]|$)")


def is_link(info):
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
    )


def collect_files(directory, prefix=""):
    seen_names = set()
    for path in sorted(directory.iterdir()):
        name = path.name.casefold()
        if (
            name.startswith(".")
            or name in EXCLUDED_NAMES
            or path.suffix.lower() in EXCLUDED_SUFFIXES
            or LOCAL_FILE_VARIANT.search(name)
            or TEST_NAME.search(name)
            or EXCLUDED_STEM.match(name)
            or WINDOWS_UNSAFE_NAME.search(path.name)
        ):
            continue

        info = path.lstat()
        if is_link(info):
            continue
        is_directory = stat.S_ISDIR(info.st_mode)
        if not prefix:
            if is_directory and name != "data":
                continue
            if not is_directory and name not in ROOT_FILES and not name.endswith(".dll"):
                continue
        if not is_directory and (not stat.S_ISREG(info.st_mode) or info.st_nlink > 1):
            continue
        if name in seen_names:
            raise ValueError(f"Windows filename collision in {prefix or 'Release'}: {path.name}")
        seen_names.add(name)

        member = prefix + path.name
        if is_directory:
            yield from collect_files(path, member + "/")
        else:
            yield member, path, info


def check_json_object(pairs):
    if any(key.casefold() in BOOK_SOURCE_KEYS for key, _ in pairs):
        raise ValueError("Book source JSON is excluded")


def is_runtime_json(payload):
    try:
        json.loads(payload, object_pairs_hook=check_json_object)
    except (ValueError, RecursionError):
        return False
    return True


def write_archive(target, files):
    with ZipFile(target, "x") as archive:
        for member, path, expected in files:
            with path.open("rb") as source:
                actual = os.fstat(source.fileno())
                if not os.path.samestat(expected, actual) or actual.st_nlink > 1:
                    raise ValueError(f"Release file changed while packaging: {member}")
                entry = ZipInfo(member)
                entry.compress_type = ZIP_DEFLATED
                entry.file_size = actual.st_size
                if path.suffix.lower() == ".json":
                    payload = source.read()
                    if is_runtime_json(payload):
                        archive.writestr(entry, payload)
                else:
                    with archive.open(entry, "w") as destination:
                        shutil.copyfileobj(source, destination)


def publish_new(source, destination):
    # Windows rename and POSIX link both fail if the destination already exists.
    if os.name == "nt":
        source.rename(destination)
    else:
        os.link(source, destination)


def package(release_dir, output):
    release_info = release_dir.lstat()
    if is_link(release_info) or not stat.S_ISDIR(release_info.st_mode):
        raise ValueError("Release input must be a real directory")
    release_dir = release_dir.resolve(strict=True)

    if os.path.lexists(output) and is_link(output.lstat()):
        raise ValueError("Output directory must not be a link")
    output = output.resolve()
    if output == release_dir or release_dir in output.parents:
        raise ValueError("Output directory must be outside the Release directory")

    archive_path = output / ARCHIVE_NAME
    checksum_path = output / CHECKSUM_NAME
    for destination in (archive_path, checksum_path):
        if os.path.lexists(destination):
            raise FileExistsError(f"Output already exists: {destination}")

    files = list(collect_files(release_dir))
    missing = REQUIRED_FILES - {name for name, _, info in files if info.st_size > 0}
    if missing:
        raise ValueError(f"Missing or empty required Release files: {', '.join(sorted(missing))}")

    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".legado-package-", dir=output) as staging:
        archive = Path(staging) / ARCHIVE_NAME
        checksum = Path(staging) / CHECKSUM_NAME
        write_archive(archive, files)
        digest = hashlib.sha256()
        with archive.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(block)
        checksum.write_bytes(f"{digest.hexdigest()}  {ARCHIVE_NAME}\n".encode("ascii"))

        publish_new(archive, archive_path)
        try:
            publish_new(checksum, checksum_path)
        except OSError:
            archive_path.unlink()
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release-dir", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        package(args.release_dir, args.output)
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(args.output / ARCHIVE_NAME)
    print(args.output / CHECKSUM_NAME)


if __name__ == "__main__":
    main()
