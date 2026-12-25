# NOCTURNE Roadmap

## Planned for Future Releases

- **macOS 14 (Sonoma) & macOS 15 (Sequoia) Compatibility**
  - Lower `MACOSX_DEPLOYMENT_TARGET` / `LSMinimumSystemVersion` from `26.0` to `14.0`.
  - Wrap macOS 26+ Liquid Glass modifiers (`.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`, `GlassEffectContainer`) in `#available(macOS 26.0, *)` view modifiers with clean native `.ultraThinMaterial` / `.bordered` / `.borderedProminent` fallbacks on macOS 14–15, while preserving 100% native Liquid Glass on macOS 26+.
- **Apple Developer ID Signing & Notarization**
  - Sign release builds with a Developer ID Application certificate and notarize via `xcrun notarytool` for zero-warning Gatekeeper launches.
- **Additional Update Sources (v2)**
  - Direct GitHub Releases tracking for open-source Mac apps not listed in Sparkle or Homebrew Cask.
  - Optional Homebrew Cask submission (`brew install --cask nocturne`).
