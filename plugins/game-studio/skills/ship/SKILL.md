---
name: ship
description: Build, sign and upload the current game to one or more stores (steam, ios, ipados, macos-appstore, macos-direct). Prepares submission; the user approves the final submit/release.
argument-hint: "<platform...|all> [--bump patch|build]"
disable-model-invocation: true
---
Ship $ARGUMENTS for the current project.

1. Resolve platforms (`all` = `.game/gs get platforms`). Note: `ios` and `ipados` ship as ONE universal app.
2. Delegate to the **gs-release** agent with: platforms, bump type (default: `build` if this version was already uploaded, else none), and "follow your process; stop at the first missing prerequisite".
   Independent store uploads (Steam vs Apple) may run as two gs-release agents in parallel.
3. When it returns:
   - Blocked on prerequisites → show the user the exact checklist it produced (accounts, certs, env vars). Offer to continue once done.
   - Uploaded → list what the user must do in the web consoles (from publish-steam / publish-apple "final steps"), and ask before any action that submits for review or releases.
4. After the user confirms a store went live: `.game/gs set release.<platform>.status live` and `.game/gs log "<platform> live v<x>"`.
