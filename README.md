# healthr

healthr is a SwiftUI app for iPhone and iPad that logs meals, shows your numbers and works offline. Until a Hermes or a store is connected, or Apple Health is read, it shows a demo with invented numbers, a made-up host and a sample meal. A [home store](#your-own-store) of your own can keep a second copy of the diary. Any block of Home can be a [widget](#blocks-and-widgets).

To build it and put it on your own iPhone or iPad, follow [Install healthr from your Mac](docs/install.md).

## Logging a meal

- **Grab** opens the camera card. A second tap takes the photo, and holding Grab speaks. The card reads barcodes and lists your usual meals, each logged with one tap and an undo. The demo takes a sample photo instead of using the camera.
- The **Open Grab** shortcut can be put on the iPhone's Action button.
- A meal waits on Home until you log it, and is not counted before that. On its card you change grams with minus and plus, tap a food for its numbers and similar foods, and turn the dial to say how much you ate. A sentence in the field adds or corrects foods.
- A food with no match is not counted, and the meal can still be logged. Its total, its day’s, and the trends and Paretos over that day say so, such as “2 foods not counted”; tapping the note on a meal card, in the diary or under Home’s sentence opens the meal at that food. What goes to Apple Health is the counted numbers.
- **Diary** lists logged meals by day. A logged meal opens in the same card, where changes can be undone.
- A step in the diary can be undone for 30 days. After that the app also deletes the photo of an undone or removed meal, unless another meal uses it.

## Moving your diary

Under Diary, **Export diary** writes meals, goals, Home’s blocks and meal photos into one file, and **Import diary** reads it into another copy of the app. Importing replaces the diary there and can be undone until the next change. A diary kept with a Hermes or a home store goes only into a copy connected to one, and the demo's invented diary only into a demo. The file is not encrypted. Unlogged drafts, settings and the keys are not in it.

## Your goal

Home shows the goal, today’s meals from the diary and what is left of the day, and a meal card compares its plate with its day. A goal is energy a day, split into grams of protein, carbs and fat. Say it in the field, such as “more protein” or “1,800 kcal”, or use the steppers on the goal card. Fixed rules work it out on the device, with no model. The app shows the proposal and nothing counts until you set it; the card can undo it. What the rules cannot read they ask about, and the words can still be logged as food. A change counts from that day on, and earlier days keep their goal.

## Reminders before meals

**Remind me before meals** on the goal card is off until you switch it on; the app then asks iOS for permission to send notifications. 20 minutes before each usual meal a reminder says what that meal should carry, and names one of your usual meals if it fits. The usual times are those the advice below uses. The iPhone schedules the reminders itself, with no server and no connection.

- **Grab** opens the camera card. **Not now** ends reminders for that meal today, and logging the meal early does too.
- The same reminder shows on Home above the field until 90 minutes after the meal's time.
- iOS keeps a reminder's text as it was scheduled. The app schedules the next eight again when it opens, when the diary or goal changes and, when iOS allows, in the background. Unopened for some days, it runs out of reminders.

## Before you eat

Once you have a goal, a meal you are about to log says whether it fits. What this meal should carry is what is left of the goal today, shared by the meals still to come; those follow the times you usually eat, learned from the last two weeks, and are breakfast at 8:00, lunch at 12:30, a snack at 16:00 and dinner at 19:00 until there are three days to learn from. A plate with a food that is not counted is not judged: it asks for that food first. A plate that fits says so. Otherwise up to three changes are offered: swap a food, leave one out or take half, or add one. One press changes the rows and the card undoes it. All of it is counted on the device from the food table, with no model and no connection, and you can log without taking any of it. A meal eaten more than two hours ago gets no advice.

## Your numbers on Home

Home shows protein, calories, sleep, bedtime, steps, weight and meals logged as blocks. A block opens as a card: today against its goal, with the meals behind a food number; the trend over 14 or 28 days, read by sliding; or a Pareto of the missed days by weekday (weight: the gain by month), largest first, with the running share and an 80% line. Only days that are over are counted, and a Pareto needs 7 of them. The goal band at the top is a block too. **Edit Home** moves, resizes, removes and adds blocks, and removing one and starting over can be undone. The food goal is the one said in words; other goals are set on their number's card.

## Blocks and widgets

A block is one saved description: a number with a face (today, trend or Pareto) and a size, or one to three parts. The parts are a number, a gauge, what is left to the goal, a line, a Pareto, your last meal photos, the goal band and a host's note. A gauge and what is left need a goal that fills up, so bedtime and weight have neither. Home and the widget draw the same description.

- On a number's card, or in Edit Home, switch **Widget** on. The widget may show a face of its own and carry a **Grab** button.
- iOS lets no app place a widget. Touch and hold the Home Screen, tap Edit, then Add Widget, and choose healthr in the small or medium size. Then touch and hold the widget, tap Edit Widget and pick the block.
- Tapping a widget opens its block. A small widget shows as many parts as fit, from the first.
- Widgets are redrawn after each change. While the iPhone is locked they show the last values the app could read.
- Removing a block that a widget shows says so first, and can be undone.

A sentence in the field, such as “show my protein as a gauge”, asks your host for a block. The app checks what comes back, draws it and adds it only if you say yes. Without a host it says that a sentence needs one and opens the list of parts to pick from; when no part can show what you asked for, it says so. The demo's made-up host knows only a few words.

## Apple Health

Nothing is read until you switch it on, one kind at a time: food, sleep, steps, weight or workouts. Blood pressure and the other vitals are never asked for, and workouts are only read. iOS does not say whether reading was refused; a refused kind reads as empty and Home says to check.

**This app counts my food** starts off and needs your own diary, so a connected Hermes or home store. Switched on, logged meals are saved to Apple Health from the first day that has no food from another app there, and follow later corrections and removals. A day's food comes from one source and is never a sum: another app's food in Apple Health before that day, your diary from it on. If reading food is refused, healthr cannot see another app's meals, so switch that app's writing off first.

You also choose which numbers may go to [your own store](#your-own-store); all start off. A debug build in the simulator launched with `-seed-health` writes invented days into its Apple Health.

The way meals are saved to Apple Health is adapted from [Health Nutrition](licenses/Health-Nutrition-NOTICE.txt) (Apache-2.0, `licenses/Health-Nutrition-Apache-2.0.txt`), and the syncing from macros (MIT, `licenses/macros-MIT.txt`).

## Your Hermes as host

Under the profile, **Your Hermes** takes the address and API key of a running Hermes API server. A meal photo or a sentence then becomes a list of foods and grams to check; nothing in that list is counted until you log it.

- The key opens all tools of that agent, terminal commands included. Use a Hermes profile without terminal, file and browser tools. [Give healthr a Hermes](docs/hermes.md) sets up the ready one in `profile/`.
- A remote address needs HTTPS. Over Tailscale, use the computer's name that ends in `ts.net`. The key is kept only in the device's Keychain.
- Photos, sentences and questions go to that Hermes and to wherever its model runs, with your goal and your meals of the last two weeks ([Privacy](PRIVACY.md)). Hermes keeps your conversation, and a copy of each photo for about a day.
- The model must be able to see pictures; connecting checks this with a sample photo.
- Each reading uses a chat of its own, deleted afterwards. When Hermes cannot be reached, the photo or sentence waits on the device and is read later.

The same host answers questions typed or spoken in the field, in one conversation that is written out as it arrives. It can offer to correct a meal, add one you missed, suggest something to eat or put a block on Home, and it proposes a split for a goal sentence. It changes nothing itself: the app checks each offer, shows it as a card and applies it only when you say yes, and a change to a meal, a block or a goal can be undone. An offer that does not fit the checked form is refused. None of this needs a home store.

The host's face in the field opens its profile, with **Profile** and **Chats**. Both need a Hermes; the app was checked against Hermes 1.0.8, and a part an older or other host does not serve is left out.

- **Profile**: pick the model that answers in the app, from the host's own list. The profile's default stays, and meals are still read with it. Its routines show how often they run and their last and next run, and you can pause, resume or run one now until it has finished. Its skills and tools are listed. Memory, the character file, keys, new routines and skill installs stay in Hermes.
- **Chats**: the profile's latest sessions, read from Hermes when opened and not kept on the device. Hermes does not say which chats are yours, so the app shows its own, those typed in the terminal or desktop app on the Hermes computer, and Telegram chats under the user ID you enter. Hermes puts a name before messages in a Telegram chat that several people write in. When the first message has one, the app leaves the chat out of the list; when only a later one has, it does not show the chat when you open it. A message without a name goes unnoticed. The conversation you have in the app opens in its own card. A reply to a chat of the terminal, desktop app or Telegram goes into a new chat that starts with a copy of the earlier messages, of which it keeps the latest 12,000 characters; the original stays as it was.
- The app calls only the Hermes routes listed in [`healthr/Profile.swift`](healthr/Profile.swift).

Any server with the OpenAI chat interface (`/v1/chat/completions`) that takes pictures can stand in for Hermes. Under the profile you can give the host a name and a color, or choose **No host**: the app then logs, counts and draws, and sends nothing to it.

## Your own store

`store/` holds a small server (FastAPI and SQLite) that keeps a second copy of the diary: meals, goals, cards, blocks and usual amounts, and lets agents you name work with it. It never gets a photo, holds no model address and calls nothing but the wake address you give an agent. Of the health numbers it gets only the ones switched on under Apple Health, one record a day for today and the 28 days before; a day older than that keeps what it was last sent, even after a meal of that day is removed or a number is switched off.

```sh
python3 -m venv .venv && .venv/bin/pip install -r store/requirements.txt
.venv/bin/python store/healthr_store.py serve
.venv/bin/python store/healthr_store.py link --url <address your phone reaches it at>
```

- Open the printed link on the iPhone or iPad and confirm. Its code works once, within 15 minutes.
- The store listens on its own computer only. For a phone, put HTTPS in front of it, or reach it over Tailscale by the name that ends in `ts.net`.
- The app sends what changed after each change, and each minute while it is open. Offline changes wait in the diary file.
- A new phone that opens a link gets the diary back, without photos. A phone that already has meals keeps them, and both sets are merged. Each app then takes in what changed, on another phone or by an agent.
- The store keeps a removed meal's data for 30 days, then deletes it from its database. Backups you make of that folder are yours to expire.
- `keys` lists the connected phones and agents and `revoke <number>` switches one off. The data folder is `~/.healthr-store`, or set `--data`.

Which write wins: every record has a version, and a phone sends the version it last saw. A phone's write beats anything agents wrote since. It loses to what another phone wrote since. A removed record comes back only from the phone that removed it or saw the removal, and its id is kept after its content is deleted, so that an old copy of the app cannot bring it back. An app from before versions can add to a newer store and change what it wrote last or what only agents wrote; what another phone wrote last is refused.

### Agents

Any agent can read your meals and work with them, each with a key of its own. In the app, open the profile and, under Agents, add one. Its key is shown once and the store keeps only a fingerprint of it. `.venv/bin/python store/healthr_store.py agent <name>` does the same on the store's computer.

- Give the agent the store's address and its key. `today` is one call with the goal, what was eaten, what is left and the next meal; `plate_check` counts a plate before it is eaten, with the same table and suggestions as the app. It reads `GET /v1/agent/guide`, or the resource `healthr://guide` over MCP (streamable HTTP at `/mcp`), which lists every tool with a worked example.
- It can read days and changes, add and correct meals, comment, put up one card with a question or a result, offer (the same numbers and parts a block is made of; one that cannot be drawn is refused with the reason), change and remove blocks on Home, and undo its own changes. It can also propose a goal, write advice for your next meal and write one insight. Each has a switch: Read, Comment, Correct, Add blocks, Apple Health numbers, Propose goals, Write advice and Write insights; the last four start off. There are no photos to give it: they stay on your phone.
- A proposed goal counts only after you press Set goal. Advice shows on Home, on the card of a meal you are about to log and in that meal's reminder; an insight shows on the goal card. Each names its agent, is plain text of at most 200 characters, and replaces what that agent wrote there before. A reminder carries advice the app had fetched when it was scheduled.
- `store/skills` holds three short skills (set a goal, advise before a meal, write an insight), which the store also serves as `healthr://skills/<name>` and `GET /v1/agent/skills/<name>`. The store reads them, `healthr/bls.tsv` and `healthr/food_rules.json`, so run it from a full copy of this repository.
- Every change carries the agent's name and can be undone for 30 days, under What agents did. A meal you corrected, an agent changes only after you answer Yes to a card that shows that exact change. A new agent key works at once; switching Connected off refuses it at once, and on again lets the same key back in.
- With a wake address (https, or a program on the store's own computer), the agent gets a signed request with no content when something new happens. The guide says how to check the signature.

Keys, one-time codes, the request size guard and undo follow [Katori](licenses/Katori-MIT.txt) by OpenVibes (MIT).

Open `healthr.xcodeproj` with Xcode 27 or later. The app target supports iPhone and iPad on iOS 27. The demo keeps sample entries in the app's local storage. The diary is kept in the app's local storage. Meals waiting to be logged and all meal photos are kept there too, outside iCloud backup and the Photos app. The camera, microphone and speech recognition require the person's permission; audio is used for on-device recognition rather than stored.

Run the store's tests with `.venv/bin/pip install -r store/requirements-dev.txt` and then `.venv/bin/python -B -m unittest discover -s store`. Run the model and demo-state tests with `swift test`. Run the same tests on the iPhone simulator with `scripts/test_simulator.sh`. Run the repository screen with `python3 -B scripts/check_content.py` and its tests with `python3 -B -m unittest discover -s scripts`. Review every change for private material as well: pattern matching cannot identify every name, credential, address or health record.

## Privacy

[PRIVACY.md](PRIVACY.md) says what stays on the device and what leaves it. The app shows it, with the credits below, under the profile’s **Credits and privacy**.

## Food data

- The bundled table, `healthr/bls.tsv`, comes from the Bundeslebensmittelschlüssel (BLS), version 4.0, by the Max Rubner-Institut (2025), under CC BY 4.0. Foods are matched by their English names. The terms and the changes made are in `licenses/BLS-4.0.txt`. `scripts/make_food_table.py` rebuilds the table from the publisher's data spreadsheet.
- Barcodes are looked up in Open Food Facts, whose database is under the Open Database License (ODbL). The app reads at most 15 products a minute and keeps the ones it finds for offline use.

The code is licensed under the MIT license; the food data and the sample photo keep their own licenses.

The sample photo `healthr/SampleMeal.jpg` is from Nutrition5k (Thames and others, Google, CVPR 2021), cropped, licensed CC BY 4.0.
