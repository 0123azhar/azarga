---
name: build-export
description: Export presets, versioning, code signing and per-platform build steps (Windows, Linux, macOS Developer ID / App Store, iOS/iPadOS Xcode) for game-studio Godot projects.
---
# Builds & exports

## Prerequisites (preflight reports what's missing: `.game/gs run preflight`)
- Godot export templates matching the editor version (Editor > Manage Export Templates, or download `.tpz`).
- Xcode (full app) for any Apple target; Apple Developer Program membership (user, $99/yr).
- Certificates in login keychain (create in Xcode > Settings > Accounts > Manage Certificates):
  Developer ID Application (Steam-mac / direct), Apple Distribution (iOS + Mac App Store), Mac Installer Distribution (MAS .pkg).
- App Store Connect API key (Users and Access > Integrations > Keys, role App Manager) → env `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH` (.p8 stored outside repo), plus `APPLE_TEAM_ID`. Put them in the user's shell profile or a keychain-backed loader, never in the repo.

## Presets (export_presets.cfg, scaffolded)
| preset | output | notes |
|---|---|---|
| Windows | build/steam/win/<slug>.exe | Windows icon needs rcedit configured in Editor Settings for .ico embedding |
| Linux | build/steam/linux/<slug>.x86_64 | |
| macOS Steam | build/macos-direct/<slug>.zip | Developer ID + hardened runtime; then notarize |
| macOS AppStore | build/macos-appstore/<slug>.pkg | distribution type "App Store", sandbox entitlement, Apple Distribution + Installer certs |
| iOS | build/ios/xcode/ | `export_project_only=true`, device family both (iPhone+iPad = ios+ipados) |
The template sets only key options; open the project once in the editor (or run an export) and Godot fills defaults. Verify option names against your Godot version if an export warns about them, and set Apple team id in the iOS preset (`application/app_store_team_id`).

## Versioning
`.game/gs version patch|minor|major|build` → `build.sh` auto-stamps version (CFBundleShortVersionString) and build (CFBundleVersion) into project.godot + presets. Every App Store upload needs a higher build number.

## Per-platform steps
- Win/Linux: `gs run build Windows`, `gs run build Linux`. Optional Windows signing (signtool/osslsigncode) — not required by Steam.
- macOS direct/Steam: `gs run build "macOS Steam"` → `gs run notarize_mac build/macos-direct/<slug>.zip` → for Steam unzip the .app into build/steam/mac/.
  Direct download: wrap in DMG `hdiutil create -volname <Name> -srcfolder <app> -ov -format UDZO <dmg>`, then notarize the DMG.
- macOS App Store: `gs run build "macOS AppStore"` → `gs run apple_upload macos build/macos-appstore/<slug>.pkg`.
- iOS/iPadOS: `gs run build iOS` → `gs run apple_upload ios build/ios/xcode` (archives, signs automatically with the API key, uploads to TestFlight).
  Info.plist must contain `ITSAppUsesNonExemptEncryption=false` (Godot preset: export compliance option) and a PrivacyInfo.xcprivacy if you use required-reason APIs; add launch screen/icons via preset.

## Failure triage (read only the filtered output)
- "No signing certificate" → cert missing in keychain / wrong team. - "Provisioning profile" → bundle id not registered in Developer portal or `-allowProvisioningUpdates` lacked API key.
- Notarization "Invalid" → `notarize_mac` prints the offending paths (usually unsigned dylib or missing hardened runtime).
- Template missing → install export templates for the exact version.
