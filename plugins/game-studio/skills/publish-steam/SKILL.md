---
name: publish-steam
description: Steam release pipeline — Steamworks setup, depots, steamcmd uploads, beta branches, store page and review timeline, launch steps.
---
# Publishing on Steam

## One-time (user does these in a browser; agent prepares the checklist)
1. Steamworks partner account + tax/bank info; pay Steam Direct fee ($100/app, recoupable after $1k revenue).
2. Create the app → note App ID; depots are created per OS (default depot ids = AppID+1, +2…). Record:
   `.game/gs set release.steam.app_id <id>` and `.game/gs set release.steam.depots '{"win":<id>,"mac":<id>,"linux":<id>}'` (only OSes you ship).
3. Create a dedicated **builder** Steam account with only "Edit App Metadata / Publish App Changes To Steam" permissions; user logs in once interactively for Steam Guard: `steamcmd +login <user> +quit`. Then `export STEAM_BUILDER_USER=<user>` (credentials are cached; never store the password).
4. Steamworks > Installation: launch options per OS (exe name, mac `.app` path), Steam Cloud (Auto-Cloud on `user://` path), achievements (ids must match code).

## Timeline facts
- Store page must be live as "Coming Soon" ≥2 weeks before release; store page review and build review each take a few business days. Plan release-prep accordingly.
- Steam Next Fest / wishlists matter: get the Coming Soon page up as early as the vertical slice.

## Upload
1. Builds into `build/steam/{win,linux,mac}/` (mac: unzipped, notarized `.app`).
2. `.game/gs run steam_upload --dry` to inspect VDFs, then `.game/gs run steam_upload --branch beta`.
3. Default branch cannot be set by steamcmd — user goes to Steamworks > SteamPipe > Builds, sets the build live on `default` (after testing the beta branch with a key / password-protected branch).

## Store page assets (see store-listing skill for sizes & copy limits)
Capsules (header, small, main, vertical, library capsule/hero/logo), ≥5 screenshots 1920x1080, trailer, short description ≤300 chars, tags, content survey, system requirements, price (user decides).

## Final steps for the user (hand these over verbatim)
1. Review build on beta branch (Steam client > Properties > Betas).
2. Steamworks: promote build to default. 3. Submit store page + build for review. 4. After approval, press "Release App" at launch time.
After release: `.game/gs set release.steam.status live`.

## Steam Deck
Target "Verified": default controller config (Steam Input gamepad), 1280x800 readable text, no launcher, works offline, on-screen keyboard for text entry.
