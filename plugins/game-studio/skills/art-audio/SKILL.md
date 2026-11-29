---
name: art-audio
description: Art & audio production for game-studio projects — style guides, asset lists, procedural/placeholder generation, CC0 sourcing and license tracking, icon pipeline, audio specs.
---
# Art & audio

## Direction (docs/assets.md)
Style keywords, palette (6–8 hex values, colour-blind checked), resolution & pixel density (target 1080p; UI at 2x for iPad Retina), animation budget, font (OFL-licensed, e.g. Google Fonts), and an asset table: `name | type | size | state(placeholder/final) | source`.

## Cheap generation options
- Shapes/UI/icons: hand-written SVG (Godot imports SVG; set scale in import).
- Sprites/tiles: Python stdlib PNG writer or Pillow if installed; deterministic seeds.
- Shaders for backgrounds, particles, juice (cheap, resolution independent).
- SFX: generate with a small Python synth (square/saw/noise + envelopes) → WAV; or jsfxr-style presets.
- Music: CC0 loops or commissioned; keep stems OGG, loop points set in import.

## Sourcing (record each in assets/LICENSES.md)
CC0/public domain preferred: kenney.nl, opengameart.org (filter CC0), freesound.org (CC0 filter), Google Fonts (OFL). CC-BY allowed with credits screen. Never: ripped assets, unclear licenses, "free for personal use", or anything imitating an existing franchise.

## Specs
- Textures power-of-two not required; keep atlases ≤4096. Pixel art: Nearest filter, integer scaling.
- Audio: SFX WAV 44.1k mono short; music OGG ~128–160 kbps; loudness ≈ −16 LUFS music, −14 SFX peaks; buses Master/Music/SFX/UI.
- App icon: 1024x1024 master, no transparency for iOS, readable at 29pt; `.game/gs run make_icons <master.png>` produces all variants.

## Handing off to humans/image models
Write a brief per asset: purpose, exact pixel size, palette, style refs (describe, don't name another game's IP), file name/path, deadline. Track as tasks owned by artist.
