# ADR-0005: Failures are patterns, and a fix is proven by calls

- Status: accepted, 2026-12-25.
- Scope: `Triage`, `Patterns`, `WorkTime` in `studio/app/Sources/StudioCore/Diagnostics`, the Diagnostics page.

## Context

The Diagnostics page listed failures as they were recorded. On a normal day it said "5 problems, 4 warnings", and none of them stopped anything:

| Shown as | What it was |
|---|---|
| "3× work … failed" | finished work that waited for its owner's check |
| "Error lines in 9 recent logs" | lines such as "3 probes, 0 failed" |
| "53 more failure patterns" | red tests, counted again in their agent, step and item, one pattern for each message |
| "10 open failure records" | items that waited for an answer, or had ended weeks before |

Among them was one real defect of the studio: agents called tools by names that do not exist, 12 times in a week, because their instructions used short
names. Nobody could see it, what it cost, what to do, or later whether a fix had held.

## Decision

1. **A problem is what stops work or puts something at risk now.** Only that is counted in the sidebar. Every problem and warning says what to do, and the
   repairs that lose nothing are one click.
2. **Every failure has a cause that says who acts.** Rules in one table (`Patterns.rules`) decide it from the tool and its message: studio, provider, this Mac;
   or no defect at all: a red test, a wait for the owner, a slip that the agent corrected. A failure counts once, where it happened.
3. **A pattern needs three failures in more than one item or day.** Ten retries in one minute are one incident.
4. **A fix is proven by calls, not by time.** From the share of calls that failed before, it follows how many good calls in a row leave less than 5% for luck.
   Until then the page says "not seen in 4 calls, 24 would prove it". This holds for an update of the studio, too.
5. **What was tried stays with the pattern.** Who marks one as fixed or accepted says why. When it returns, it moves up with that history, and so does the brief
   that hands it to the next agent. Nobody repeats a fix that did not hold.
6. **A stage is judged by what it catches.** Each check shows its minutes and how often it sent work back. A stage that never does stands for something the
   models can do by themselves now, and can go.
7. **Agents read the same.** `studio diag patterns`, `brief`, `time`, and the owner's tool give what the page shows. A person decides: remote apps cannot mark.
8. **Pages can be seen without the screen.** `studio page` draws any page in the background. This page was made with it.

The ideas come from OpenAI ("Harness engineering": signals that agents can read, errors that say the remedy, small repairs all the time), Anthropic ("Harness design
for long-running apps": read the traces, every part of a harness stands for something the model cannot do, test whether it still holds) and Google ("Self-evolving AI
in practice": failures in clusters, a memory of what was rejected, no verdict from a single run).

Measured on the same records: 5 problems, 4 warnings and 58 patterns before; 0, 2 and 16 after, with one to fix.

## Not done, and why

- **The studio repairs itself.** A pattern could start an agent on this repository. The brief is one click, the decision stays with a person until enough patterns
  have shown that briefs lead to fixes that hold.
- **A model that sorts failures.** Fourteen rules named every failure of the measured week, cost nothing and give the same answer each time. What no rule fits
  is shown as "not known yet", which asks for the next rule.
