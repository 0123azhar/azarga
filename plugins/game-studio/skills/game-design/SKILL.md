---
name: game-design
description: Templates and checklists for game pitches, GDDs, core loops, progression, controls and scope control in game-studio projects.
---
# Game design kit

## Pitch (docs/pitch.md, ≤1 page)
Title (working) · One-line hook · Genre/subgenre · Player fantasy · Core loop (verb → reward → upgrade) · Session length · Audience & comparables (3) · Platforms & input · Monetisation (premium price band / F2P model) · Scope: content count, est. weeks · Biggest risk + how the prototype tests it.

## GDD
Start from docs/gdd.md (scaffolded). Fill top-down; each section a table or ≤10 bullets. Tunables go in `data/*.json` or `.tres` and the GDD references the file, not numbers.

## Scope rules for a tiny team
- One core loop, ≤3 interacting systems at launch. Cut anything not serving the hook.
- Vertical slice = 1 level/mode at final quality incl. menus, audio, save — proves the whole pipeline.
- Prefer systemic/procedural content over hand-authored volume.
- Every feature row: platform impact (touch? gamepad? Steam Deck screen 1280x800?).

## Platform UX checklist
- iOS/iPadOS: safe areas & notch, touch targets ≥44pt, no hover reliance, pause on background, haptics optional, portrait vs landscape decided, iPad aspect 4:3 + split view not required for games (set requires-full-screen).
- macOS/Steam: kb+mouse and gamepad (Steam Input), rebindable keys, windowed/fullscreen toggle, Steam Deck readable text (≥9px at 1280x800).
- All: settings (audio buses, text size, colour-blind safe palette, reduced motion, subtitles), pause anywhere, autosave.

## Balance/progression
Define curves as formulas in data (e.g. xp(n)=a*n^b) and include a table of the first 10 values. Target first-session: tutorial ≤2 min, first win ≤5 min.

## Originality
Mechanics can be genre-standard; names, characters, worlds, art and level layouts must be original.
