# Azarga on the Macs of a company

For whoever looks after the Macs: how to bring Azarga to them, fix its settings and collect its audit log. What it does with code and accounts is in
[Your code, your accounts, your data](TRUST.md).

## 1. Bring the app to the Macs

`studio/app/build_app.sh --package` makes a universal app and puts it into `studio/app/dist/`:

| File | For |
|---|---|
| `Azarga-VERSION.dmg`, `Azarga-VERSION.zip` | The app, for people and for your device management |
| `SHA256SUMS` | The checksums of both |
| `Azarga-VERSION.cdx.json` | What the app consists of (CycloneDX), for your scanner |

Set `STUDIO_SIGN_ID` and `STUDIO_NOTARY_PROFILE` to sign it with your own Developer ID and have Apple notarize it. Without them it is signed ad hoc, and
each Mac has to allow it by hand. `STUDIO_BUNDLE_ID` gives your build an identifier of its own; the profile below keeps the name it has.

Each person needs a sign-in or an API key for Claude Code or Codex, and Xcode or its Command Line Tools.

## 2. Fix the settings

A configuration profile fixes settings, from any device management that can send one. `studio managed --example Azarga.mobileconfig` writes a strict one
to start from. Its payload type is `io.github.0123azhar.azarga`, and it has one key, `Settings`, a dictionary of settings by their names:

```xml
<key>Settings</key>
<dict>
  <key>security.providers</key><array><string>claude</string></array>
  <key>security.sign_in</key><string>key</string>
  <key>security.remote.allowed</key><false/>
</dict>
```

| Setting | Values | What it does |
|---|---|---|
| `security.providers` | list, such as `claude`, `codex` | Only these agents run. An empty list allows every one |
| `security.sign_in` | `any`, `key`, `plan` | `key`: agents run only on an API key, `plan`: only on a subscription |
| `security.remote.allowed` | true, false | Whether the studio may be reached over the internet. False also ends what is running, within half a minute |
| `security.remote.approvals` | true, false | Whether a remote app may approve a release, signing or an upload |
| `security.remote.diagnostics` | true, false | Whether a remote app may query the database and read logs |
| `security.phone.allowed` | true, false | Whether the phone chat runs, which goes over Telegram |
| `security.desktop_control.enabled` | false | Agents never see the whole screen or use the mouse and keyboard in other apps |
| `security.audit_file` | path, `~` is the person's home folder | Where the audit log is written as JSON lines |
| `terminal.sandbox`, `terminal.network` | true, false | The sandbox around the agents' commands, and whether they reach the network |
| `updates` | true, false | Whether a signed download asks for new versions. False when you distribute the app yourself |

Every other setting of [`Config.swift`](../../studio/app/Sources/StudioCore/Composition/Config.swift) can be fixed in the same way, for instance
`reserve.five_hour` or `rag.approved_domains`.

**How it behaves.** What the profile says stands over what a person stored. Nobody can change it in the window, with a command or through an agent; they
are told that the organisation manages it. It takes effect within seconds, without a restart. When the profile goes, the person's own settings count
again. Only a value that a profile forces counts, so `defaults write` changes nothing.

**When something is wrong with it.** A name that Azarga does not know is shown on the **Privacy & Security** page and by `studio managed`, which then
fails. When `Settings` is not a dictionary, no work starts, because a rule that nobody can read would otherwise not hold in silence.

Check it on one Mac:

```sh
studio managed       # what is fixed, with the values
studio security      # what is allowed now, and what is open
```

## 3. Collect the audit log

With `security.audit_file` the studio adds its new audit entries to that file once a minute, while the app or the scheduler runs. `studio audit-export
FILE` does it at once. One line is one entry:

```json
{"actor":"owner","data":{"key":"security.remote.approvals","value":false},"event":"security.change","hash":"9f2c…","prev_hash":"41d0…","seq":812,"time":"2026-12-26T04:21:16.123Z","ts":1798258876.123}
```

- **Nothing is lost or doubled.** The studio reads in the file where it ended. After your collector has moved the file away, the new one goes on with the
  next entry.
- **It can be checked again.** `hash` is the SHA-256 of `prev_hash` followed by the entry's `actor`, `data`, `event`, `project`, `ref`, `ts` and `work` (the
  file's `work_id`) as compact JSON with sorted keys and `null` for what is missing. An entry that was changed or taken out breaks the chain.
- **Secrets are taken out** before an entry is stored. That is a net and no guarantee, so treat the file as confidential.

Events that are worth an alert: `security.change`, `provider.account`, `provider.onboarded`, `remote.start`, `remote.signin`, `approval.used`, `release.done`, `component.toggle`.

## What it does not do

- There is no console that shows all your Macs. The audit log and your device management are the way to see them.
- A profile holds for Azarga as you distribute it. Somebody with administrator rights can remove a profile that is removable, and anybody who may run
  their own programs can build a changed copy from the source. Restrict that with your device management.
- Rules for a single app (which checks must pass, what agents may write) are not in the profile: `studio policy APP`.
