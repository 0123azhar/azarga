# Security policy

## Reporting a vulnerability

Report vulnerabilities privately through GitHub. On this repository's **Security** tab, choose **Report a vulnerability**. Do not open a public issue, discussion or pull request for a security problem.

Please include:

- the affected component (Studio app or CLI, owner or role MCP server, remote access, phone chat, the game-studio plugin or the VS Code extension) and the revision you tested
- steps to reproduce, and what an attacker could gain
- whether the problem needs local access, a paired device or a network position

Never paste live tokens, signing material or someone else's data into a report. If a credential was exposed, say so and revoke it first.

The maintainer aims to acknowledge a report within 7 days and to agree a disclosure date with you. Credit is given in the fix's release notes unless you prefer otherwise.

## Supported versions

This is a source preview. Only the latest release and the latest revision of `main` receive security fixes.

## Scope

In scope: code in this repository, including Studio's sandboxing, approval and audit checks, its remote-access and OAuth endpoints, and the data it stores in `~/.game-studio`.

Out of scope: vulnerabilities in tools that Studio runs but does not ship, such as Claude Code, Codex, Xcode, Git and `cloudflared`. Report those to their owners. Vulnerabilities in the SwilChain framework belong in [SwilChain's security policy](https://github.com/0123azhar/swilchain-public/security).
