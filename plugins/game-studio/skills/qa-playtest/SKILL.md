---
name: qa-playtest
description: QA procedures for game-studio projects — smoke checks, GUT tests, bug severity, playtest protocol, per-platform release test matrix, post-launch triage.
---
# QA & playtesting

## Automated
- `.game/gs run check` = import + headless boot (BOOT_OK marker, no SCRIPT ERROR) + GUT tests. Must be green before any task closes.
- Write GUT tests for pure logic (scoring, progression, save/load round-trip, RNG with fixed seed). Keep each test file <150 lines.
- Bot playtest: a `tests/bot_*.gd` scene that drives inputs via `Input.action_press` for N seconds and asserts no errors / reaches a state.

## Severity
P0 crash, data loss, softlock, store-rejection risk · P1 core feature broken, major perf drop · P2 noticeable bug with workaround · P3 cosmetic/text.
Release bar: zero P0/P1 open.

## Playtest protocol (docs/playtest.md)
Session table: date, build (`gs version`), tester type, platform, findings (what happened / expected / severity / suggestion). Measure: time-to-fun, first-fail point, quit point, confusion moments.

## Release test matrix (release-prep)
| check | win | linux/Deck | mac (notarized) | iPhone | iPad |
|---|---|---|---|---|---|
| clean install & first launch | | | | | |
| save/load + cloud sync | | | | | |
| input: kb/mouse, gamepad, touch | | | | | |
| resolution/aspect/safe area | | | | | |
| suspend/resume, alt-tab, background | | | | | |
| offline launch | | | | | |
| 30-min soak, memory stable | | | | | |
| achievements/Game Center | | | | | |
Mac Gatekeeper check: `spctl -a -vvv -t exec <app>` → "accepted, source=Notarized Developer ID".

## Post-launch
Weekly: read store reviews (summarise themes, not quotes), crash reports (Xcode Organizer / Steam error reports), file bugs, propose patch list to producer.
