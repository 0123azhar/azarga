# ADR-0010: A download that updates itself, and rules that a company sets

- Status: proposed, 2026-12-26.
- Scope: `AppBundle`, `AppUpdate`, `Managed` and `AuditLog` in `studio/app/Sources/StudioCore/Composition`, `build_app.sh`, `release_files.py`, `release.sh`, the
  security checkup, `studio update`, `studio managed`, `studio audit-export`.

## Context

azarga had to be built by whoever wanted to use it. That excludes most people, and everybody in a company where an administrator installs the programs. The app
had another name than the project, an identifier that nobody owns (`local.…`), and no way to a newer version but git. A company could read what leaves the Mac, but
could fix nothing: each setting was the owner's, and the audit log stayed in a database that no collector reads.

## Decision

1. **The app is called Azarga** and has the identifier `io.github.0123azhar.azarga`. The command `studio`, `~/.game-studio`, the plugin and the server names stay,
   because other programs and people's scripts point to them. An installed copy leaves a link under its old name.
2. **Only a signed download updates itself.** It asks for one public file a day and sends nothing. It takes only an app with the same Developer ID, the same
   identifier, Apple's notarization and the announced checksum, with a higher version in what the signature covers, that starts on this Mac. It keeps the app before it
   with a copy of the data. A build from source never asks.
3. **A configuration profile stands over every setting.** The studio reads forced values only, so nobody can pretend to be the organisation with `defaults write`.
   The check is in `Config`, below the window, the commands and the agents, so there is no second way in. What cannot be followed stops the work and says so.
4. **The audit log can be a file.** JSON lines, with the hashes of the chain. The file itself says where it ended, so nothing is lost or doubled.
5. **The checks run on GitHub, too,** with the script that runs on a Mac. Signing and publishing stay on the maintainer's Mac, where the certificate is.

## Consequences

- macOS asks for its permissions once more, because the identifier is another one. The identifier must not change after the first signed release.
- `security.providers`, `security.sign_in`, `security.remote.allowed`, `security.phone.allowed` and `security.audit_file` are new, and useful without a profile.
- There is still no console for many Macs, and no single sign-on.

## What would reopen this

- A company that needs rules for single apps from its device management.
- A release that is made on a server: then the certificate has to be there, with everything that guards it.
