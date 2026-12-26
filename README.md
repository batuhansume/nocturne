<p align="center">
  <img src="docs/icon.png" alt="NOCTURNE App Icon" width="120" />
</p>

<p align="center">
  <img src="docs/banner.png" alt="NOCTURNE — One-click macOS App Updater" width="800" />
</p>

<p align="center">
  <a href="https://github.com/batuhansume/nocturne/releases/latest"><img src="https://img.shields.io/github/v/release/batuhansume/nocturne?style=flat-square&color=3b82f6&labelColor=111827&label=Release" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20Liquid%20Glass-1f2937?style=flat-square&labelColor=111827" alt="macOS 26+ Liquid Glass" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1f2937?style=flat-square&labelColor=111827" alt="Universal Binary" />
  <img src="https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square&labelColor=111827" alt="Swift 6" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-22c55e?style=flat-square&labelColor=111827" alt="MIT License" /></a>
</p>

<p align="center">
  <strong><a href="https://github.com/batuhansume/nocturne/releases/latest">Download Latest DMG</a></strong>
  &nbsp;·&nbsp;
  <a href="#features">Features</a>
  &nbsp;·&nbsp;
  <a href="#security--verification">Security</a>
  &nbsp;·&nbsp;
  <a href="#installation">Installation</a>
  &nbsp;·&nbsp;
  <a href="#roadmap">Roadmap</a>
</p>

---

**NOCTURNE** is a native macOS application updater crafted with SwiftUI and Apple's macOS Liquid Glass. Scan your installed applications and update everything in one click — without opening a terminal or installing Homebrew.

<p align="center">
  <img src="docs/screenshot.png" alt="NOCTURNE running on macOS" width="840" />
</p>

## Features

- **Native macOS Liquid Glass UI** — 3-column `NavigationSplitView`, real high-DPI macOS app icons via `NSWorkspace`, Menu Bar quick-update popover, Dock badge count, and clean editorial release notes.
- **Multi-Channel Discovery** — Automatically inspects **Sparkle Appcast** feeds, queries the official **Homebrew Cask JSON API** (no local `brew` required), and cleanly detects **Mac App Store** and self-managed applications.
- **Universal One-Click Engine** — Handles `.zip`, `.dmg` (including EULA-protected disk images), `.tar.*`, extensionless redirect downloads via magic-byte detection, and `.pkg` installers.
- **Built-In Self-Updater** — Automatically checks [GitHub Releases](https://github.com/batuhansume/nocturne/releases) for new NOCTURNE versions, verifies code signature and Bundle ID, and updates and relaunches itself cleanly.
- **Universal Binary** — Runs natively on both **Apple Silicon (`arm64`)** and **Intel (`x86_64`)** Macs.

## Security & Verification

Every downloaded package passes a strict multi-step safety pipeline before touching `/Applications`:

| Check | Behavior |
| :--- | :--- |
| **SHA-256 Digest** | Verified against the official catalog checksum whenever published; mismatch aborts immediately. |
| **Bundle ID Match** | Downloaded `.app` must match the installed `CFBundleIdentifier` exactly. |
| **Code Signature** | Verified with `codesign --verify --strict` prior to installation. |
| **Developer Team ID** | Verified via `Security.framework` to match the installed app's Apple Developer Team ID. |
| **Atomic Swap & Rollback** | Gracefully closes running instances, moves replaced versions to Trash, and rolls back automatically on failure. |

## Installation

<p align="center">
  <img src="docs/dmg-preview.png" alt="NOCTURNE DMG Installer" width="560" />
</p>

### 1. Download & Install (Recommended)
1. Download the latest `NOCTURNE-<version>.dmg` from **[GitHub Releases](https://github.com/batuhansume/nocturne/releases/latest)**.
2. Double-click the `.dmg` file and drag **NOCTURNE.app** into your **Applications** folder.
3. **First-time macOS Gatekeeper notice** *(until Apple Developer Notarization is added in `v2.0`)*:
   - Double-click **NOCTURNE** in Applications. When macOS shows *"Apple could not verify NOCTURNE"*, click **Done** *(do not click Move to Trash)*.
   - Open **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to NOCTURNE.
   - Confirm with Touch ID or your Mac password — this is only required once.

<details>
<summary>Alternative for Terminal users (one-line command)</summary>

```bash
xattr -dr com.apple.quarantine /Applications/NOCTURNE.app
```

</details>

### 2. Build from Source
Requires macOS 26.0+ and Xcode 26/27+.
```bash
git clone https://github.com/batuhansume/nocturne.git
cd nocturne
./scripts/package_dmg.sh
```
The Universal binary, drag-and-drop `.dmg`, `.zip`, and `SHA256SUMS.txt` are written to `dist/`.

## Roadmap

<p align="center">
  <a href="ROADMAP.md"><img src="docs/roadmap.png" alt="NOCTURNE Roadmap" width="800" /></a>
</p>

See [ROADMAP.md](ROADMAP.md) for detailed milestone plans.

## Requirements

- **macOS 26.0 or newer** *(macOS 14 Sonoma & 15 Sequoia fallback support is planned on the [Roadmap](ROADMAP.md))*
- Apple Silicon (`arm64`) or Intel (`x86_64`)

## License

MIT License — Copyright (c) 2026 Batuhan Süme ([@batuhansume](https://github.com/batuhansume)). See [LICENSE](LICENSE).
