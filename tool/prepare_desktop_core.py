#!/usr/bin/env python3
"""Build pinned Xray-core binary from the third_party/Xray-core submodule and
fetch matching geoip.dat / geosite.dat assets for desktop bundles (Linux/macOS).
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

USER_AGENT = "rentgen-ci/1.0"
WINTUN_VERSION = "0.14.1"
WINTUN_URL = f"https://www.wintun.net/builds/wintun-{WINTUN_VERSION}.zip"
WINTUN_SHA256 = "07c256185d6ee3652e09fa55c0b673e2624b565e02c4b9091c79ca7d2f24ef51"


def read_pinned_version(repo_root: Path) -> str:
    ver = (repo_root / "XRAY_VERSION").read_text(encoding="utf-8").strip()
    if not ver:
        raise RuntimeError("XRAY_VERSION file is empty")
    return ver.lstrip("v")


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


def go_build_xray(
    submodule_dir: Path,
    *,
    goos: str,
    goarch: str,
    out_binary: Path,
) -> None:
    if not (submodule_dir / "go.mod").is_file():
        raise RuntimeError(
            f"Xray-core submodule missing at {submodule_dir}. "
            "Run: git submodule update --init --recursive"
        )
    env = os.environ.copy()
    env["CGO_ENABLED"] = "0"
    env["GOOS"] = goos
    env["GOARCH"] = goarch

    cmd = [
        "go",
        "build",
        "-o",
        str(out_binary.resolve()),
        "-trimpath",
        "-buildvcs=false",
        "-ldflags",
        "-s -w -buildid=",
        "./main",
    ]
    print(f"Building Xray-core ({goos}/{goarch}) -> {out_binary}", flush=True)
    subprocess.run(cmd, cwd=str(submodule_dir), env=env, check=True)
    out_binary.chmod(out_binary.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def build_desktop_binary(
    repo_root: Path,
    *,
    platform: str,
    arch: str,
    out_dir: Path,
) -> Path:
    submodule_dir = repo_root / "third_party" / "Xray-core"
    target = out_dir / ("xray.exe" if platform == "windows" else "xray")

    if platform == "macos" and arch == "universal":
        with tempfile.TemporaryDirectory(prefix="rentgen-xray-mac-") as tmp:
            tmp_dir = Path(tmp)
            arm_bin = tmp_dir / "xray-arm64"
            x64_bin = tmp_dir / "xray-amd64"
            go_build_xray(submodule_dir, goos="darwin", goarch="arm64", out_binary=arm_bin)
            go_build_xray(submodule_dir, goos="darwin", goarch="amd64", out_binary=x64_bin)
            print(f"Creating universal macOS binary -> {target}", flush=True)
            subprocess.run(
                ["lipo", "-create", str(arm_bin), str(x64_bin), "-output", str(target)],
                check=True,
            )
            target.chmod(0o755)
    else:
        goos = {"linux": "linux", "macos": "darwin", "windows": "windows"}[platform]
        goarch = {
            "x64": "amd64",
            "x86_64": "amd64",
            "amd64": "amd64",
            "arm64": "arm64",
        }[arch]
        go_build_xray(submodule_dir, goos=goos, goarch=goarch, out_binary=target)

    print(
        f"Built {target} ({target.stat().st_size / (1024 * 1024):.2f} MiB)",
        flush=True,
    )
    return target


def install_geo_assets(version: str, out_dir: Path, force: bool) -> None:
    targets = ("geoip.dat", "geosite.dat")
    if not force and all((out_dir / name).is_file() for name in targets):
        print(f"Geo assets already present in {out_dir}")
        return

    archive_url = (
        f"https://github.com/XTLS/Xray-core/releases/download/"
        f"v{version}/Xray-linux-64.zip"
    )
    dgst_url = f"{archive_url}.dgst"
    dgst_text = fetch_bytes(dgst_url).decode("utf-8", errors="replace")
    expected_sha = parse_sha256_dgst(dgst_text)
    raw = fetch_bytes(archive_url)
    if expected_sha:
        verify_sha256(raw, expected_sha, f"Xray-linux-64.zip (v{version})")

    with zipfile.ZipFile(io.BytesIO(raw)) as zf:
        by_base = {Path(n).name: n for n in zf.namelist()}
        for name in targets:
            entry = by_base.get(name)
            if not entry:
                raise RuntimeError(f"{name} missing from {archive_url}")
            data = zf.read(entry)
            dest = out_dir / name
            dest.write_bytes(data)
            print(f"Installed {name} ({len(data) / (1024 * 1024):.2f} MiB) -> {dest}")


def install_wintun_dll(arch: str, out_dir: Path, force: bool) -> None:
    dest = out_dir / "wintun.dll"
    if not force and dest.is_file():
        print(f"wintun.dll already present in {out_dir}")
        return

    wintun_arch = {"x64": "amd64", "amd64": "amd64", "arm64": "arm64"}[arch]
    raw = fetch_bytes(WINTUN_URL)
    verify_sha256(raw, WINTUN_SHA256, f"wintun-{WINTUN_VERSION}.zip")

    member = f"wintun/bin/{wintun_arch}/wintun.dll"
    with zipfile.ZipFile(io.BytesIO(raw)) as zf:
        if member not in zf.namelist():
            raise RuntimeError(f"{member} missing from {WINTUN_URL}")
        data = zf.read(member)
        dest.write_bytes(data)
        print(
            f"Installed wintun.dll ({wintun_arch}, {len(data) / 1024:.1f} KiB) -> {dest}",
            flush=True,
        )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--platform",
        choices=("linux", "macos", "windows"),
        required=True,
    )
    parser.add_argument(
        "--arch",
        default="auto",
        help="Target arch: x64/amd64, arm64, or universal (macos default).",
    )
    parser.add_argument(
        "--out",
        required=True,
        help="Output directory receiving xray binary, geoip.dat, geosite.dat, and VERSION.",
    )
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    version = read_pinned_version(repo_root)
    arch = args.arch
    if arch == "auto":
        arch = "universal" if args.platform == "macos" else "amd64"

    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    build_desktop_binary(repo_root, platform=args.platform, arch=arch, out_dir=out_dir)
    install_geo_assets(version, out_dir, force=args.force)
    if args.platform == "windows":
        install_wintun_dll(arch, out_dir, force=args.force)
    (out_dir / "VERSION").write_text(f"{version}\n", encoding="utf-8")
    print(f"Bundled Xray-core v{version} ready in {out_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
