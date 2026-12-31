#!/usr/bin/env python3
"""Merge release SHA256SUMS.txt files into one sorted checksum file."""

import argparse
import os
import re
import tempfile
from pathlib import Path

CHECKSUM_NAME = "SHA256SUMS.txt"
LINE = re.compile(r"^([0-9a-fA-F]{64}) [ *](.+)$")
FORBIDDEN_ASSET = re.compile(r"[/\\\x00-\x1f]")


def parse_input(source: Path) -> dict[str, str]:
    try:
        text = source.read_text(encoding="utf-8-sig")
    except UnicodeDecodeError as error:
        raise ValueError(f"{source}: checksum file is not valid UTF-8") from error
    entries: dict[str, str] = {}
    for lineno, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        match = LINE.match(line)
        if match is None:
            raise ValueError(f"{source}:{lineno}: invalid checksum line {line!r}")
        digest = match.group(1).lower()
        asset = match.group(2)
        if not asset.strip() or asset in {".", ".."} or FORBIDDEN_ASSET.search(asset):
            raise ValueError(f"{source}:{lineno}: invalid asset name {asset!r}")
        previous = entries.get(asset)
        if previous is not None and previous != digest:
            raise ValueError(
                f"Conflicting SHA-256 for {asset}: {previous} and {digest} in {source}"
            )
        entries[asset] = digest
    if not entries:
        raise ValueError(f"{source}: no checksum entries")
    return entries


def merge_checksums(sources: list[Path]) -> dict[str, str]:
    merged: dict[str, str] = {}
    for source in sources:
        for asset, digest in parse_input(source).items():
            previous = merged.get(asset)
            if previous is not None and previous != digest:
                raise ValueError(
                    f"Conflicting SHA-256 for {asset}: {previous} and {digest} ({source})"
                )
            merged[asset] = digest
    return merged


def publish_new(source: Path, destination: Path) -> None:
    if os.name == "nt":
        source.rename(destination)
    else:
        os.link(source, destination)


def write_merged(output: Path, entries: dict[str, str]) -> None:
    if os.path.lexists(output):
        raise FileExistsError(f"Output already exists: {output}")
    output.parent.mkdir(parents=True, exist_ok=True)
    content = "".join(
        f"{entries[asset]}  {asset}\n" for asset in sorted(entries)
    ).encode("utf-8")
    with tempfile.TemporaryDirectory(prefix=".legado-checksums-", dir=output.parent) as staging:
        staged = Path(staging) / CHECKSUM_NAME
        staged.write_bytes(content)
        publish_new(staged, output)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("inputs", nargs="+", type=Path, metavar="INPUT")
    args = parser.parse_args()
    try:
        entries = merge_checksums(args.inputs)
        write_merged(args.output, entries)
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(args.output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
