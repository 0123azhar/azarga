# 0009: Usage and Guide answer first

Date: 2026-12-25. Status: accepted.

## Why
Both pages were lists. Usage showed percentages and a table of nine columns, but not when work goes on, what had used a plan, or how fast. It had
stored a reading every five minutes and showed only the last one. The Guide was a wall of 26 cards with text written for whoever built the feature.
The advice "lower the reserve on the Usage page" pointed to a setting that the page did not have.

## Decisions
1. **The first line is the answer.** Usage begins with "Work can start now" or "Work goes on Sun 7:00 PM". A plan opens when its *last* full window
   does: five hours that end tonight do not help while the week is full.
2. **A window is a curve.** `Burn.window` draws it from the stored readings. Below the curve stand the studio's own runs in the colour of their app,
   above it the part that is kept for the owner, and a dashed line shows where the pace of the last day (or hour) leads.
3. **Cause only as far as it is known.** A provider says how much is used, not by whom. So the page says how much came *while* an agent of the studio
   ran and while none did, never "the studio used". What was there at the first reading stands apart.
4. **A count that was set back begins again.** Providers do that in the middle of a window. A fall of more than five points starts the shares and the
   pace anew, and the page says when. A smaller fall is a correction.
5. **Tokens are counted as in the budgets**: read and written, without the cache. A price stands beside them only where the agent gives one.
6. **The Guide shows the way of an item** with the numbers of the owner's own work, where items stand now and how often one was sent back.
7. **The Guide answers at each key** from words (`Guide.find`, no index, no model), and a moment later with passages from the index. What it cannot
   answer goes into the field of the Studio agent, and is sent only by the owner.
8. **Every capability has one line** in the words that somebody would ask with. A test asks for it, as for the catalogue itself.

## Left out
- What an item will cost in percent of a plan: the readings are whole percents and other sessions run beside the studio, so it would be a guess.
- Who else used the plan: nobody reports it.

## Limits
- Readings are kept as long as their window lasts, at least seven days. The curve of a window that was already open at the first reading begins there.
- A view's task must not call the core directly, which may wait: `offMain` runs it on a queue. The search of the Guide ended the app in a debug build
  before that.
