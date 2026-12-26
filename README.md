# azarga

**AI agents that have to prove it.** Say what your iPhone, iPad or Mac app should do next. Agents plan it, build it, test it and review it on your
Mac, and nothing counts as done before there is proof.

![One feature on its way through the studio: a test fails and is repaired, the review finds what no test had and sends it back, the owner looks at the result, and all three goals are proven](docs/pictures/demo.gif)

An agent that writes code is quick to say "done". azarga is the studio around it: somebody who tests, somebody else who reviews, and a record of what
was really shown. It works with the Claude Code or Codex that you use already, on a copy of your repository, and asks you only what a person has to
decide. It is free, MIT licensed and all source code.

## See it in a minute, without an account

You need a Mac with Xcode 26 or later.

```sh
git clone https://github.com/0123azhar/azarga.git
cd azarga/studio/app
swift build                    # about a minute, once
.build/debug/studio demo
```

A small app gets a feature with three goals. The agents follow a script with two mistakes of the kind that agents make, so it costs nothing. The rest is
real: the commits, the compiler, the tests, the way back, the proof and your own answer. The window above shows it live, the terminal tells it. (Without
Xcode, the Command Line Tools are enough for the terminal: `swift build --product studio`.)

```
Build   ✓ The next tide of the day, and the line that shows it, with 3 tests.
Tests   ✗ 1 test fails: “after the last tide of today, tomorrow's first one is shown” (3 pass)
Build   ✓ The search goes on after midnight.
Tests   ✓ 4 tests pass
Review  ✗ The time is shown in the time zone of the user, not of the harbour
Build   ✓ The clock has the harbour's time zone.
Tests   ✓ 5 tests pass
Review  ✓ The line shows the harbour's own time now, and a test proves it.
You     ✓ you say that it is so
Proof   ✓ 3 of 3 goals are proven
```

## Then with your own app

1. Install Claude Code (`claude`) or the [Codex CLI](https://github.com/openai/codex) (`codex`) and sign in to it, or [use an API key](docs/studio/TRUST.md#in-a-company).
2. Build the app and put it into `~/Applications`:
   ```sh
   ./build_app.sh --install      # in azarga/studio/app; runs all tests first, which takes some minutes
   ```
   Does a test fail on your Mac? That is worth an [issue](https://github.com/0123azhar/azarga/issues). `./build_app.sh` alone still makes the app, in `dist/`.
3. Open **Azarga** and choose **Add app › Use existing repo**, or do it in Terminal:
   ```sh
   alias studio="$HOME/Applications/Azarga.app/Contents/MacOS/studio"
   studio doctor                                   # is everything there that it needs?
   studio adopt ~/Developer/MyApp MyApp --check    # what it finds in your repository; changes nothing
   studio adopt ~/Developer/MyApp MyApp
   studio enqueue MyApp feature "Share a recipe as a PDF"
   studio run --drain
   ```

It reads from your project where the code is, which systems it is for and how it is tested ([what it understands](studio/README.md#your-own-app)). Your
checkout stays as it is: the work happens in a copy on the branch `studio/myapp`. For a new app, press **Create new** or run `studio new NAME`. Set the
beginning of your identifiers first (`studio bundle --prefix com.yourname`), because Apple lets nobody change one after the first upload.

## What you get

| | |
|---|---|
| **Proof for each goal** | You say what has to be true. Each of these ends with what showed it: a test on that very commit, a run on a real device, or your own word. What nobody has shown stays open, and the item says so. |
| **A second pair of eyes** | The review is done by another agent that did not write the code. What it finds goes back for repair, gets a test where one was missing, and is looked at again. |
| **Your plan lasts** | It keeps a part of your five hours and of your week for you, takes the smaller model where that is enough, and goes on by itself when there is room again. With an API key you set an amount for the month. |
| **Your Mac, your repository** | No server, no account with us, no telemetry. Agents write only in the folders of your app, their commands run in a sandbox ([where that ends](docs/studio/TRUST.md#what-an-agent-may-do)), and they never commit, sign, upload or approve. |
| **Your yes where it counts** | A release is approved for one build and one commit. Change a line, and it asks again. |
| **From an issue to a pull request** | Label a GitHub issue `factory`. It comes back as a pull request that was tested and reviewed, and takes your comments as work ([how](studio/README.md#factory-from-ticket-to-merged-pull-request)). |
| **Real iPhones and iPads** | Tests run in the simulator and, when you allow it, on your devices, after a copy of what the app has stored there. |
| **It learns your app** | A cause that was found once is kept as a lesson, and what fails again and again is shown with its cause. |

## Is it for you?

**Yes,** if you have an app in Swift, use Claude Code or Codex for it, and spend your evenings checking whether what they built is true.

**Not yet,** if you need a finished download (you build it yourself, there is no signed version so far), work on something other than Apple platforms
(any repository with a test command works, but the studio is made for apps), or want a team to share one studio: it is made for one person on one Mac.
For a change of three lines, ask Claude Code directly. That is quicker.

Does it do better than a single agent, for the tokens it takes? Measure it on your own app: `studio bench` gives the same tasks to both and compares
tokens, time and whether the result held.

**For a company:** [Your code, your accounts, your data](docs/studio/TRUST.md) says what leaves the Mac, what agents may do, where that ends, and what
is missing. [Azarga on the Macs of a company](docs/studio/MANAGED.md) shows how to fix its settings with your device management and how to collect its
audit log.

## Good to know

- **It is a preview** and changes often. Update with `git pull` and `studio/app/build_app.sh --install`; your data stays, and the
  previous version is kept ([more](studio/README.md#updating)).
- **The names.** azarga is the project and Azarga the app. Until December 2026 the app was called Game Studio, and its command `studio`, its data in
  `~/.game-studio` and the toolkit `game-studio` keep their names, so that everything set up with them goes on working.
- **What it is built on.** [SwilChain](https://github.com/0123azhar/swilchain-public), the Swift framework for agents, for Mac and iPhone apps. It is by
  the same author, has no dependencies and can be used in your own app.
- **Only the toolkit?** Its agents, skills and scripts for Claude Code and Codex, for games with Godot too, work without the app:
  [game-studio](plugins/game-studio/README.md).

| Read on | |
|---|---|
| [studio/README.md](studio/README.md) | Everything the studio can do, with every command |
| [docs/studio/OPERATOR.md](docs/studio/OPERATOR.md) | Day to day: queue work, answer, recover, release |
| [docs/adr](docs/adr) | Why it is built the way it is |
| [CONTRIBUTING.md](CONTRIBUTING.md), [AGENTS.md](AGENTS.md) | Change it, by hand or with an agent |
| [SECURITY.md](SECURITY.md) | Report a weakness |

MIT licensed ([LICENSE.txt](LICENSE.txt)); what the studio writes for you is yours ([NOTICE.md](NOTICE.md)). The name and the logo have
[rules of their own](TRADEMARKS.md).
