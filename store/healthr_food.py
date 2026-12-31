"""The app's counting in Python, so that an agent is told what the person's iPhone would show: the food table
(Food.swift), advice before eating (Advice.swift), usual meal times and the next meal (Reminder.swift).

healthr/food_rules.json holds the word lists both read, and healthrTests/advice_cases.json the cases both
must answer alike. A change to either side's arithmetic goes to the other."""
import datetime as dt
import functools
import json
import math
import unicodedata
from pathlib import Path

APP = Path(__file__).resolve().parent.parent / "healthr"
MACROS = ("kcal", "protein", "carbs", "fat")
CREDIT = "Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0. CC BY 4.0."
# Mirrors Macro.bounds in Goal.swift.
BOUNDS = {"kcal": (1000, 6000), "protein": (20, 400), "carbs": (20, 800), "fat": (20, 300)}
RULES = json.loads((APP / "food_rules.json").read_text(encoding="utf-8"))
# Breakfast, lunch, snack and dinner until there are three days to learn from, in minutes after midnight.
STARTING_TIMES = [8 * 60, 12 * 60 + 30, 16 * 60, 19 * 60]


def rounded(x):
    """Half away from zero, as Swift rounds; Python's round goes to the even number."""
    return int(math.copysign(math.floor(abs(x) + 0.5), x))


def values(plate):
    """The app's own sum: each row rounded, then the dial. A food without numbers is not counted."""
    totals = {}
    for key in MACROS:
        rows = [(i["food"]["per100g"].get(key) or 0) * (i["grams"] / 100) for i in plate["items"] if i.get("food")]
        totals[key] = float(rounded(sum(rounded(x) for x in rows) * plate["share"]))
    return totals


# The food table


def _singular(word):
    if len(word) <= 3 or not word.endswith("s") or word.endswith(("ss", "us")):
        return word
    if word.endswith("ies"):
        return word[:-3] + "y"
    return word[:-2] if word.endswith("oes") else word[:-1]


def _words(text):
    """(word, whether it stands in brackets) for each word that says what a food is."""
    folded = "".join(c for c in unicodedata.normalize("NFD", text.lower()) if not unicodedata.combining(c))
    found, word, depth = [], "", 0
    for character in folded + " ":
        if character.isalpha():
            word += character
            continue
        if word:
            stem = _singular(word)
            if stem not in RULES["ignored"]:
                found.append((RULES["synonyms"].get(stem, stem), depth > 0))
            word = ""
        depth += 1 if character == "(" else -1 if character == ")" else 0
    return found


def word_key(text):
    return " ".join(sorted(w for w, _ in _words(text)))


def same_name(one, other):
    """"chicken" and "grilled chicken breast" may be one food; "rice" and "rice milk" are not."""
    def words(name):
        found = [k for k in (word_key(w) for w in name.split(" ")) if k]
        while len(found) > 1 and found[-1] in RULES["parts"]:
            found.pop()
        return found

    a, b = words(one), words(other)
    return bool(a) and bool(b) and a[-1] == b[-1] and (set(a) <= set(b) or set(b) <= set(a))


def _cost(words, query):
    cost = 0
    for word, aside in words:
        if word not in query:
            cost += 1 if word in ("raw", "mature", "fresh", "pasteurised") else 2 if word == "boiled" or aside else 4
    if words and words[0][0] not in query:
        cost += 3
    return cost


class Table:
    def __init__(self, path=APP / "bls.tsv"):
        self.rows = {}
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            code, name, *numbers = line.split("\t")
            per = {k: float(v) for k, v in zip((*MACROS, "sugar", "fiber"), numbers) if v}
            words = _words(name)
            self.rows[code] = ({"id": code, "name": name, "per100g": per}, words,
                               {w for w, aside in [x for x in words if not x[1]][:2]})
        self.defaults = {word_key(k): v for k, v in RULES["defaults"].items()}

    def food(self, code):
        row = self.rows.get(code)
        return row[0] if row else None

    def match(self, name, memory=None, known=()):
        """The row the app would count `name` as, or None. `memory` is what the phone learned, `known` the
        diary's own foods, among them barcode products the table does not have."""
        query = {w for w, _ in _words(name)}
        if not query:
            return None
        chosen = (memory or {}).get("choices", {}).get(word_key(name))
        if chosen:
            found = self.food(chosen) or next((f for f in known if f["id"] == chosen), None)
            if found:
                return found
        if found := self.food(self.defaults.get(word_key(name))):
            return found
        full = [(_cost(words, query), len(food["name"]), code, food)
                for code, (food, words, head) in self.rows.items()
                if query <= {w for w, _ in words} and query & head]
        return min(full)[3] if full else None


@functools.cache
def table():
    return Table()


def usual_grams(memory, code):
    recent = sorted((memory or {}).get("portions", {}).get(code) or [])
    return (recent[(len(recent) - 1) // 2] + recent[len(recent) // 2]) / 2 if recent else None


# Meal times


def _minute(moment):
    return moment.hour * 60 + moment.minute


def usual_times(eaten, day):
    """When this person usually eats on `day`, in minutes after midnight. `eaten` holds the local time of each
    meal in the diary."""
    meals = sorted(((_minute(t), t.date()) for t in eaten if day - dt.timedelta(days=14) <= t.date() < day),
                   key=lambda m: m[0])
    days = len({d for _, d in meals})
    if days < 3:
        return STARTING_TIMES
    groups = []
    for meal in meals:
        # Two hours from the first of a group, so that snacks do not chain the whole day into one meal.
        if groups and meal[0] - groups[-1][0][0] <= 120:
            groups[-1].append(meal)
        else:
            groups.append([meal])
    usual = [g[len(g) // 2][0] for g in groups if len({d for _, d in g}) * 2 >= days]
    return usual or STARTING_TIMES


def meals_to_come(eaten, at):
    return 1 + sum(1 for t in usual_times(eaten, at.date()) if t > _minute(at) + 90)


def next_meal(eaten, now):
    """The next meal as the next reminder has it: its name, its time, and how many meals of its day are still
    open, which share what is left of the goal."""
    times = usual_times(eaten, now.date())
    for offset in range(8):
        day = now.date() + dt.timedelta(days=offset)
        logged = [_minute(t) for t in eaten if t.date() == day]

        def covered(time):
            # A logged meal covers every usual time up to 90 minutes after it, and the nearest one within
            # three hours, so that an early lunch is still lunch.
            return any(time <= e + 90 or (time - e <= 180 and time == min(times, key=lambda t: abs(t - e)))
                       for e in logged)

        left = [t for t in times if not (offset == 0 and t + 90 <= _minute(now)) and not covered(t)]
        if left:
            time = left[0]
            name = ("breakfast" if time < 11 * 60 else "lunch" if time < 15 * 60
                    else "snack" if time < 17 * 60 + 30 else "dinner")
            return {"meal": name, "at": dt.datetime.combine(day, dt.time(time // 60, time % 60), now.tzinfo),
                    "open": len(left)}
    return None


# Advice before eating


def target(goal, eaten, meals):
    """What one meal should carry: what is left of the goal that day, shared by the meals still to come."""
    return {m: rounded(max(0, goal[m] - eaten[m]) / max(1, meals)) for m in MACROS}


def gaps(plate, aim, goal):
    """How far a plate is from its target: protein it lacks, and energy, carbs and fat above it, each as a
    fraction of the target."""
    held = values(plate)
    found = {}
    for m in MACROS:
        miss = aim[m] - held[m] if m == "protein" else held[m] - aim[m]
        # A tenth of the day at least, so that a used-up macro does not outweigh all the others.
        found[m] = max(0, miss) / max(aim[m], goal[m] // 10, 1)
    return found


FITTING, WORTHWHILE = 0.1, 0.04


def _text(macro, value):
    return f"{value:,} {'kcal' if macro == 'kcal' else 'g'}"


def advice(plate, goal, eaten, meals, memory=None, food_table=None):
    """The line and the suggestions the app's meal card shows for this plate, or None when nothing on it is
    counted."""
    food_table = food_table or table()
    if not any(i.get("food") for i in plate["items"]):
        return None
    aim = target(goal, eaten, meals)
    before = gaps(plate, aim, goal)
    distance = sum(before.values())
    held = {m: int(v) for m, v in values(plate).items()}
    if distance < FITTING:
        whole = all(i.get("food") for i in plate["items"])
        line = "This plate fits your goal." if whole else "What is counted here fits your goal."
        return {"line": line, "fits": True, "target": aim, "suggestions": []}
    # Ties go to the earlier macro, so that the same plate always reads the same.
    worst = functools.reduce(lambda a, b: b if before[b] > before[a] else a, MACROS)
    here = _text(worst, held[worst]) if worst == "kcal" else f"{_text(worst, held[worst])} of {worst}"
    if aim[worst] > 0:
        line = f"Before you eat: {here} here. About {_text(worst, aim[worst])} keeps you on your goal."
    else:
        title = "energy" if worst == "kcal" else worst
        line = f"Before you eat: {here} here, and today’s {title} is used up."

    best = [None, None, None]

    def offer(kind, title, items):
        next_plate = {"items": items, "share": plate["share"]}
        after = gaps(next_plate, aim, goal)
        gain = distance - sum(after.values())
        if gain < WORTHWHILE or gain <= (best[kind][1] if best[kind] else 0):
            return
        parts = sorted((m for m in MACROS if before[m] - after[m] > 0.01), key=lambda m: after[m] - before[m])[:2]
        # One improvement alone hides what else moves; energy tells that.
        if len(parts) < 2 and "kcal" not in parts:
            parts.append("kcal")
        then = values(next_plate)
        changes = []
        for m in parts:
            change = int(then[m]) - held[m]
            if change:
                changes.append(f"{_text(m, abs(change))} {'more' if change > 0 else 'less'}"
                               + ("" if m == "kcal" else f" {m}"))
        best[kind] = ({"title": title, "changes": ", ".join(changes),
                       "items": [{"name": i["name"], "grams": i["grams"]} for i in items]}, gain)

    def portion(option, grams):
        row = food_table.food(option["id"])
        if not row or any((i.get("food") or {}).get("id") == option["id"] or same_name(i["name"], option["name"])
                          for i in plate["items"]):
            return None
        usual = usual_grams(memory, option["id"])
        return {"name": option["name"], "food": row,
                "grams": rounded(usual) if usual is not None else option.get("grams", grams)}

    for index, item in enumerate(plate["items"]):
        code = (item.get("food") or {}).get("id")
        if not code:
            continue
        name = item["name"].lower()
        for option in RULES["swaps"].get(code, []):
            if other := portion(option, item["grams"]):
                items = list(plate["items"])
                items[index] = other
                offer(0, f"Swap the {name} for {option['name']}", items)
        items = list(plate["items"])
        if len(items) > 1:
            del items[index]
            offer(1, f"Leave out the {name}", items)
        if item["grams"] >= 20:
            items = list(plate["items"])
            items[index] = {**item, "grams": (item["grams"] + 1) // 2}
            offer(1, f"Take half the {name}", items)
    for option in RULES["additions"]:
        if extra := portion(option, 0):
            offer(2, f"Add {option['name']}, {extra['grams']} g", [*plate["items"], extra])
    found = sorted((b for b in best if b), key=lambda b: -b[1])
    return {"line": line, "fits": False, "target": aim, "suggestions": [suggestion for suggestion, _ in found]}
