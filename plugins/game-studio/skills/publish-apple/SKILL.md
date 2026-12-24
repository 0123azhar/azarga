---
name: publish-apple
description: Apple release pipeline for iOS, iPadOS and macOS (App Store and Developer ID/notarized) — App Store Connect setup, API keys, TestFlight, compliance, review submission.
---
# Publishing on Apple platforms

## One-time (user, in browser; agent writes the checklist)
1. Apple Developer Program ($99/yr). For paid apps / IAP: accept Paid Apps agreement + tax/bank in App Store Connect (ASC).
2. Register bundle id (Certificates, IDs & Profiles > Identifiers) = `.game/gs get bundle_id`. It cannot change after the first upload: replace a `com.example.…` placeholder first (an app of the studio: `studio bundle <app> <id>`). Enable Game Center capability if used.
3. ASC > Apps > "+" New App: platforms iOS (covers iPadOS) and/or macOS, same bundle id → universal purchase. Record: `.game/gs set release.ios.asc_app_id <id>`.
4. ASC API key (Users and Access > Integrations > App Store Connect API, team key, role Admin so Xcode can create certificates/profiles; App Manager if certs already exist); download the .p8 once. Then connect once: `gs run apple_auth <issuer-id>` (finds `~/Downloads/AuthKey_*.p8`, verifies it with Apple, stores it owner-only; every release script and the Studio app then use it). Check any time: `gs run apple_auth status`. Env `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_PATH`, `APPLE_TEAM_ID` still override.
5. Certificates: Apple Distribution, Mac Installer Distribution (MAS), Developer ID Application (direct/Steam).

## iOS + iPadOS (one universal binary)
- Preset iOS: device family iPhone+iPad, landscape/portrait set, `requires full screen` on iPad for games, icons from `gs run make_icons`.
- Build + upload: `gs run build iOS` → `gs run apple_upload ios build/ios/xcode`. Build appears in ASC/TestFlight after processing.
- TestFlight: internal testers immediately; external testers need a short Beta App Review.

## macOS
- Mac App Store: sandboxed .pkg → `gs run apple_upload macos <pkg>`.
- Outside the store (website/itch/Steam): Developer ID + hardened runtime + `gs run notarize_mac <zip|dmg>` (stapled). Steam mac builds should be notarized too.

## Compliance (the app is rejected without these)
- Privacy policy URL (`gs set release.privacy_url …`), App Privacy "nutrition label" answers in ASC (truthful: list analytics/crash SDKs).
- PrivacyInfo.xcprivacy for required-reason APIs (e.g. UserDefaults, file timestamps) — include in iOS export.
- Export compliance: `ITSAppUsesNonExemptEncryption=false` if only standard HTTPS/none.
- Age rating questionnaire; content rights; EU DSA trader status (user).
- Guideline traps for games: no placeholder content, no crashes on iPad, restore purchases button if IAP, no external payment links, Sign in with Apple only if other social logins exist.

## Store listing (limits in store-listing skill)
Screenshots required: iPhone 6.9" (1320x2868 or landscape 2868x1320) and iPad 13" (2064x2752 / 2752x2064); macOS 16:10 (e.g. 2880x1800). App preview video optional.

## Final steps for the user (hand over verbatim)
1. ASC > app > version: select the uploaded build, fill What's New, screenshots, description, keywords, support URL.
2. Pricing & availability (user decides price/territories). 3. "Add for Review" → "Submit" (user clicks). 4. Choose manual or automatic release after approval (review typically 1–2 days).
After it's live: `.game/gs set release.ios.status live` (and `release.macos.status`).
