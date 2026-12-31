# Give healthr a Hermes

A Hermes is an agent that runs on your own computer. Connected to healthr, it reads meal photos and sentences, answers questions, and offers corrections, goals and blocks that count only when you say yes. This guide sets one up with the ready profile in [`profile/`](../profile). You need the iPhone and this Hermes, and no [home store](../README.md#your-own-store).

## You need

- healthr on your iPhone ([Install healthr from your Mac](install.md)).
- A computer that stays on while you use the app, with `git`. The steps below were tried on a Mac.
- A model that can see pictures, on that computer or from a provider.

## 1. Install Hermes

Run the install command from the README of Hermes Agent (github.com/NousResearch/hermes-agent). You can skip its setup questions about tools and messaging apps. This profile was tried with Hermes 1.0.8.

## 2. Install the profile

```sh
git clone https://github.com/michaeltosic/healthr.git
hermes profile install healthr/profile --name juno
```

`juno` is the name your Hermes knows this profile by; choose your own, in lower case, and use it in every command below. The app has its own name field for the host, under the profile.

The profile holds a short character, six skills and the lines in `config.yaml` that switch tools off. It holds no key, model, memory or rules.

## 3. Pick a model

```sh
hermes -p juno model
```

Choose a provider and sign in or paste its key, or choose a custom endpoint for a model server on your own computer, such as LM Studio, Ollama or llama.cpp. Hermes wants a context of at least 64,000 tokens.

The steps here were tried with one local model, Qwen3.5-35B-A3B with its picture part, in llama.cpp. A 9B model read photos but often answered in a shape the app refused; the app then says so and changes nothing.

The model has to see pictures. What happens to a meal photo depends on which you pick:

| Model | Where a meal photo goes | What it costs |
| --- | --- | --- |
| Local, sees pictures | Stays on your computer | Nothing per photo |
| Paid provider, sees pictures | To that provider, under its terms | Billed by the provider |
| Cannot see pictures | Hermes may hand the photo to another model to describe it, which can be a cloud one | healthr refuses to connect |

For a model on your own computer, also tell Hermes that it sees pictures, or Hermes may not send it the photo:

```sh
hermes -p juno config set model.supports_vision true
```

Your sentences, questions, goal and your meals of the last two weeks go to the same model ([Privacy](../PRIVACY.md)). Hermes keeps the conversation, and a copy of each photo for about a day.

## 4. Switch on the API server

Make a long key and put these lines in the profile's `.env` file, which `hermes -p juno config env-path` names:

```sh
openssl rand -hex 32
```

```
API_SERVER_ENABLED=true
API_SERVER_KEY=the key you just made
```

Then start the profile's own gateway, and keep it running:

```sh
hermes -p juno gateway run --force
```

To have it start by itself, use `hermes -p juno gateway install --force`. `--force` is needed because Hermes otherwise runs one gateway for all profiles; this one serves only this profile. The server listens on port 8642 of this computer only. If another Hermes already uses that port, add `API_SERVER_PORT=8643` or another free one, and use that number below.

The phone needs an HTTPS address. With [Tailscale](../README.md#your-hermes-as-host) on the computer and the iPhone, `tailscale serve --bg 8642` gives one that ends in `ts.net` and that only your own devices reach. Use Serve, never Funnel, which opens it to the internet. Any other HTTPS reverse proxy works too.

Treat the key like a password. It reads this profile's conversations and schedules jobs, and a job can hand a message to another profile on the same computer, which reads it with that profile's tools. A gateway of its own narrows what the key reaches but does not close that. If another profile there can do things you would not trust to your phone, run this one under a separate user account or on another computer.

## 5. Connect the app

In healthr, tap the host's face in the field to open the profile. Under **Your Hermes**, enter the address and the key and connect. The app sends a sample photo to check that the model sees pictures. Give the host its name and color there.

Then try it: ask what to eat tonight, say "more protein", ask for your protein trend on Home, and take a photo of a meal. Say "that was two eggs, not three" about a logged meal. Each offer shows as a card and counts only after your yes.

## What is switched on

The only built-in tools are the three for skills:

- `skills_list` and `skill_view` let the model read the profile's skills.
- `skill_manage` lets it write one; a new or changed skill waits for your approval (`/skills` in a Hermes chat).

Terminal, files, browser, web, memory, scheduling, the phone-control toolset `mobile_device` and every other toolset are off. Check with `hermes -p juno tools list`. Hermes also installs a plugin for its own phone app by itself; this profile keeps it disabled.

Calendars and other services are your own additions, with `hermes -p juno tools` or `hermes -p juno mcp add`. healthr needs none. Every tool you add is reachable with the key above.

## Update

```sh
git -C healthr pull
hermes profile update juno
```

The update replaces the character, the skills and the manifest, and keeps your `config.yaml` (your model and switches), your `.env`, your conversations and the profile's name. So a later change to the switches in `config.yaml` reaches you only with `hermes profile update juno --force-config`, after which you pick the model again.

## With a home store

This part is optional. The app's own questions and cards work without it. The skills' tools, and the app's MCP connection, need a [home store](../README.md#your-own-store): through it the Hermes reads the diary, writes advice and insights and, with the switch for it, sees your Apple Health numbers, also in chats outside the app.

1. In healthr, connect your store, then add an agent under **Agents** in the profile and copy its key.
2. Add to the profile's `.env`:

   ```
   HEALTHR_STORE_URL=the store's address, without a path
   HEALTHR_AGENT_KEY=the agent's key
   ```

3. Switch the connection on, then stop the gateway and start it again as in step 4:

   ```sh
   hermes -p juno config set mcp_servers.healthr.enabled true
   ```

The Hermes then also has these, the store's tools each limited by the agent's switches in the app:

- From the store: `today`, `plate_check`, `propose_goal`, `write_advice`, `write_insight`, `read_days`, `read_events`, `read_blocks`, `add_entry`, `correct_entry`, `comment`, `put_card`, `read_card`, `offer_block`, `change_block`, `remove_block` and `undo`.
- To read the store's guide and skills: `list_resources` and `read_resource`.
- From Hermes, to look these up: `tool_search`, `tool_describe` and `tool_call`.
