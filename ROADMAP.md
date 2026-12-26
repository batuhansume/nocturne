<p align="center">
  <img src="docs/roadmap.png" alt="NOCTURNE Product Roadmap" width="800" />
</p>

# NOCTURNE Roadmap

## v1.1 — macOS 14 & 15 Compatibility
- Lower `MACOSX_DEPLOYMENT_TARGET` / `LSMinimumSystemVersion` from `26.0` to `14.0`.
- Wrap macOS 26+ Liquid Glass APIs (`.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`, `GlassEffectContainer`, `ToolbarSpacer`) in `#available(macOS 26.0, *)` view modifiers with native `.ultraThinMaterial` fallbacks on **macOS 14 Sonoma** and **macOS 15 Sequoia**.

## v1.2 — Global Localization (11 Languages)
Full native SwiftUI String Catalog (`.xcstrings`) localization covering the 10 most spoken languages worldwide plus Turkish, including full right-to-left (RTL) layout support for Arabic and Urdu:
- **English**
- **Chinese (Mandarin / Simplified)**
- **Hindi**
- **Spanish**
- **Arabic** *(RTL)*
- **French**
- **Bengali**
- **Portuguese**
- **Indonesian**
- **Urdu** *(RTL)*
- **Turkish** *(Türkçe)*

## v1.3 — Smart Automation & Version Control
- **Scheduled Silent Auto-Updates:** Optional background updates for trusted apps with per-app rules.
- **Native macOS Notifications:** Subtle Notification Center alerts when new updates become available or complete.
- **Version Pinning & One-Click Rollback:** Pin an app to a specific version or restore the previous version from backup in one click.

## v2.0 — Expanded Sources & Official Distribution
- **Direct GitHub Releases Tracking:** Discover and update open-source macOS apps straight from GitHub Releases even when not listed in Sparkle or Homebrew Cask.
- **Apple Developer ID Signing & Notarization:** Zero-warning Gatekeeper launches on every Mac via `xcrun notarytool`.
- **Official Homebrew Cask:** One-command installation via `brew install --cask nocturne`.
- **Optional App Uninstaller:** Clean removal of apps along with their leftover caches and preferences.
