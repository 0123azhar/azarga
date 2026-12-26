# Your code, your accounts, your data

For whoever has to say yes before azarga touches a real project: an owner, a team lead, a security reviewer. Every answer can be checked, in the
code or with the command that stands beside it.

**In short.** The studio runs on your Mac. There is no azarga server, no azarga account and no telemetry. Your code goes to the model provider that you
choose, through that provider's own command line, under your agreement with that provider. Agents cannot commit, sign, upload or approve. What leaves
for the App Store or is merged on GitHub needs your yes for exactly that version, and every step is in a log that shows when somebody has changed it.

## What leaves the Mac

| To | What | When | Switch it off |
|---|---|---|---|
| Your model provider: Anthropic, OpenAI, Google, or your own gateway | The task, the code that the agent reads, the output of its commands | While an agent works | **Connections**: only the providers you add are used. Per app: `studio policy APP --set '{"providers": ["claude"]}'` |
| Your model provider | The question how much of your plan is used. Claude Code and Codex ask it themselves, with the sign-in that they keep: the studio opens no sign-in and holds no token. The answer is a percentage | At most every 5 minutes while the studio runs, only for an agent on a plan | `studio components plan_usage --off` |
| A search engine and the pages it finds | Search words and addresses, chosen by the research agent | When a step looks something up | `studio components web --off` |
| GitHub | Commits, branches, pull requests | Only if you turn the Factory on for an app, or create a repository with `--github` | Off until you turn it on |
| App Store Connect | A signed request that checks your key | Only after `studio apple connect`. The studio's own releases are dry runs for now | Off until you connect it |
| Telegram, ntfy, iMessage | Messages to you, with secrets taken out | Only if you set one up | Off until you set it up |
| Cloudflare | The studio's remote page, for example for ChatGPT on your phone | Only while remote access runs | Off until you start it: `studio remote stop` |
| GitHub | The question whether there is a newer version: a download of `update.json` from the releases page, without anything about you or your work | Once a day, and only from a signed download. An app that you built never asks | `studio components updates --off` |
| npm, GitHub, Hugging Face | Downloads: the agents' command lines (a pinned version, checked against its SHA-512), the SwilChain package, the optional search model | When you press Install, build, or run `embed_model.sh` | Install them yourself |

What a provider does with what it receives, how long it keeps it and whether it trains on it, is a matter of your plan with that provider. For company
code, use the plan or the API key that your company has an agreement for (see [In a company](#in-a-company)).

## What an agent may do

| | |
|---|---|
| **Files** | It writes only in the folders of its role within the app's folder, never in `.git`. A change anywhere else is taken back, and the log says so. |
| **Commands** | They run in a macOS sandbox. They write only to the app's folder, temporary folders and build caches. They cannot read `.ssh`, `.aws`, `.gnupg`, `.netrc`, the settings of the GitHub CLI, Docker and Kubernetes, Keychains, cookies, or the studio's own data. They have no network beyond this Mac, unless you set `terminal.network`. |
| **Git, signing, release** | No agent commits, signs, uploads or approves. The studio commits, and names the work item, the provider and the route in each commit. |
| **Screen and mouse** | Off. When you turn it on, a frame stands around every display with a **Stop** button, it ends by itself after an hour, and it is refused while a password manager is open. |
| **Your keys** | An API key is in the macOS Keychain and only the runs of its provider get it. Keys in your environment are taken out before an agent starts. |

**Know the limits.** `studio security` shows the present state of all this. What it does not do:

- The sandbox keeps an agent's commands from writing elsewhere and from reading credentials, but not from reading other files of your macOS account.
- What agents write is also run. The studio builds and tests the app with the rights of your account, outside the sandbox, as Xcode does when you press
  Test. The same holds for an app that you open.
- Gemini CLI has a shell of its own outside the sandbox. Where you need the sandbox, leave it out:
  `studio policy APP --set '{"providers": ["claude","codex"]}'`.

Where that is not enough, give the studio a macOS account or a Mac of its own, without access to anything that it does not need.

## What needs your yes

- **A release** is approved for one bundle identifier, version, build, commit and store text. The approval is used once and ends after 24 hours. When
  anything has changed since, even one line of documentation, it no longer counts.
- **A merge** by the Factory in its trial mode. In its automatic mode still for files that decide over others (`.github`, `.claude`, `.codex`,
  `AGENTS.md`, `CLAUDE.md` and what you add with `--protect`), and whenever a check or the review is not clean.
- **Done.** Work ends with proof for each thing you asked for: a test that passed on that very commit, a run on a device, or your own word. An agent's
  "it works" is not proof. `studio proof N` shows what there is.

## What is written down

- Each step, decision, approval and change of a setting is an entry in the audit log. An entry contains the hash of the one before it, so a later change
  breaks the chain: `studio audit-verify`. That shows a change; it cannot stop somebody who has full access to your Mac from writing a new log.
- Secrets are taken out of texts before they are stored, by the names of keys and by the look of known tokens. That is a net and no guarantee.
- For each run: provider, model, tokens, cost, how long it took. `studio diag cost N` and the **Usage** page show them.

## Where it is kept

- Everything is in `~/.game-studio`, readable by your macOS account only (0700, the database and the settings 0600). The database is SQLite and is not
  encrypted by itself: FileVault does that.
- Your repository stays yours. The studio works in a copy of it (a git worktree) on a branch of its own, unless you let it work in your folder.
- Screenshots of the desktop are deleted after a day. Test results are kept for two days after an item ends, and `studio diag disk` shows what takes space.
- To remove it: delete the app and `~/.game-studio`, and in the Keychain the entries that begin with `game-studio`.

## What it may cost

The studio stops before a plan is used up: by default it keeps 20 % of every five-hour window and 10 % of every week for you. With an API key you set an
amount for the month, and no run starts beyond it. Each work item has a limit of tokens; one that reaches it stops and asks.

## In a company

- **Provider and key.** `studio connections key PROVIDER --url GATEWAY --limit AMOUNT` runs an agent on your company's key and through your gateway.
  Whether a personal plan may be used for automated work at your company is a question for the provider's terms, and a key of your own answers it.
- **Your own signed build.** `studio/app/build_app.sh --package` makes a universal disk image. With `STUDIO_SIGN_ID` and `STUDIO_NOTARY_PROFILE` it is
  signed with your Developer ID and notarized, ready for your device management, and a list of its parts (CycloneDX) lies beside it. There is no official
  signed build yet.
- **Rules for every Mac.** A configuration profile from your device management fixes settings that nobody can change in the studio: which agents may run,
  that they run only on an API key, remote access, phone chat, desktop control, the sandbox. See [Azarga on the Macs of a company](MANAGED.md).
- **The audit log in your own system.** `security.audit_file` or `studio audit-export FILE` writes it as JSON lines for a log collector, and its chain of
  hashes can be checked there again.
- **Rules per app.** `studio policy APP` holds what agents may write, which checks have to pass, which providers are allowed and what they must know.
- **Review.** It is all source code under the MIT licence, with one dependency by the same author. `studio/app/check.sh pinned` runs its tests, without
  an account and without a network connection to any provider. What the studio writes into your repository is yours (see `NOTICE.md`).

**What it does not have.** One Mac and one owner: no console that shows all Macs, no single sign-on, no roles for several people. No certificate such as
SOC 2 or ISO 27001 and no support contract. It is a source preview, and only the latest revision gets security fixes.
Vulnerabilities go through `SECURITY.md`.
