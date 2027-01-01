<div align="center">

<img src="site/assets/icon.png" width="128" alt="Rentgen logo">

# Rentgen

**Transparent cross-platform proxy & VPN client, powered by [Xray-core](https://github.com/XTLS/Xray-core)**

[![Release](https://img.shields.io/github/v/release/XuliGan4eg2006/rentgen?include_prereleases&style=flat-square&label=release&color=004E5D)](https://github.com/XuliGan4eg2006/rentgen/releases)
[![Downloads](https://img.shields.io/github/downloads/XuliGan4eg2006/rentgen/total?style=flat-square&logo=github&label=downloads)](https://github.com/XuliGan4eg2006/rentgen/releases)
[![Stars](https://img.shields.io/github/stars/XuliGan4eg2006/rentgen?style=flat-square&logo=github&label=stars)](https://github.com/XuliGan4eg2006/rentgen/stargazers)
[![Xray-core](https://img.shields.io/badge/Xray--core-v26.12.31-84D2E6?style=flat-square&labelColor=121819)](third_party/Xray-core)
[![Website](https://img.shields.io/badge/Website-GitHub%20Pages-004E5D?style=flat-square&logo=githubpages&logoColor=white)](https://xuligan4eg2006.github.io/rentgen/)

</div>

Rentgen manages proxy profiles and subscriptions across desktop and mobile, routes traffic with rule-based presets and custom rules, and runs either as a **System Proxy** or in native **TUN (full VPN)** mode. Every build bundles a pinned Xray-core binary (built from the repo submodule) alongside `geoip.dat` and `geosite.dat`, and exposes live core internals — active balancer picks, observatory probes, per-outbound throughput, recent routes, DNS queries, and one-click node pinning — in real time.

## Features

- **Live Core Transparency** — Inspect active `leastPing` / `leastLoad` balancer targets, observatory probe sweeps, per-outbound byte counters, recent routes & DNS answers, interactive **Test Route** preview, and zero-downtime balancer node pinning via Xray's `RoutingService`.
- **Watchdog & Hot-Swap Failover** — Continuously monitors both the proxied tunnel and direct link; pre-checks standby servers in the background so stalled nodes swap cleanly without waiting.
- **Cross-Platform TUN & System Proxy** — Native full-device TUN on every platform plus OS system proxy integration (WinINet on Windows, `networksetup` on macOS, GNOME/KDE on Linux) and one-click shell proxy export.
- **Fast Batched Latency Probing** — Tests up to 16 share-link profiles per shared Xray process on desktop (and batched `libXray` probes on mobile) and sorts configs fastest-first by default.
- **Routing Rules, AdBlock & FakeDNS** — Visual custom domain/IP rules editor, LAN & local-country bypass presets, AdBlock (`geosite:category-ads-all`), Sniffing Route-Only, FakeDNS, and optional rule injection into JSON subscription profiles.
- **Native Mobile Polish** — 120 Hz rendering on Android, 3 Home Screen widgets (switch, status, and config picker), Quick Settings Tile & App Shortcuts, and optional Android 12+ Material You Dynamic Color.

## Installation

Individual installers, packages, and APKs for every platform (plus `SHA256SUMS.txt`) are published on [GitHub Releases](https://github.com/XuliGan4eg2006/rentgen/releases) and the [project website](https://xuligan4eg2006.github.io/rentgen/).

### Windows

Download either the Inno Setup installer (`rentgen-*-windows-x64-setup.exe`) or the portable archive (`rentgen-*-windows-x64-portable.zip`) from [GitHub Releases](https://github.com/XuliGan4eg2006/rentgen/releases). Both bundle `xray.exe`, `wintun.dll`, and geo assets.

- **System proxy** works out of the box without administrator rights.
- **TUN mode** uses the bundled Wintun driver and requires launching Rentgen as Administrator.

### macOS

Download `rentgen-macos-*-arm64.zip` (Apple Silicon M1–M4) or `rentgen-macos-*-x86_64.zip` (Intel), each bundling a native `xray` binary. Since the build is ad-hoc signed rather than notarized with an Apple Developer certificate, move `rentgen.app` to `/Applications` and clear the quarantine attribute before first launch:

```bash
xattr -dr com.apple.quarantine /Applications/rentgen.app
```

### Linux

Native packages for x86_64 (built on Ubuntu 22.04 for broad GLib/glibc compatibility across Ubuntu 22.04/24.04+, Debian 12+, Fedora, Arch, and derivatives):

| Distribution | Package | Install command |
|:--|:--|:--|
| **Ubuntu / Debian / Mint / Pop!_OS** | `rentgen-*-linux-amd64.deb` | `sudo apt install ./rentgen-*-linux-amd64.deb` |
| **Fedora / RHEL / openSUSE** | `rentgen-*-linux-x86_64.rpm` | `sudo dnf install ./rentgen-*-linux-x86_64.rpm` |
| **Arch / Manjaro / EndeavourOS** | `rentgen-*-linux-x86_64.pkg.tar.zst` | `sudo pacman -U ./rentgen-*-linux-x86_64.pkg.tar.zst` |
| **Any Linux (portable)** | `rentgen-*-linux-x86_64.tar.gz` | Extract and run `./rentgen/rentgen` |

For rootless **TUN mode**, open **Settings → Connection → TUN permissions → Grant caps** (or simply switch to TUN and click **Connect**) — Rentgen prompts once via `pkexec` to set `CAP_NET_ADMIN`/`CAP_NET_RAW`/`CAP_NET_BIND_SERVICE` on `xray` and relax strict `rp_filter=1` to loose mode (`2`).

### Android

Download `rentgen-*-arm64-v8a.apk` (recommended for modern phones & tablets) or `rentgen-*-universal.apk` (`armeabi-v7a` and `x86_64` split APKs are also provided). Uses Android's native `VpnService` with embedded `libXray`.

### iOS

Download `rentgen-ios-*.ipa` (unsigned, includes `PacketTunnel.appex` and `LibXray.xcframework`) for signing with an Apple Developer account, TestFlight, or TrollStore.

## Supported Protocols

- VLESS (Reality, XTLS-Vision, XHTTP, WebSocket, gRPC, HTTPUpgrade, TCP/RAW)
- VMess
- Trojan
- Shadowsocks
- WireGuard
- SOCKS / HTTP(S)
- Full Xray JSON configurations (multi-outbound balancers, observatory, fallback chains, custom routing)

## Subscription Formats

- Base64-encoded and plain-text share-link lists (`vless://`, `vmess://`, `trojan://`, `ss://`, `wg://`)
- Multi-profile and single-profile Xray JSON subscriptions (including balancer & observatory configs)
- Custom subscription request headers, `Accept-Encoding: gzip/deflate`, and Happ `X-Hwid` Device ID preset
- Paste / import via clipboard or QR code

## Building from Source

Rentgen pins Xray-core in the [`third_party/Xray-core`](third_party/Xray-core) submodule (`XRAY_VERSION`).

```bash
git clone --recurse-submodules https://github.com/XuliGan4eg2006/rentgen.git
cd rentgen
flutter pub get

# Example: Linux release build + bundled pinned Xray-core
flutter build linux --release
python3 tool/prepare_desktop_core.py \
  --platform linux --arch amd64 \
  --out build/linux/x64/release/bundle/data/xray-core
```

See [`.github/workflows/`](.github/workflows) for the complete automated build & packaging pipelines for Android, iOS, Linux, macOS, and Windows.

## Credits

- [XTLS/Xray-core](https://github.com/XTLS/Xray-core)
- [XTLS/libXray](https://github.com/XTLS/libXray)
- [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat)
- [Wintun](https://www.wintun.net/)
- [Flutter](https://flutter.dev/)
