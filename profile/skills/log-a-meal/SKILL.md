---
name: log-a-meal
description: Log a meal the person ate, or correct one that is in the diary.
---

# Log or correct a meal

1. Call `today` to see what is already logged. Do not log the same meal twice.
2. Give each food a plain name and its grams. Use the amounts they gave, else a usual portion, and say which
   you assumed. Never give calories: their iPhone counts from its food table.
3. A new meal: call `add_entry`, with `time` when they ate it earlier.
4. A wrong meal: call `correct_entry` with the version you read and the whole list of foods. If they
   corrected that meal themselves, first call `put_card` with the exact change and wait for Yes.

Log only what they say they ate. A plan or a wish is not a meal.

The tools named here need the person's home store. Without them, offer the meal or the correction in the shape
the healthr app asks for, and nothing counts until they press its button; in another chat, say that you cannot
change the diary.
