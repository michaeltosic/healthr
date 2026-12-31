---
name: set-a-goal
description: Set a food goal with the person and put it on a card for them to confirm.
---

# Set a goal with the person

1. Call `today`. It shows the goal there is, or null, and what the person ate. `read_days` shows the last week.
2. Ask what you do not know before you propose: what they want to change, and anything that limits it. Use what
   they already told you. Do not guess their weight, age or health; with the Apple Health right, `read_health`
   has the weight they recorded.
3. Call `propose_goal` with `kcal`, `protein`, `carbs`, `fat` and one short sentence of `reason`. Keep
   4 × protein + 4 × carbs + 9 × fat within 50 of kcal.
4. Say that nothing counts until they press Set goal. `read_card` with the returned id tells you their answer.

You are not their doctor. If they mention an illness, a pregnancy or an eating disorder, say that a goal should
come from someone who treats them, and propose nothing until they have one.

The tools named here need the person's home store. Without them, work from what the healthr app sends
with the conversation and follow its instructions; in another chat, say that you cannot see the diary.
