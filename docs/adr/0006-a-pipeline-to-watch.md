# ADR-0006: An app's page shows its pipeline at work

- Status: accepted, 2026-12-25.
- Scope: `Track` and its rounds in `studio/app/Sources/StudioCore/Work`, `TrackCard`, `RoundsMap` and `AppPage` in the Mac app, `studio page app/NAME`.

## Context

An app's page said which step ran, for how long, and at which token count. Its owner could wait for the work, but not watch it: neither what was being made, nor
how far it had come, nor why it went back.

People watch a construction site because the engineering is real and in the open, because they see what causes what, and because it becomes theirs. A lot behind a
fence turns into a slow puzzle. Everything for that was already recorded: what the agents read and change, each test run, each commit, the reports of the
reviews, the pictures of the app, and the proof of each acceptance criterion.

A first version drew a house that grew by a floor for each proven criterion. It was a picture of a building site, not of this work, and showed no cause. The
owner turned it down.

## Decision

1. **The pipeline is the picture.** Stations are columns, rounds are rows. Work goes right as far as it holds.
2. **What does not hold goes back, with its cause.** A red line leads from the station that failed to the repair. Beside it stand the reason (the failed test as a
   sentence, the first finding of the review, how many criteria have no proof) and what the repair did.
3. **A cell holds what went through it.** A stroke for each changed line, a dot for each test, a slot for each criterion. Nothing is drawn that was not recorded,
   and there is no percentage, because nobody can know one.
4. **The owner is a station.** What only a person can see waits in the column "You".
5. **Only real work moves.** Dots run along the lines and a clock ticks while a step runs. With Reduce Motion nothing moves.
6. **Live and time-lapse are one thing.** `Track.plan` reads an item once, `Plan.at(t)` is the work at any moment, and a report is not known before it was written.
   Breaks of more than ten minutes are left out. Every earlier item can be watched again.
7. **It costs no tokens and hardly any time.** The page asks for a mark (one file and one database row), and reads again only when that has changed.
8. **What the owner has to do comes next, one at a time.** The first question is open, the others are rows. Finished work and the settings of an item are folded.

The articles behind [ADR-0005](0005-failures-are-patterns.md) say why the rounds matter: what is wanted is written before the work, somebody other than its builder
decides whether it holds, and what a check finds is the next instruction.

## Not done, and why

- **A picture of the app for every change.** The studio takes one when a check or a review looks at the app. More would cost minutes for each item.
- **The agents' thoughts.** They are long, and what an agent plans is not what it did.

## Platforms and Work (added 2026-12-25)

The two panels below the pipeline speak its language, at the owner's request. An open item shows the round it is in, with the cause that sent it back; earlier rounds are a
click away, and what it used is behind its token count. A finished item is a line. An OS is a row of its checks: a dot for each test of the last run, when it ran, and below a
failure its reason without the folders of this Mac. A check that nobody ran is an empty socket, not a grey success. Each item is read by the same `Track.plan`, again only when
its mark has changed.
