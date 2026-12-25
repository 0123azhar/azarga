# ADR-0007: The crew explains itself

- Status: proposed, 2026-12-25.
- Scope: `Roster` in `studio/app/Sources/StudioCore/Models`, `Experts.weigh`, the Specialists page and the Run settings panel, `studio models crew`.

## Context

The two places where the owner steers the agents showed settings, and nothing of what the settings do:

- The Specialists page was a grid of six by up to nineteen cells, nearly all empty, most of it outside the window, and below it a list of every tool. Without a
  pinned provider it placed a specialist on the first provider of the list. The router decides by record, room in the plan and who wrote the code, so that was
  often wrong. When no plan had room, the page looked as on any other day.
- The panel on the right was the same text beside every page. A limit was a slider without anything to aim at.

Everything needed was recorded: each route with its reasons and outcome, each step with its time and tokens, each tool call and whether it failed.

## Decision

1. **The router answers before it acts.** `Experts.weigh` is the decision without the record; `route` does what it says and writes it down. The page asks the same
   function, so a preview cannot differ from what then happens. It writes nothing.
2. **When nobody can start, it says until when, and who it will be then.** Only a provider that waits for its plan comes back by itself.
3. **A specialist is a row: where next, and how it went.** Opened, it shows the reasons, the record of each model, its tools and what it is told. Its choices are there.
4. **A review is judged by its verdict.** The reviewer's runs count as verified whenever it reached one, 90 of 90 on the first look. What it sent back is the number that
   says something, and sending back is good work, so it is not drawn as a failure.
5. **Models are compared only when the record can tell them apart** (95% intervals that do not overlap). Else the page says that there are too few runs, and that
   stronger models get the harder repairs.
6. **Tools show their use.** A tool that is on and was never used costs its description in every run; one that always fails is a defect of the studio.
7. **A limit stands on the work so far.** Each item is a mark on the slider's scale, and a sentence says what the value would have meant, also while it is dragged.
8. **The panel is about the page beside it**: what runs now, who is next, the room in each plan, then the settings. What is seldom needed is folded.
9. **Agents read the same** with `studio models crew`.

## Not done, and why

- **A button that applies a recommendation.** With 10 to 25 runs for a model the record rarely supports one, and stronger models get harder work.
- **Tools switched off by themselves.** A tool for a rare case (`failure_record`) looks useless until the case comes. The owner decides.
- **Lessons on the scale of their limit.** Nothing recorded says what a lesson was worth to a run.
- **Records for one app.** The router learns from all of them; numbers that differ from its own reasons would confuse.
