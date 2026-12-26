#!/usr/bin/env python3
"""Validate a release APK and prepare the two Android release attachments."""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path
from typing import Optional


PACKAGE = "dev.example.legado_cross"
APK_NAME = "legado-cross-android.apk"
SUMS_NAME = "SHA256SUMS.txt"
VERSION = re.compile(
    r"(?P<quote>['\"]?)(?P<name>[0-9]+\.[0-9]+\.[0-9]+"
    r"(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)\+(?P<code>[1-9][0-9]{0,9})"
    r"(?P=quote)(?:[ \t]+#.*)?"
)
BADGING = re.compile(r"^package: name='([^']*)' versionCode='([^']*)' versionName='([^']*)'(?: |$)")
SHA256_HEX = r"[0-9a-fA-F]{64}"
CERTIFICATE = re.compile(rf"^Signer #[1-9][0-9]* certificate SHA-256 digest: ({SHA256_HEX})$", re.M)
LOCAL_DIRS = {
    "agent_store", "reader_store", "agent_host", "app_flutter", "data", "local_data",
    "runtime_data", "logs", "databases", "shared_prefs", ".dsh",
}
LOCAL_FILE = re.compile(
    r"^(?:(?:sources|cookies|drafts|tokens|model-credentials|config)\.v[0-9]+\.json(?:\.|$)"
    r"|.*\.(?:db|sqlite3?|log|dump)(?:[-.]|$)|.*\.events\.v[0-9]+\.jsonl$)"
)
FIXTURE = re.compile(r"(?:^|[_.-])(?:fixtures?|testdata|tests?)(?:[_.-]|$)")
DIAGNOSTIC = re.compile(r"(?:^|[_.-])(?:diagnostics?|诊断(?:导出|包)?)(?:[_.-]|$)")
SOURCE_FILE = re.compile(r"(?:book[-_ ]?sources?|书源)")


class ValidationError(Exception):
    pass


def read_version(pubspec: Path) -> tuple[str, str]:
    if not pubspec.is_file():
        raise ValidationError("pubspec must be a readable file")
    lines = re.findall(r"^version:[ \t]*(.*)$", pubspec.read_text(encoding="utf-8-sig"), re.M)
    match = VERSION.fullmatch(lines[0].rstrip()) if len(lines) == 1 else None
    if match is None or int(match["code"]) > 2_100_000_000:
        raise ValidationError("pubspec must specify one top-level version with a valid Android build number")
    return match["name"], match["code"]


def contains_book_source(document: object) -> bool:
    pending = [document]
    while pending:
        item = pending.pop()
        if isinstance(item, dict):
            if "bookSourceUrl" in item:
                return True
            pending.extend(item.values())
        elif isinstance(item, list):
            pending.extend(item)
    return False


def check_entries(apk: Path) -> None:
    with zipfile.ZipFile(apk) as archive:
        seen = set()
        for entry in archive.infolist():
            name = entry.orig_filename
            parts = name.rstrip("/").casefold().split("/")
            if name in seen or "\x00" in name or "\\" in name or any(
                part in {"", ".", ".."} for part in parts
            ):
                raise ValidationError("APK contains an invalid or duplicate ZIP entry")
            seen.add(name)
            if any(FIXTURE.search(part) for part in parts):
                raise ValidationError("APK contains a test fixture")
            if any(DIAGNOSTIC.search(part) for part in parts):
                raise ValidationError("APK contains a diagnostic export")
            directories = (part.replace("-", "_") for part in (parts if entry.is_dir() else parts[:-1]))
            if LOCAL_DIRS.intersection(directories) or LOCAL_FILE.match(parts[-1]):
                raise ValidationError("APK contains local runtime data")
            if not entry.is_dir() and parts[-1].endswith(".json"):
                if any(SOURCE_FILE.search(part) for part in parts) or contains_book_source(
                    json.loads(archive.read(entry))
                ):
                    raise ValidationError("APK contains book-source JSON")
        if "AndroidManifest.xml" not in seen:
            raise ValidationError("APK is missing AndroidManifest.xml")


def run_tool(tool: str, *args: str) -> str:
    # Tool output can include APK-controlled names, so only report fixed errors.
    try:
        result = subprocess.run([tool, *args], capture_output=True, text=True, errors="replace")
    except OSError:
        raise ValidationError(f"Could not run {tool}") from None
    if result.returncode:
        raise ValidationError(f"{tool} failed (exit {result.returncode})")
    return result.stdout


def check_metadata(apk: Path, expected: tuple[str, str]) -> list[str]:
    badging = run_tool("aapt", "dump", "badging", str(apk))
    package_lines = [line for line in badging.splitlines() if line.startswith("package:")]
    match = BADGING.match(package_lines[0]) if len(package_lines) == 1 else None
    if match is None:
        raise ValidationError("aapt did not report one APK package and version")
    package, code, name = match.groups()
    if package != PACKAGE:
        raise ValidationError("APK package name does not match the expected application ID")
    if (name, code) != expected:
        raise ValidationError("APK version name or build number does not match pubspec")

    output = run_tool("apksigner", "verify", "--print-certs", str(apk))
    fingerprints = CERTIFICATE.findall(output)
    if not fingerprints:
        raise ValidationError("apksigner did not report a certificate SHA-256 fingerprint")
    return fingerprints


def prepare_attachments(
    apk: Path, pubspec: Path, output: Path, expected_signer_sha256: Optional[str] = None,
) -> list[str]:
    if expected_signer_sha256 is not None and not re.fullmatch(SHA256_HEX, expected_signer_sha256):
        raise ValidationError("--expected-signer-sha256 must be 64 hexadecimal characters")
    if not apk.is_file():
        raise ValidationError("APK input must be a readable file")
    if output.is_symlink() or (output.exists() and (not output.is_dir() or any(output.iterdir()))):
        raise ValidationError("Output must be absent or an empty directory")
    expected = read_version(pubspec)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".android-artifact-", dir=output.parent) as staging:
        staged_apk = Path(staging) / APK_NAME
        shutil.copyfile(apk, staged_apk)
        check_entries(staged_apk)
        fingerprints = check_metadata(staged_apk, expected)
        if expected_signer_sha256 is not None and {digest.lower() for digest in fingerprints} != {
            expected_signer_sha256.lower()
        }:
            raise ValidationError("APK signer certificate SHA-256 set does not match --expected-signer-sha256")

        digest = hashlib.sha256()
        with staged_apk.open("rb") as artifact:
            for chunk in iter(lambda: artifact.read(1024 * 1024), b""):
                digest.update(chunk)
        staged_sums = Path(staging) / SUMS_NAME
        staged_sums.write_bytes(f"{digest.hexdigest()}  {APK_NAME}\n".encode("ascii"))

        output.mkdir(exist_ok=True)
        # Exclusive links preserve any existing files and let us undo a partial publish.
        published_apk = output / APK_NAME
        os.link(staged_apk, published_apk)
        try:
            os.link(staged_sums, output / SUMS_NAME)
        except OSError:
            published_apk.unlink()
            raise
    return fingerprints


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--pubspec", type=Path, required=True)
    parser.add_argument(
        "--expected-signer-sha256", metavar="HEX",
        help="require this sole signing certificate for release (64 hexadecimal characters)",
    )
    args = parser.parse_args()
    try:
        fingerprints = prepare_attachments(args.apk, args.pubspec, args.output, args.expected_signer_sha256)
    except ValidationError as error:
        print(f"Android artifact rejected: {error}", file=sys.stderr)
        return 1
    except (zipfile.BadZipFile, ValueError, RuntimeError, EOFError, zlib.error):
        print("Android artifact rejected: invalid APK or input encoding", file=sys.stderr)
        return 1
    except OSError:
        print("Android artifact rejected: could not read inputs or publish attachments", file=sys.stderr)
        return 1
    for fingerprint in fingerprints:
        print(f"APK signer certificate SHA-256: {fingerprint.lower()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
