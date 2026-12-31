#!/usr/bin/env python3
"""Package a completed Flutter macOS Release app bundle into a zip archive."""

import argparse
import hashlib
import os
import posixpath
import shutil
import stat
import tempfile
from pathlib import Path
from typing import NamedTuple
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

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

ARCHIVE_NAME = "legado-cross-macos-universal.zip"
CHECKSUM_NAME = "SHA256SUMS.txt"
APP_EXECUTABLE_PREFIX = "Contents/MacOS/"
REQUIRED_FILES = frozenset(
    {
        "Contents/Info.plist",
        "Contents/MacOS/legado_cross",
    }
)
REQUIRED_ALTERNATIVES = (
    (
        "App framework binary",
        (
            "Contents/Frameworks/App.framework/Versions/A/App",
            "Contents/Frameworks/App.framework/App",
        ),
    ),
    (
        "Flutter assets manifest",
        (
            "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/AssetManifest.bin",
            "Contents/Frameworks/App.framework/Resources/flutter_assets/AssetManifest.bin",
            "Contents/Resources/flutter_assets/AssetManifest.bin",
        ),
    ),
    (
        "FlutterMacOS framework binary",
        (
            "Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS",
            "Contents/Frameworks/FlutterMacOS.framework/FlutterMacOS",
        ),
    ),
)
ZIP_TIMESTAMP = (1980, 1, 1, 0, 0, 0)
ZIP_UNIX_SYSTEM = 3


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
            f"Symlink in app bundle must be relative: {relative} -> {target}"
        )
    resolved = posixpath.normpath(
        posixpath.join(posixpath.dirname(relative), normalized)
    )
    if resolved in {".", ".."} or resolved.startswith("../"):
        raise ValueError(f"Symlink escapes app bundle: {relative} -> {target}")


def file_mode(relative: str, info: os.stat_result) -> int:
    permissions = stat.S_IMODE(info.st_mode)
    if relative.startswith(APP_EXECUTABLE_PREFIX) and not permissions & 0o111:
        permissions |= 0o111
    return (stat.S_IFREG | permissions) & 0xFFFF


def collect_entries(
    app_dir: Path, app_name: str, relative: str, entries: list[Entry]
) -> None:
    directory = app_dir / relative if relative else app_dir
    children = sorted(
        directory.iterdir(), key=lambda child: (child.name.casefold(), child.name)
    )
    seen: set[str] = set()
    for child in children:
        name = child.name
        folded = name.casefold()
        if folded in seen:
            raise ValueError(f"Case-colliding names in app bundle: {name}")
        seen.add(folded)
        if "\\" in name or "\x00" in name:
            raise ValueError(f"Unsupported file name in app bundle: {name}")
        if is_excluded(name):
            continue
        child_relative = f"{relative}/{name}" if relative else name
        info = child.lstat()
        if is_link(info):
            if not child.is_symlink():
                raise ValueError(
                    f"Unsupported link in app bundle: {child_relative}"
                )
            target = os.readlink(child)
            validate_link_target(child_relative, target)
            entries.append(
                Entry(
                    "symlink",
                    f"{app_name}/{child_relative}",
                    child_relative,
                    child,
                    info,
                )
            )
        elif stat.S_ISDIR(info.st_mode):
            collect_entries(app_dir, app_name, child_relative, entries)
        elif stat.S_ISREG(info.st_mode):
            entries.append(
                Entry(
                    "file",
                    f"{app_name}/{child_relative}",
                    child_relative,
                    child,
                    info,
                )
            )
        else:
            raise ValueError(
                f"Unsupported file type in app bundle: {child_relative}"
            )


def validate_required(entries: list[Entry]) -> None:
    present = {
        entry.relative
        for entry in entries
        if entry.kind == "file" and entry.info.st_size > 0
    }
    missing = [
        name for name in sorted(REQUIRED_FILES) if name not in present
    ]
    for label, alternatives in REQUIRED_ALTERNATIVES:
        if not any(candidate in present for candidate in alternatives):
            missing.append(f"{label} ({' or '.join(alternatives)})")
    if missing:
        raise ValueError(
            f"Missing or empty required app files: {', '.join(missing)}"
        )


def make_entry(member: str) -> ZipInfo:
    entry = ZipInfo(member, date_time=ZIP_TIMESTAMP)
    entry.create_system = ZIP_UNIX_SYSTEM
    entry.compress_type = ZIP_DEFLATED
    return entry


def write_archive(target: Path, entries: list[Entry]) -> None:
    with ZipFile(target, "x") as archive:
        for entry in entries:
            if entry.kind == "symlink":
                link_target = os.readlink(entry.path)
                current = entry.path.lstat()
                if not is_link(current) or os.readlink(entry.path) != link_target:
                    raise ValueError(
                        f"Symlink changed during packaging: {entry.relative}"
                    )
                validate_link_target(entry.relative, link_target)
                info = make_entry(entry.member)
                info.external_attr = ((stat.S_IFLNK | 0o777) & 0xFFFF) << 16
                archive.writestr(info, link_target.encode("utf-8"))
                continue

            info = make_entry(entry.member)
            info.external_attr = file_mode(entry.relative, entry.info) << 16
            info.file_size = entry.info.st_size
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
                with archive.open(info, "w") as output:
                    output.write(payload)
                continue
            with entry.path.open("rb") as source:
                actual = os.fstat(source.fileno())
                if not os.path.samestat(entry.info, actual):
                    raise ValueError(
                        f"File changed during packaging: {entry.relative}"
                    )
                with archive.open(info, "w") as output:
                    shutil.copyfileobj(source, output)


def publish_new(source: Path, destination: Path) -> None:
    if os.name == "nt":
        source.rename(destination)
    else:
        os.link(source, destination)


def locate_app(release_dir: Path) -> tuple[Path, str]:
    info = release_dir.lstat()
    if is_link(info):
        raise ValueError("Release input must not be a link")
    if not stat.S_ISDIR(info.st_mode):
        raise ValueError("Release input must be a directory")
    resolved = release_dir.resolve(strict=True)
    if resolved.name.endswith(".app"):
        app = resolved
    else:
        apps = sorted(
            (
                child
                for child in resolved.iterdir()
                if child.name.endswith(".app")
            ),
            key=lambda child: child.name,
        )
        if len(apps) != 1:
            raise ValueError(
                "Expected exactly one .app bundle in Release directory, "
                f"found {len(apps)}"
            )
        app = apps[0]
    app_info = app.lstat()
    if is_link(app_info) or not stat.S_ISDIR(app_info.st_mode):
        raise ValueError(f"macOS app bundle must be a real directory: {app}")
    if app.name == ".app":
        raise ValueError("Invalid macOS app bundle name: .app")
    return app, app.name


def package(release_dir: Path, output: Path) -> None:
    app, app_name = locate_app(release_dir)
    release_root = release_dir.resolve(strict=True)
    if os.path.lexists(output):
        out_info = output.lstat()
        if is_link(out_info) or not stat.S_ISDIR(out_info.st_mode):
            raise ValueError("Output path must not be a link or a file")
    output = output.resolve()
    if (
        output == release_root
        or release_root in output.parents
        or output == app
        or app in output.parents
    ):
        raise ValueError("Output directory must be outside the Release directory")
    archive_path = output / ARCHIVE_NAME
    checksum_path = output / CHECKSUM_NAME
    for destination in (archive_path, checksum_path):
        if os.path.lexists(destination):
            raise FileExistsError(f"Output already exists: {destination}")

    entries: list[Entry] = []
    collect_entries(app, app_name, "", entries)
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
