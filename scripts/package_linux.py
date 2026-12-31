#!/usr/bin/env python3
"""Package a completed Flutter Linux Release bundle into a tar.gz archive."""

import argparse
import gzip
import hashlib
import io
import os
import posixpath
import stat
import tarfile
import tempfile
from pathlib import Path
from typing import NamedTuple

if __package__:
    from .package_windows import (
        EXCLUDED_NAMES,
        EXCLUDED_STEM,
        EXCLUDED_SUFFIXES,
        LOCAL_FILE_VARIANT,
        TEST_NAME,
        is_runtime_json,
    )
else:
    from package_windows import (
        EXCLUDED_NAMES,
        EXCLUDED_STEM,
        EXCLUDED_SUFFIXES,
        LOCAL_FILE_VARIANT,
        TEST_NAME,
        is_runtime_json,
    )

ARCHIVE_NAME = "legado-cross-linux-x64.tar.gz"
CHECKSUM_NAME = "SHA256SUMS.txt"
RUNNER_NAME = "legado_cross"
ROOT_FILES = {
    "legado_cross",
    "app_icon.png",
    "license",
    "third_party_notices.md",
    "LICENSE",
    "THIRD_PARTY_NOTICES.md",
}
ROOT_DIRS = {"data", "lib", "share"}
REQUIRED_FILES = frozenset(
    {
        "legado_cross",
        "lib/libflutter_linux_gtk.so",
        "lib/libapp.so",
        "data/icudtl.dat",
        "data/flutter_assets/AssetManifest.bin",
    }
)


class Entry(NamedTuple):
    kind: str
    member: str
    relative: str
    path: Path
    info: os.stat_result


def is_link(info: os.stat_result) -> bool:
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0)
        & getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0)
    )


def is_excluded(name: str) -> bool:
    folded = name.casefold()
    if name.startswith(".") or folded in EXCLUDED_NAMES:
        return True
    if any(folded.endswith(suffix) for suffix in EXCLUDED_SUFFIXES):
        return True
    if LOCAL_FILE_VARIANT.search(folded) or TEST_NAME.search(folded):
        return True
    return EXCLUDED_STEM.match(folded) is not None


def validate_link_target(relative: str, target: str) -> None:
    normalized = target.replace("\\", "/")
    if (
        not normalized
        or normalized.startswith("/")
        or (len(normalized) >= 2 and normalized[1] == ":")
    ):
        raise ValueError(
            f"Symlink in Release bundle must be relative: {relative} -> {target}"
        )
    resolved = posixpath.normpath(
        posixpath.join(posixpath.dirname(relative), normalized)
    )
    if resolved in {".", ".."} or resolved.startswith("../"):
        raise ValueError(f"Symlink escapes Release bundle: {relative} -> {target}")


def file_mode(relative: str, info: os.stat_result) -> int:
    permissions = stat.S_IMODE(info.st_mode)
    if relative == RUNNER_NAME and not permissions & 0o111:
        permissions |= 0o111
    return permissions


def collect_entries(bundle: Path, relative: str, entries: list[Entry]) -> None:
    directory = bundle / relative if relative else bundle
    children = sorted(
        directory.iterdir(), key=lambda child: (child.name.casefold(), child.name)
    )
    seen: set[str] = set()
    for child in children:
        name = child.name
        folded = name.casefold()
        if folded in seen:
            raise ValueError(f"Case-colliding names in Release bundle: {name}")
        seen.add(folded)
        if "\\" in name or "\x00" in name:
            raise ValueError(f"Unsupported file name in Release bundle: {name}")
        if is_excluded(name):
            continue
        child_relative = f"{relative}/{name}" if relative else name
        info = child.lstat()
        if is_link(info):
            if not child.is_symlink():
                raise ValueError(
                    f"Unsupported link in Release bundle: {child_relative}"
                )
            if relative == "" and name not in ROOT_FILES and name not in ROOT_DIRS:
                continue
            target = os.readlink(child)
            validate_link_target(child_relative, target)
            entries.append(
                Entry("symlink", child_relative, child_relative, child, info)
            )
        elif stat.S_ISDIR(info.st_mode):
            if relative == "" and name not in ROOT_DIRS:
                continue
            collect_entries(bundle, child_relative, entries)
        elif stat.S_ISREG(info.st_mode):
            if relative == "" and name not in ROOT_FILES:
                continue
            entries.append(
                Entry("file", child_relative, child_relative, child, info)
            )
        else:
            raise ValueError(
                f"Unsupported file type in Release bundle: {child_relative}"
            )


def validate_required(entries: list[Entry]) -> None:
    present = {
        entry.relative
        for entry in entries
        if entry.kind == "file" and entry.info.st_size > 0
    }
    missing = sorted(REQUIRED_FILES - present)
    if missing:
        raise ValueError(
            f"Missing or empty required Release files: {', '.join(missing)}"
        )


def write_archive(target: Path, entries: list[Entry]) -> None:
    with target.open("xb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
            with tarfile.open(
                fileobj=compressed, mode="w", format=tarfile.GNU_FORMAT
            ) as archive:
                for entry in entries:
                    info = tarfile.TarInfo(entry.member)
                    info.mtime = 0
                    info.uid = 0
                    info.gid = 0
                    info.uname = ""
                    info.gname = ""
                    if entry.kind == "symlink":
                        link_target = os.readlink(entry.path)
                        current = entry.path.lstat()
                        if not is_link(current) or os.readlink(entry.path) != link_target:
                            raise ValueError(
                                f"Symlink changed during packaging: {entry.relative}"
                            )
                        validate_link_target(entry.relative, link_target)
                        info.type = tarfile.SYMTYPE
                        info.linkname = link_target
                        info.mode = 0o777
                        archive.addfile(info)
                        continue

                    info.type = tarfile.REGTYPE
                    info.mode = file_mode(entry.relative, entry.info)
                    info.size = entry.info.st_size
                    if entry.path.suffix.lower() == ".json":
                        payload = entry.path.read_bytes()
                        current = entry.path.lstat()
                        if (
                            not os.path.samestat(entry.info, current)
                            or current.st_size != len(payload)
                        ):
                            raise ValueError(
                                f"File changed during packaging: {entry.relative}"
                            )
                        if not is_runtime_json(payload):
                            continue
                        info.size = len(payload)
                        archive.addfile(info, io.BytesIO(payload))
                        continue
                    with entry.path.open("rb") as source:
                        actual = os.fstat(source.fileno())
                        if not os.path.samestat(entry.info, actual):
                            raise ValueError(
                                f"File changed during packaging: {entry.relative}"
                            )
                        archive.addfile(info, source)


def publish_new(source: Path, destination: Path) -> None:
    if os.name == "nt":
        source.rename(destination)
    else:
        os.link(source, destination)


def package(release_dir: Path, output: Path) -> None:
    info = release_dir.lstat()
    if is_link(info):
        raise ValueError("Release input must not be a link")
    if not stat.S_ISDIR(info.st_mode):
        raise ValueError("Release input must be a directory")
    release_root = release_dir.resolve(strict=True)
    if os.path.lexists(output):
        out_info = output.lstat()
        if is_link(out_info) or not stat.S_ISDIR(out_info.st_mode):
            raise ValueError("Output path must not be a link or a file")
    output = output.resolve()
    if output == release_root or release_root in output.parents:
        raise ValueError("Output directory must be outside the Release directory")
    archive_path = output / ARCHIVE_NAME
    checksum_path = output / CHECKSUM_NAME
    for destination in (archive_path, checksum_path):
        if os.path.lexists(destination):
            raise FileExistsError(f"Output already exists: {destination}")

    entries: list[Entry] = []
    collect_entries(release_root, "", entries)
    validate_required(entries)

    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".legado-package-", dir=output) as staging:
        staged_archive = Path(staging) / ARCHIVE_NAME
        write_archive(staged_archive, entries)
        digest = hashlib.sha256()
        with staged_archive.open("rb") as data:
            for chunk in iter(lambda: data.read(1024 * 1024), b""):
                digest.update(chunk)
        staged_checksum = Path(staging) / CHECKSUM_NAME
        staged_checksum.write_bytes(
            f"{digest.hexdigest()}  {ARCHIVE_NAME}\n".encode("ascii")
        )
        publish_new(staged_archive, archive_path)
        try:
            publish_new(staged_checksum, checksum_path)
        except OSError:
            archive_path.unlink()
            raise


def main() -> int:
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
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
