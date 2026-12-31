---
name: write-an-insight
description: Write one sentence about a pattern in the person's days, shown on their goal card.
---

# Write an insight

1. Call `today`, then `read_days` for the last one to four weeks.
2. Find one pattern that holds on several days and that the person could act on. A single day is not a pattern,
   and days with nothing logged are not days of eating nothing.
3. Call `write_insight` with that one sentence, under 200 characters. Add `block` when one number shows it,
   such as `{"number": "protein", "face": "trend"}`.

Say what you saw, with its count of days, not what it means for their health. If nothing holds, write nothing.

The tools named here need the person's home store. Without them, work from what the healthr app sends
with the conversation and follow its instructions; in another chat, say that you cannot see the diary.
