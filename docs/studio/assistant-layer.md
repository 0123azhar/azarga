# Assistant layer (owner change 4)

Checked 2026-11-14 against the official documentation and the CLIs installed on this Mac.

## The three tests

1. Can a local program trigger a phone notification through a supported interface?
2. Can the phone show studio status?
3. Can a reply be tied to the owner's account and reach the studio as data?

| Option | 1. Notify | 2. Status | 3. Authenticated reply | Verdict |
|---|---|---|---|---|
| **Claude Code Remote Control** + mobile push | **Yes, indirectly.** Push notifications are sent "when Claude decides" or when an action is required, while Remote Control is connected (enabled in `/config`). The studio writes to its outbox. A long-running `studio-assistant` session polls `studio_status` on a session-scoped schedule and decides to push. | **Yes.** The phone uses the same session through the Claude app, which can call read-only studio tools. | **Partial.** Remote Control requires the owner's claude.ai login (Pro is eligible; "Require trusted devices" can be turned on). A reply reaches the studio only as text the model reads. The studio cannot prove who typed it, and a prompt injection could forge it. | **Use for notifications and status only.** |
| Claude Code channels (Telegram/Discord/iMessage plugins) | Yes, but through a third-party chat app. iMessage needs Full Disk Access and AppleScript | Yes | Sender allowlist, but replies are still mediated by the model. Custom channels need `--dangerously-load-development-channels` during the research preview | **Not used.** Third-party messaging goes against change 4, and the preview flags are unstable |
| ChatGPT dots | Dots "get in touch" when something needs attention | Through connected apps | Approval rules exist, but only inside ChatGPT | **Unavailable.** Requires Pro, Business Premium or Enterprise; the owner is on Plus. No developer API is documented |
| Codex remote access (ChatGPT mobile app ↔ ChatGPT desktop host) | Only for Codex tasks that finish or need attention | Codex threads only | Same ChatGPT account, relay, MFA/passkey; approvals apply to Codex commands, not studio actions | **Optional.** For steering Codex threads only. Setup happens in the desktop app (Settings > Connections, QR code), not from the CLI. The CLI's `codex remote-control` is marked experimental. Not used for studio notifications |

## Design

- **Notify:** `Notify.swift` drivers are `local` (outbox file plus terminal), `claude-rc` (the outbox is read by the assistant session, which pushes) and `sim` (tests). Blocking items go out at once; everything else is batched.
- **Assistant session:** `claude remote-control --name studio-assistant` runs in the studio home. Its MCP config contains only `studio mcp --role assistant --project <slug>` (one entry per project, the `studio` binary inside `~/Applications/Game Studio.app`), with these tools: `studio_status`, `usage_status`, `pending_approvals` (summary and digest, **never the code**). It polls cheaply on Haiku at a long interval. Each poll uses Claude quota, so the interval is set in config and the scheduler suspends polling when the Claude reserve is reached.
- **Approve:** the paired remote owner may approve through the owner MCP/JSON API; the service reads the one-time code internally, records the remote channel, and never returns the code. `approvals.respond()` verifies channel identity, and `release.execute()` re-checks the exact digest at action time. The local `studio approve <code>` path remains available.
- **Gap, stated plainly:** no first-party option tested here lets the owner approve from the phone with an identity the studio can verify. Phone approval becomes possible only if a first-party interface delivers the owner's reply to the studio as authenticated data, without a model in between. Re-check Claude Code channels after the preview ends, and re-check ChatGPT dots if the plan changes.

## Direct phone push (added 2026-11-14, owner request)

The Remote Control route only pushes while an assistant session is connected and the model decides to, which the owner found unreliable. `Notify.swift` therefore has two direct push channels that need no session and no model:

| Channel | Path | Trade-off |
|---|---|---|
| `ntfy` | HTTPS POST to an ntfy server; the ntfy phone app subscribes to a private random topic | Third-party relay (ntfy.sh by default; `--server` points at a self-hosted one). Anyone who knows the topic can read it, so the topic is unguessable and bodies are redacted |
| `imessage` | Messages on this Mac via `osascript` | First-party Apple, but needs the Automation permission, and a message to your own Apple ID may not show a banner |

This departs from change 4's first-party preference for delivery only. State, approvals and codes stay in the studio: pushes are one-way, carry no approval code, and approval is still `studio approve <code>` on the Mac. Failed pushes are retried on each scheduler round (6 attempts) and every attempt is audited as `notify.push`. Setup: `studio notify-setup ntfy` (or `notify-setup imessage --to …`), then `studio notify-test`.

## Owner actions needed before the doctor test

- In the Claude app: allow notifications. In a Claude Code session: `/config`, then **Push when Claude decides**.
- Optional: turn on **Require trusted devices** in the claude.ai account settings.
- Optional (Codex): ChatGPT desktop app, Settings > Connections, pair the phone.

## Sources (read 2026-11-14)

- code.claude.com/docs/en/remote-control (plans, push notifications, limitations, trusted devices)
- code.claude.com/docs/en/channels (research preview, sender allowlist, permission relay)
- chatgpt.com/features/dots (plans, surfaces, approvals)
- learn.chatgpt.com/docs/remote-connections (hosts, QR pairing, phone capabilities, same-account auth)
