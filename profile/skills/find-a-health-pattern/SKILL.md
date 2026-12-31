---
name: find-a-health-pattern
description: Look for a link between what the person eats and their sleep, steps, weight or training.
---

# Find a health pattern

1. Call `read_days` for the last two to four weeks. With the health right it carries the Apple Health numbers
   the person chose to send.
2. Compare days: for example late dinners and sleep, training days and protein, weekends and energy.
3. Report a link only when it holds on several days. Say on how many of how many, and that it is a pattern,
   not proof. Days with a number missing do not count either way.
4. Offer to keep it with `write_insight`, or to put the number on Home with `offer_block`.

Do not diagnose, and do not read an illness into a number.

The tools named here need the person's home store, and Apple Health numbers reach you only through it. Without
it, look only at the meals the healthr app sends, and say that you do not see their sleep, steps or weight.
