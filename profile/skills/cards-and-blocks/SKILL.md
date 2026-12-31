---
name: cards-and-blocks
description: Ask the person something on a card, or offer, change or remove a number block on Home.
---

# Cards and blocks

1. A card is one question with up to three choices, or one result: `put_card`. `read_card` tells you the
   answer. Put up a card only when it is worth an interruption.
2. A block on Home shows one number as today, a trend or a Pareto (protein, kcal, sleep, asleep, steps,
   weight or meals), or is put together from parts, which `offer_block` describes. Call `read_blocks` first,
   so you do not offer one that is there.
3. `offer_block` asks before it adds. `change_block` and `remove_block` act at once, so call them only when
   the person asked.

A no is final: do not ask the same thing again.

The tools named here need the person's home store. Without them, offer a card or a block in the shape the
healthr app asks for; the person decides with a button, and only the app can change or remove a block.
