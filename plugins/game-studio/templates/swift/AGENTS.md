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
- Hardware proof: acceptance criteria have ids (AC1…). For one that must be proven on a real device, call `StudioProbe.check("W12.AC2", passed, "what was observed")` with the number of the work item (`App/StudioProbe.swift`) where the app itself can observe the outcome; it does nothing unless the studio's device run sets `STUDIO_PROBE=1`. Never report a pass the code did not observe.
- When the studio runs you as an agent: change files only where the task allows, **do not commit** (the studio commits after checking your work), and return the requested result.
- Project state lives in `.game/` and is changed only with `.game/gs`.

## Platform facts
From Apple's documentation; the page is named in brackets.
- **An alarm is an AlarmKit alarm** (iOS and iPadOS 26 or later, not macOS): it overrides silent mode and Focus ("Scheduling an alarm with AlarmKit"). A local notification is no substitute: only a `.critical` one ignores the mute switch, with an entitlement that Apple has to approve, and people can turn off `.timeSensitive` ones (`UNNotificationInterruptionLevel`).
- AlarmKit schedules nothing while `NSAlarmKitUsageDescription` is missing or empty (`Config/Info.plist`). An alarm with a countdown needs a widget extension, or the system may dismiss it without alerting.
- **A notification sound** is an aiff, wav or caf file with Linear PCM, MA4, µLaw or aLaw audio, shorter than 30 seconds (a longer one plays the default sound), in the app's bundle or in `Library/Sounds` of its container (`UNNotificationSound`). AAC, which voice recordings often are, is not on that list: convert it first. AlarmKit looks for its sounds in the same two places.
- **The path of the app's container changes** with an update. Save file names relative to `Documents` or `Library` and build the URL at run time; a saved absolute path or URL stops working (TN2285).
- **What the app has scheduled stays scheduled**: a repeating notification until the app cancels it ("Scheduling a notification locally from your app"), an alarm until it is stopped or cancelled (`AlarmManager`; a one-time alarm that has gone off is no longer in its list). At launch, compare `pendingNotificationRequests()` and `AlarmManager.shared.alarms` with what the app wants now and cancel the rest, or what an earlier version scheduled may still go off.
- **The app identifier** (`PRODUCT_BUNDLE_IDENTIFIER` in `Config/App.xcconfig`) cannot change after the first upload to App Store Connect (`CFBundleIdentifier`). One that starts with `com.example.` is a placeholder: the owner sets the real one with `studio bundle`, never you.

## Human gates (always ask the owner first)
Money, accounts and agreements, privacy and age-rating answers, App Review submission, public release, deleting builds, anything public.
