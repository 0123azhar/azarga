# {{NAME}}

Apple-platform app (iOS, iPadOS, macOS) made with the game-studio toolkit. Works the same in Claude Code and Codex.

## Layout
- `App/`: Swift sources, assets and `PrivacyInfo.xcprivacy`. `Tests/`: XCTest unit tests (they run inside the app, `@testable import {{PRODUCT}}`).
- `App.xcodeproj` uses folder-synchronized groups: add or remove files under `App/` and `Tests/` and they are built automatically. **Never edit `project.pbxproj`.** Build settings live in `Config/*.xcconfig`. Info.plist keys: use `INFOPLIST_KEY_<Key>` only for keys Xcode knows; it silently drops the rest, so put others (e.g. `NSAlarmKitUsageDescription`) in `Config/Info.plist`. The studio's build check fails when a declared or code-required key is missing from the built app.
- Scheme `App`. Mac tests: `xcodebuild test -project App.xcodeproj -scheme App -destination platform=macOS`. iOS compile check: `xcodebuild build -project App.xcodeproj -scheme App -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO`.
- `docs/`: research, decisions, plan, QA notes. `store/`: listing and release material.

## Rules
- Keep app rules in plain value types with unit tests; keep SwiftUI views thin. Support touch, keyboard and pointer input, Dynamic Type and VoiceOver labels.
- Use current APIs for the deployment target in `Config/Base.xcconfig`; guard anything newer with `if #available` and a fallback.
- Verify with the build and test commands (or the studio's `apple_build` / `apple_test` tools) before you say a task is done.
- Hardware proof: acceptance criteria have ids (AC1…). For one that must be proven on a real device, call `StudioProbe.check("AC2", passed, "what was observed")` (`App/StudioProbe.swift`) where the app itself can observe the outcome; it does nothing unless the studio's device run sets `STUDIO_PROBE=1`. Never report a pass the code did not observe.
- When the studio runs you as an agent: change files only where the task allows, **do not commit** (the studio commits after checking your work), and return the requested result.
- Project state lives in `.game/` and is changed only with `.game/gs`.

## Human gates (always ask the owner first)
Money, accounts and agreements, privacy and age-rating answers, App Review submission, public release, deleting builds, anything public.
