#!/usr/bin/env python3
"""Download iOS native dependencies (LibXray.xcframework + geoip/geosite .dat).

Designed to run inside GitHub Actions so the local repository stays free of
large iOS binary frameworks and geodata artifacts.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import shutil
import sys
import urllib.request
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
XRAY_CORE_VERSION = (REPO_ROOT / "XRAY_VERSION").read_text(encoding="utf-8").strip().lstrip("v")
LIBXRAY_VERSION = XRAY_CORE_VERSION

LIBXRAY_APPLE_URL = (
    f"https://github.com/XTLS/libXray/releases/download/"
    f"v{LIBXRAY_VERSION}/libxray-apple-cgo.zip"
)
XRAY_GEO_URL = (
    f"https://github.com/XTLS/Xray-core/releases/download/"
    f"v{XRAY_CORE_VERSION}/Xray-android-arm64-v8a.zip"
)
XRAY_GEO_DGST_URL = f"{XRAY_GEO_URL}.dgst"

USER_AGENT = "rentgen-ci/1.0"


def fetch_bytes(url: str) -> bytes:
    print(f"Downloading {url} ...", flush=True)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=240) as resp:
        data = resp.read()
    print(f"  -> {len(data) / (1024 * 1024):.2f} MiB", flush=True)
    return data


def parse_sha256_dgst(text: str) -> str | None:
    for line in text.splitlines():
        line = line.strip()
        if line.upper().startswith("SHA2-256="):
            return line.split("=", 1)[1].strip().lower()
        if line.lower().startswith("sha256="):
            return line.split("=", 1)[1].strip().lower()
    return None


def verify_sha256(data: bytes, expected_hex: str, label: str) -> None:
    actual = hashlib.sha256(data).hexdigest().lower()
    if actual != expected_hex.lower():
        raise RuntimeError(
            f"SHA-256 mismatch for {label}: expected {expected_hex}, got {actual}"
        )
    print(f"  -> SHA-256 verified ({actual[:16]}...)", flush=True)


def install_libxray(repo_root: Path, force: bool) -> None:
    frameworks_dir = repo_root / "ios" / "Frameworks"
    xcframework_dir = frameworks_dir / "LibXray.xcframework"
    info_plist = xcframework_dir / "Info.plist"
    if info_plist.exists() and not force:
        print(f"LibXray.xcframework already present at {xcframework_dir}")
        return

    frameworks_dir.mkdir(parents=True, exist_ok=True)
    if xcframework_dir.exists():
        shutil.rmtree(xcframework_dir)

    raw = fetch_bytes(LIBXRAY_APPLE_URL)
    with zipfile.ZipFile(io.BytesIO(raw)) as zf:
        names = zf.namelist()
        prefix = None
        for n in names:
            idx = n.find("LibXray.xcframework/")
            if idx != -1:
                prefix = n[: idx + len("LibXray.xcframework/")]
                break
        if prefix is None:
            raise RuntimeError(
                f"LibXray.xcframework not found in {LIBXRAY_APPLE_URL}; "
                f"sample entries: {names[:15]}"
            )

        extracted = 0
        for member in zf.infolist():
            if not member.filename.startswith(prefix):
                continue
            rel = member.filename[len(prefix) :]
            if not rel:
                continue
            dest = xcframework_dir / rel
            if member.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(member) as src, dest.open("wb") as dst:
                shutil.copyfileobj(src, dst)
            extracted += 1

    if not info_plist.exists():
        raise RuntimeError(
            f"Extraction finished ({extracted} files) but {info_plist} is missing"
        )
    print(f"Installed LibXray.xcframework ({extracted} files) -> {xcframework_dir}")


def install_geo_assets(repo_root: Path, force: bool) -> None:
    geo_dir = repo_root / "ios" / "Runner" / "GeoAssets"
    geo_dir.mkdir(parents=True, exist_ok=True)
    targets = ("geoip.dat", "geosite.dat")
    if not force and all((geo_dir / name).is_file() for name in targets):
        print(f"Geo assets already present in {geo_dir}")
        return

    dgst_text = fetch_bytes(XRAY_GEO_DGST_URL).decode("utf-8", errors="replace")
    expected_sha = parse_sha256_dgst(dgst_text)
    raw = fetch_bytes(XRAY_GEO_URL)
    if expected_sha:
        verify_sha256(raw, expected_sha, "Xray geo archive")

    with zipfile.ZipFile(io.BytesIO(raw)) as zf:
        by_base = {Path(n).name: n for n in zf.namelist()}
        for name in targets:
            entry = by_base.get(name)
            if not entry:
                raise RuntimeError(f"{name} missing from {XRAY_GEO_URL}")
            out = geo_dir / name
            data = zf.read(entry)
            out.write_bytes(data)
            print(f"Installed {name} ({len(data) / (1024 * 1024):.2f} MiB) -> {out}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--force", action="store_true", help="Re-download even if files already exist."
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    os.chdir(repo_root)
    install_libxray(repo_root, force=args.force)
    install_geo_assets(repo_root, force=args.force)
    return 0


if __name__ == "__main__":
    sys.exit(main())
