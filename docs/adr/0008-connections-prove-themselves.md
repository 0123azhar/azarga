# ADR-0008: Connections prove themselves

- Status: proposed, 2026-12-25.
- Scope: `ConfigFile`, `Harness`, `Connections`, `ConnectionCheck` and `ConnectionBoard` in `studio/app/Sources/StudioCore/Surfaces`, `Accounts` and `GeminiHome` in
  `Models`, the Connections page, `studio connections`, the owner tool `connections`.

## Context

What the studio is connected to was spread over five places: two pictures and a sheet on Home, a list of providers behind Run settings, and the Remote access page.
They showed what was configured, not whether it worked:

- A dot was green while an app ran, and grey for an app that could not start the studio, because its entry named a copy that was deleted, or was switched off inside it.
- Writing an entry parsed the app's file and wrote it anew: sorted, without the owner's comments, and refused when it had any (Zed, VS Code). For Codex, disconnecting left
  the settings of single tools behind. Codex then took them for a server without a command and did not start at all.
- An agent could only run on the plan that its command line was signed in to. An organisation that pays by API key, or through a gateway, could not use the studio.
- Gemini CLI 0.68 skips a settings file that is passed to it from a folder which is not the system's, so its agents had none of the studio's tools.

## Decision

1. **One page, and each product is a row** with one word for its state (live, ready, waits, needs you, off) and one line that says why. What needs the owner is at the top,
   with the one button that puts it right. Home shows that part only. A picture shows what asks the studio and what works for it, as thick as it was used in seven days.
2. **A connection is proven by using it.** The check starts what the app would start, with the folders that an app opened from the Finder has, and asks for the tools. Where the
   app has a command for it (Claude Code, Codex), its own word counts too: the rules of an organisation show there. An answer counts only for the entry it was given for.
3. **Another app's file is changed in place.** Only the studio's entry changes; comments, order and layout stay. A link stays a link, the file keeps its rights, a copy is kept, and a
   file that the app writes in the same moment is read again. What the owner added to the entry stays.
4. **Fourteen apps are described, not coded.** `Harness.all` says where each keeps its list, how it writes an entry and what makes it read a new one.
5. **An agent runs on its plan or on an API key, as the owner chooses.** The key is checked with the provider's free list of models, goes into the Keychain and is given to the runs of
   that agent only. Every other way of paying is taken out of their environment. Without the key, or at the monthly limit, the agent takes no work. It never falls back to the plan.
   A plan that is used up does not stop the key, nor the other way round. A new key keeps the gateway and the limit of the one before.
6. **A key is set only by the owner on the Mac**, in the window or by `studio connections key`, which reads it from the terminal or a pipe. The owner tools have no way to do it.
7. **Each run of Gemini CLI has a home of its own** with the run's servers. Its sign-in is a link to the owner's, and conversations stay with the studio's data.
8. **The command, the tool and the page use one function** (`Connections.act`), so an agent that is asked "is everything connected" says what the page says.
9. **An agent and the app of the same product are two connections.** Switching the agent off, or signing it out, leaves the app's entry as it is.
10. **A tool server's secret is a name in the studio's data and a value in the Keychain.** A variable for a command, a header for an address. Arguments and settings files hold only
    the name; the run that starts the server gets the value in its environment. A name that would change the agent itself (who pays, which programs it finds) is refused, and a secret
    goes only to an https address or to this Mac. A server whose secret is gone is left out of the runs, and the page says so.

## What others allow

- Anthropic asks products that are built on Claude to use API keys. People may sign in to the unmodified Claude Code with a plan of their own, and that is all the studio starts. Whoever
  offers the studio to others should have them use a key. No product may keep or pass on a sign-in to Claude, so the studio never opens one: how much of a plan is used it asks of Claude Code and Codex
  themselves (`PlanUsage`: `claude -p /usage`, the app-server of Codex). Until December 2026 it read their sign-ins from the Keychain and asked undocumented addresses with them.
- Google does not allow other software to use the sign-in of Gemini CLI, so a product uses a key there too.
- The page names other makers' products and shows the icon of an app that is installed. It uses no logos of its own accord.

## Limits

- Claude Code reports what a run cost, so its limit is in dollars. Codex and Gemini CLI report tokens, so theirs is in tokens. A run that has started is not stopped by a limit. One that
  is cancelled or runs out of time reports nothing: after 20 seconds it counts like the month's average run.
- The key is in the environment of the agent's process, as each of these tools expects. The studio's terminal hides it and its sandbox hides the Keychain, but a program that an agent writes
  could read its own process. Who has to exclude that gives a gateway's token that is worth little elsewhere.
- A tool server's secret is in the environment of the whole agent, so the agent and its other servers could read it. Two servers that start as commands cannot use one variable with
  different values.
- A key can have about 3,800 characters: `security` cuts a longer line without a word, so the studio refuses it.
- opencode's entry follows its documentation (versions 1 and 2 have it in different places) and was not tried with the app. The others with a command line were:
  Claude Code, Codex, Gemini CLI, Qwen Code.
