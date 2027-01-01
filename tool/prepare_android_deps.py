#!/usr/bin/env python3
"""Download Android native dependencies (libXray.aar + geoip/geosite .dat).

Designed to run inside GitHub Actions so local macOS workspaces stay free of
Android SDKs and large binary artifacts.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import sys
import urllib.request
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
XRAY_CORE_VERSION = (REPO_ROOT / "XRAY_VERSION").read_text(encoding="utf-8").strip().lstrip("v")
LIBXRAY_VERSION = XRAY_CORE_VERSION

LIBXRAY_URL = (
    f"https://github.com/XTLS/libXray/releases/download/"
    f"v{LIBXRAY_VERSION}/libxray-android.zip"
)
XRAY_ANDROID_URL = (
    f"https://github.com/XTLS/Xray-core/releases/download/"
    f"v{XRAY_CORE_VERSION}/Xray-android-arm64-v8a.zip"
)
XRAY_ANDROID_DGST_URL = f"{XRAY_ANDROID_URL}.dgst"

USER_AGENT = "rentgen-ci/1.0"


def fetch_bytes(url: str) -> bytes:
    print(f"Downloading {url} ...", flush=True)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=180) as resp:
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
    dest = repo_root / "android" / "app" / "libs" / "libXray.aar"
    if dest.exists() and not force:
        print(f"Keeping existing {dest} ({dest.stat().st_size} bytes)")
        return

    archive_bytes = fetch_bytes(LIBXRAY_URL)
    with zipfile.ZipFile(io.BytesIO(archive_bytes)) as zf:
        member = next(
            (n for n in zf.namelist() if n.endswith("libXray.aar")),
            None,
        )
        if member is None:
            raise RuntimeError(
                f"libXray.aar not found in {LIBXRAY_URL} (entries: {zf.namelist()})"
            )
        dest.parent.mkdir(parents=True, exist_ok=True)
        with zf.open(member) as src, dest.open("wb") as out:
            out.write(src.read())
    print(f"Extracted {dest} ({dest.stat().st_size / (1024 * 1024):.2f} MiB)")


def install_geo_assets(repo_root: Path, force: bool) -> None:
    geo_dir = repo_root / "android" / "app" / "src" / "main" / "assets" / "geo"
    targets = ("geoip.dat", "geosite.dat")
    if not force and all((geo_dir / name).exists() for name in targets):
        print(f"Keeping existing geo assets in {geo_dir}")
        return

    dgst_text = fetch_bytes(XRAY_ANDROID_DGST_URL).decode("utf-8", errors="replace")
    expected_sha = parse_sha256_dgst(dgst_text)
    archive_bytes = fetch_bytes(XRAY_ANDROID_URL)
    if expected_sha:
        verify_sha256(archive_bytes, expected_sha, os.path.basename(XRAY_ANDROID_URL))

    geo_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(archive_bytes)) as zf:
        for name in targets:
            member = next(
                (n for n in zf.namelist() if n == name or n.endswith(f"/{name}")),
                None,
            )
            if member is None:
                raise RuntimeError(f"{name} not found in {XRAY_ANDROID_URL}")
            dest = geo_dir / name
            with zf.open(member) as src, dest.open("wb") as out:
                out.write(src.read())
            print(f"Extracted {dest} ({dest.stat().st_size / (1024 * 1024):.2f} MiB)")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Fetch libXray.aar and geo assets for Android CI builds."
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Re-download even if destination files already exist.",
    )
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    install_libxray(repo_root, force=args.force)
    install_geo_assets(repo_root, force=args.force)
    return 0


if __name__ == "__main__":
    sys.exit(main())
