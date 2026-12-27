<h1 align="center">
  <br>
  Fladder Danmu
  <br>
</h1>

<h4 align="center">
  A cross-platform Jellyfin client with dual-source Danmaku, multi-route failover, and Jellyfin 10.10.7 native SyncPlay — forked from <a href="https://github.com/DonutWare/Fladder">DonutWare/Fladder</a>.
</h4>

<p align="center">
  <a href="https://github.com/JiaYao-DM/fladder-danmu/actions/workflows/checks.yaml">
    <img src="https://github.com/JiaYao-DM/fladder-danmu/actions/workflows/checks.yaml/badge.svg?branch=main" alt="Flutter Checks">
  </a>
  <a href="https://github.com/JiaYao-DM/fladder-danmu/actions/workflows/release-3platforms.yml">
    <img src="https://github.com/JiaYao-DM/fladder-danmu/actions/workflows/release-3platforms.yml/badge.svg" alt="Build 3 Platforms">
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="License: GPL-3.0">
  </a>
</p>

---

## Overview

**Fladder Danmu** is a personal GPL-3.0 derivative of [DonutWare/Fladder](https://github.com/DonutWare/Fladder) (pinned at upstream `develop@de564a66414e04212e388f2278cee6afd91e1ca2`), focused on **Windows**, **Android**, and **iOS** playback with independent app identifiers (`io.personal.fladderdanmu`) so it can be installed side-by-side alongside official Fladder without conflicts.

### Key Additions Over Upstream Fladder

1. **Multi-Route Networking & Failover (`lib/network_routes/`)**
   - Supports multiple endpoints per Jellyfin server (LAN HTTP, Tailscale/WireGuard HTTP, Public Reverse-Proxy HTTPS) with priority ordering and `ServerId` verification (`/System/Info/Public`).
   - **Steady-state playback preservation**: keeps the current healthy route during active playback to avoid unnecessary stream resets; automatically fails over and resumes position/tracks when playback stalls or loses connectivity.
   - **Secure Config Sharing (QR / Text Code)**: exports multi-route lists and Danmaku display preferences with one click. Jellyfin login credentials are **never** exported. Plaintext codes always strip the `danmu-api` token; optionally carries the `danmu-api` token using **PBKDF2-HMAC-SHA256 + AES-256-GCM** authenticated encryption, and stores tokens exclusively in OS secure storage (`flutter_secure_storage`).

2. **Dual-Source Automatic Danmaku Engine (`lib/danmaku/`)**
   - **Source Priority**: checks `Jellyfin.Plugin.Danmu` local Bilibili XML (`/api/danmu/{itemId}/raw`) first; falls back asynchronously to a self-hosted `logvar/danmu-api` instance (`POST /{token}/api/v2/match` → `GET /{token}/api/v2/comment/{episodeId}?format=json`) without blocking video startup.
   - Rendered via `canvas_danmaku` explicitly layered between the `media_kit` (`libmpv`) video surface and player controls, coexisting cleanly with `.ass` / `.srt` subtitles (configurable bottom subtitle avoidance zone, speed scaling, density cap, keyword/regex filters, per-episode time offset, and manual episode re-matching).

3. **Jellyfin 10.10.7 Native SyncPlay (`lib/syncplay/`)**
   - Strict Jellyfin `10.10.7` protocol implementation: `GET /GetUtcTime` median clock offset sync, `POST /SyncPlay/Ping` RTT reporting, raw WebSocket `SendCommand` & `GroupUpdate` dispatching, `ItemId` vs `PlaylistItemId` queue tracking, buffering barrier, drift correction (`> 1000ms` hard seek + Danmaku clear/re-anchor), and foreground/WS reconnect recovery via `GET /SyncPlay/List` + `POST /SyncPlay/Join`.
   - Interoperates with official `jellyfin-web` SyncPlay rooms as well as other Fladder Danmu clients.

4. **Shared Playback Core (`lib/playback_core/`)**
   - High-precision monotonic playback timeline extrapolation and serialized command coordinator preventing feedback loops between local controls, OS media keys, Danmaku scheduling, and SyncPlay commands.

---

## Downloads & Platform Notes

Pre-built artifacts are produced via GitHub Actions ([Build 3 Platforms](.github/workflows/release-3platforms.yml)):

| Platform | Output Artifact | Notes |
| :--- | :--- | :--- |
| **Windows (x64)** | `FladderDanmu-Windows-*-Portable.zip` & `FladderDanmu-Windows-*-Setup.exe` | Isolated Inno Setup `AppId`, install dir (`%LOCALAPPDATA%\Programs\FladderDanmu`), data dir, and `fladderdanmu://` URI scheme. |
| **Android (arm64-v8a)** | `FladderDanmu-Android-*-release-arm64-v8a.apk` | `production` flavor, `applicationId: io.personal.fladderdanmu`, signed with a persistent release keystore in Actions Secrets. |
| **iOS (15.0+)** | `FladderDanmu-iOS-*-Unsigned.ipa` | `production` flavor unsigned IPA; see [iOS Sideload & Renewal Guide](docs/ios-sideload-guide.md). |

---

## Privacy & Security

- This repository contains **no personal server URLs, LAN/VPN IP addresses, domain names, Jellyfin ServerIds, tokens, or signing keystores**.
- Sensitive tokens (`danmu-api` token) are stored in system secure storage (Android Keystore / iOS Keychain / Windows Credential Manager) and redacted from diagnostic logs.
- Use `media_kit (libmpv)` as the player backend (default) to ensure Danmaku overlay rendering works consistently across Windows, Android, and iOS fullscreen playback.

---

## Development & Upstream Maintenance

- **Flutter SDK**: pinned in `.fvmrc` (`3.50.1`).
- **Verification commands**:
  ```bash
  dart format --output=none --set-exit-if-changed lib/playback_core lib/network_routes lib/danmaku lib/syncplay
  flutter analyze --no-pub
  flutter test --no-pub test/pip_manager_test.dart test/playback_core test/network_routes test/danmaku test/syncplay
  ```
- See [Upstream Sync Guide](docs/upstream-sync-guide.md) for the exact minimal upstream hook inventory and rebase/merge instructions.

---

## Credits & License

This project is based on **[Fladder](https://github.com/DonutWare/Fladder)** by DonutWare and its contributors, and incorporates open-source libraries including [Flutter](https://flutter.dev/), [media_kit](https://github.com/media-kit/media-kit), [canvas_danmaku](https://pub.dev/packages/canvas_danmaku), [cryptography](https://pub.dev/packages/cryptography), and [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage).

Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — the same license as upstream Fladder. Full license text is preserved in [LICENSE](LICENSE). All distributed binaries correspond directly to the source code in this repository.
