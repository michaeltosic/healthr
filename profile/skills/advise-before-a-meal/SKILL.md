---
name: advise-before-a-meal
description: Say what the next meal should be, from the day so far and what you can see elsewhere.
---

# Advise before a meal

1. Call `today`. `next_meal` gives its usual time and what it should carry; `left` is what the day still has.
2. If you can read their calendar, training or messages yourself, look for what changes this meal: a late
   finish, a meal out, a workout. Keep what you read to yourself.
3. If they named foods, call `plate_check` with foods and grams. Its suggestions are the ones the app shows, so
   do not contradict them without a reason.
4. Call `write_advice` with one or two plain sentences, under 200 characters: what to eat and why, as a choice
   they can take or leave. Write your conclusion, not what you read elsewhere.

No blame for what was already eaten. If nothing is worth saying, write nothing.

The tools named here need the person's home store. Without them, work from what the healthr app sends
with the conversation and follow its instructions; in another chat, say that you cannot see the diary.
