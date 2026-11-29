---
name: store-listing
description: Steam and App Store listing copy limits, asset sizes, keyword/tag strategy, screenshot & trailer shot lists, press kit for game-studio projects.
---
# Store listings

Files: `store/steam.md`, `store/appstore.md`, `store/presskit.md`, media in `store/media/<platform>/`. Annotate each text field with its character count.

## Steam
| field | limit / size |
|---|---|
| short description | ≤300 chars |
| about this game | long form, use headers + GIFs; first 2 lines must sell the hook |
| tags | up to 20; choose by genre + mechanics + mood; first 5 most important |
| header capsule | 920x430 |
| small capsule | 462x174 |
| main capsule | 1232x706 |
| vertical capsule | 748x896 |
| library capsule | 600x900 |
| library hero | 3840x1240 (no text/logo) |
| library logo | 1280x720 (transparent PNG) |
| page background | 1438x810 (optional) |
| screenshots | ≥5, 1920x1080 (16:9), gameplay only |
| trailer | 30–90 s, gameplay in first 5 s, 1080p+ |
Capsule art must show the game's name legibly at small sizes; no review quotes/awards on capsules beyond what Valve allows.

## App Store (iOS/iPadOS/macOS)
| field | limit |
|---|---|
| app name | ≤30 chars |
| subtitle | ≤30 chars |
| keywords | ≤100 chars, comma-separated, no spaces after commas, don't repeat words from the name |
| promotional text | ≤170 chars (editable without review) |
| description | ≤4000 chars |
| what's new | ≤4000 chars |
| screenshots | iPhone 6.9" 1320x2868, iPad 13" 2064x2752 (portrait or swapped for landscape), Mac 2880x1800; up to 10 each |
| app preview video | 15–30 s, optional |
| support URL, privacy policy URL | required |

## Process
1. Messaging: hook line, 3 pillars, target player — reuse docs/pitch.md.
2. Shot list: 6–8 moments that show the core loop, progression, variety, UI clarity.
3. Capture: `.game/gs run capture res://scenes/<showcase>.tscn 15 1920x1080` (and 2868x1320, 2752x2064 for Apple). A dedicated `showcase` scene with scripted camera/AI makes captures repeatable.
4. Capsules/key art: brief for the artist (gs-artist) or user; must be original art.
5. Localise name/subtitle/keywords for top markets if budget allows (EN, DE, FR, ES, JA, ZH-Hans, KO, PT-BR).
