# TouchBar Layers

English · [Русский](README.ru.md)

**Switchable layouts for the MacBook Pro Touch Bar, with your Codex and Claude usage limits always in view.**

Hold <kbd>Fn</kbd>, pick a layer, and the Touch Bar becomes a live AI‑quota meter, a status strip, an app dock, or the stock macOS controls. No paid tools, no third‑party servers, no Keychain access.

![AI layer: Codex and Claude remaining limits](docs/screens/ai.png)

---

## Why

If you live in Codex and Claude Code, the question you ask most often is *"how much do I have left, and when does it reset?"* The answer is buried in settings pages. TouchBar Layers puts it on the one screen that is always visible and otherwise mostly idle.

## Layers

| Fn button | What the Touch Bar shows |
|---|---|
| 🤖 **AI** | Remaining Codex and Claude limits per window: percent **left**, a bar, time until reset, colour by state |
| 📊 **Status** | BTC, USD/RUB, USD/THB · VPN state, free disk space, battery (only when unplugged) · outside temperature, weather icon, clock |
| ⚙️ **System Controls** | The stock macOS Control Strip (brightness, volume, media) |
| 📱 **Native** | The stock buttons of the frontmost app |
| 📅 **Apps** | Large app icons, tap to launch |

![Status layer](docs/screens/status.png)
![Apps layer](docs/screens/apps.png)

### The AI tile, decoded

```
 [logo]  5h  83% ━━━━━━━░░  3h 20m     7d  80% ━━━━━━━░░  2d 14h
          │    │    │          └ time until this window resets
          │    │    └ remaining share of the window
          │    └ percent left (never "used")
          └ window length, taken from the provider
```

| Colour | Remaining |
|---|---|
| 🟢 green | > 60 % |
| 🟡 yellow | 30–60 % |
| 🟠 orange | 10–30 % |
| 🔴 red | < 10 % |
| ⚪ grey + `~` | data is stale; the last known value is kept |

If there has never been any data the tile says `N/A`. It never pretends you have 100 %.

## Requirements

- MacBook Pro with a Touch Bar and Apple Silicon (the build targets arm64), macOS 15 (developed and tested on 15.8 / M1).
- Xcode or the Command Line Tools (`swiftc`, `/usr/bin/python3`).
- Node.js 18+ at `~/.local/node/bin/node`, or set `TBL_NODE=/path/to/node`.
- For Codex limits: the ChatGPT desktop app or the `codex` CLI, signed in.
- For Claude limits: the Claude desktop app (it ships Claude Code) and a one‑time sign‑in to Claude Code in Terminal.

## Install

```bash
git clone https://github.com/Genesius001/touchbar-layers.git
cd touchbar-layers
./scripts/install.sh
```

Then, once:

1. **Enable the Fn buttons.** System Settings → General → Login Items & Extensions → Extensions → Quick Actions → **Touch Bar**, tick the five buttons. macOS does not allow apps to do this for you.
2. **Sign in to Claude Code** (only for Claude limits): run `~/.local/bin/claude` in Terminal and log in with your Claude subscription.
3. **Allow location** when macOS asks (only for local weather). Coordinates are rounded to ~11 km and stay on your Mac. You can turn this off in `settings.json`.

Running `install.sh` again updates everything in place and keeps your Fn checkboxes as long as the button titles stay the same.

## Uninstall

```bash
./scripts/uninstall.sh --dry-run   # show what would be removed
./scripts/uninstall.sh             # remove everything
```

Rollback restores your original Touch Bar and Fn settings (saved on first install), removes the Fn buttons, background agents, the app, its settings, cache and logs, the Claude Code status line hook and the `claude` shim. It does not touch Node.js, your Claude Code sign‑in, or the location permission (System Settings → Privacy & Security → Location Services).

## How it works

```
                 ┌──────────────── Fn menu (Quick Actions) ───────────────┐
                 │  🤖 AI   📊 Status   ⚙️ System   📱 Native   📅 Apps  │
                 └───────────────────────┬────────────────────────────────┘
                                         │ tbl-switch.sh <id> → state.json + Darwin notification
                                         ▼
   ai-quota.mjs (Node, every 5 min) ──► ~/Library/Caches/touchbar-layers/*.json ──► TouchBarLayers.app (Swift)
     • Codex: codex app-server                    ▲                                  draws the layer with the
     • BTC / FX / weather                         │                                  private Touch Bar API
   claude-probe.py (every 10 min) ──► Claude Code ─┘ status line → rate_limits only
```

- **Profile switching.** Each layer is an Automator Quick Action shown in the Fn menu. It writes the active profile to `state.json` and posts a Darwin notification; the app redraws instantly. System Controls and Native switch the stock Touch Bar presentation mode instead of drawing anything.
- **Codex.** `ai-quota.mjs` talks to the local `codex app-server` over JSON‑RPC (`account/rateLimits/read`). The account id in the response is discarded.
- **Claude.** Claude Code passes `rate_limits` (5‑hour and 7‑day, percent used and reset time) to its status line command. Every 10 minutes `claude-probe.py` opens Claude Code in a pseudo‑terminal, asks the smallest model for a one‑letter reply, and the status line script saves **only** those numbers. No tokens are read, stored or refreshed.
- **Status data.** BTC from Coinbase, FX from open.er-api.com, weather from Open‑Meteo. All free, no API keys.
- **No flicker.** Tiles update in place; during a refresh the previous values stay until new ones arrive.

### Configuration

Everything lives in `~/Library/Application Support/touchbar-layers/`:

- `profiles.json` defines layers and their items (`appIcon`, `quota`, `value`, `clock`, `vpn`, `disk`, `battery`, `weatherIcon`, `flexibleSpace`) and tap / long‑press actions.
- `settings.json` holds weather settings: `"location": {"auto": true}` or a fixed `"weather": {"name", "lat", "lon"}`.

Re‑run `install.sh` after editing the copies in `config/`, or edit the installed files directly.

## Privacy and costs, honestly

- **Keychain is never touched.** Earlier designs read the Claude OAuth token; this project deliberately does not.
- **Claude checks spend a tiny bit of your limit.** About 144 one‑letter requests a day to the smallest model. Change `StartInterval` in `com.touchbarlayers.claude-probe.plist` to check less often.
- **Only official endpoints and local CLIs** for Codex and Claude. Market and weather data come from the public free APIs listed above.
- Caches are written with mode `0600` and contain only percentages, reset times and public prices.

## Caveats

- **Private API.** Custom layers use Apple's private `DFRFoundation` framework (the same approach as MTMR and Pock). It works on macOS 15 but may break in a future release. No SIP changes, no code injection.
- **Fn button order** is decided by macOS (it sorts by title) and cannot be set by the app.
- **Quick Action latency.** macOS takes about a second to run a Quick Action, so very fast consecutive switches can be dropped.
- **Ad‑hoc signing.** The app is built locally and signed ad hoc. After a rebuild macOS may ask for the location permission again.
- Code comments and installer messages are partly in Russian. Translations are welcome.

## Development

```bash
~/.local/node/bin/node --test test/          # unit tests for the data layer
./scripts/build-app.sh                       # build the Swift app into build/
~/.local/node/bin/node ai-quota.mjs --once   # one collection pass, prints a summary
```

Project layout:

```
app/Sources/        Swift app: private Touch Bar wrapper, layers, tiles
ai-quota.mjs        collector daemon (Codex, Claude status line file, market data, weather)
lib/                pure functions, covered by tests
scripts/            install, uninstall, Quick Action generator, Claude probe and status line
config/             default profiles and settings
```

## Contributing

Issues and pull requests are welcome, especially new tile types, other AI providers, English translations of comments and messages, and testing on other Touch Bar Macs.

## License

[MIT](LICENSE)

*Not affiliated with Apple, OpenAI or Anthropic. ChatGPT, Codex, Claude and Touch Bar are trademarks of their respective owners.*
