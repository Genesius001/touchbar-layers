# TouchBar Layers

English · [Русский](README.ru.md)

### Your ChatGPT Codex and Claude limits, live on your MacBook's Touch Bar.

Finally a good use for the Touch Bar: see how much of your Codex and Claude subscription is left and when it resets, at a glance, without opening a single settings page.
The stock Touch Bar stays as it is; a small **TBL** button in the Control Strip opens more layers: a status strip and an app dock.

Free and open source. No paid tools, no Keychain access, no tokens touched.

![TouchBar Layers on a MacBook Pro: Codex and Claude limits on the Touch Bar](docs/screens/touchbar-photo-wide.jpg)

---

## Why

If you live in Codex and Claude Code, the question you ask most often is *"how much do I have left, and when does it reset?"* The answer is buried in settings pages. TouchBar Layers puts it on the one screen that is always visible and otherwise mostly idle.

## The main layer: AI limits

![Close-up of the AI layer on the Touch Bar](docs/screens/touchbar-photo-close.jpg)

![AI layer screenshot](docs/screens/ai.png)

- **Every window** each provider reports: Claude 5‑hour and weekly, Codex weekly (and 5‑hour on plans that have it), Cursor's monthly plan usage.
- **Percent left**, never "used", with a bar and the time until the window resets.
- **Colour by state** and a **stale marker** when data is old, so the numbers never lie.
- The layer shows the tools that are available (data present, and not uninstalled). With one, its logo and limits are shown straight away. With two or more, only the logos show: tap a logo to open its limits next to it, tap it again to close them, tap another logo to switch. Tap the limits to open the app; long‑press them to refresh now.

![Two tools: only their logos](docs/screens/ai-tools.png)

![Claude tapped: its limits open next to the logo](docs/screens/ai-tools-open.png)

## More layers

Tap **TBL** in the Control Strip to open the panel, and again to go round AI → Status → Apps → AI. The panel stays in place while its contents change. Only the **x** (or Normal in the menu bar item) returns to normal; the menu bar item can open a layer too. The app always starts in normal.

![The stock Touch Bar with the TBL button next to brightness and volume](docs/screens/normal.png)

| Layer | What the Touch Bar shows |
|---|---|
| 🤖 **AI** | Remaining Codex and Claude limits per window: percent **left**, a bar, time until reset, colour by state |
| 📊 **Status** | Crypto and currency rates of your choice (BTC and EUR/USD by default) · VPN state, free disk space, battery (only when unplugged) · outside temperature, weather icon, clock |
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
- Command Line Tools for Xcode (`xcode-select --install`): they provide `/usr/bin/python3`, and `swiftc` when you build from source.
- Node.js 18+ (from nodejs.org, Homebrew, or anywhere on your `PATH`; or set `TBL_NODE=/path/to/node`).
- For Codex limits: the ChatGPT desktop app or the `codex` CLI, signed in.
- For Claude limits: the Claude desktop app (it ships Claude Code) and a one‑time sign‑in to Claude Code in Terminal.

## Install

**From the latest release** (prebuilt app, no Swift build):

```bash
cd ~/Downloads
curl -fLO https://github.com/Genesius001/touchbar-layers/releases/latest/download/touchbar-layers.zip
unzip -oq touchbar-layers.zip && cd touchbar-layers && ./scripts/install.sh
```

The prebuilt app is ad‑hoc signed but not notarized by Apple. Downloading with `curl` as above works as is; if you download the zip in a browser instead, macOS may refuse to start the app, so use the commands above or build from source.

**From source:**

```bash
git clone https://github.com/Genesius001/touchbar-layers.git
cd touchbar-layers
./scripts/install.sh
```

Then, once:

1. **Find the TBL button** in the Control Strip. If it is missing, check System Settings → Keyboard → Touch Bar Settings → **Show Control Strip**.
2. **Set up Claude Code** (only for Claude limits). In Terminal run

   ```bash
   cd ~/Library/Application\ Support/touchbar-layers/probe && ~/.local/bin/claude
   ```

   sign in with your Claude subscription if asked, answer **Yes, I trust this folder** (it is an empty folder used only for the limit checks), then type `/exit`. TouchBar Layers never answers that prompt for you. Claude Code reports limits only for Claude Pro / Max subscriptions, and only after its first reply, so the Claude tile shows `N/A` until the first background check completes.
3. **Connect Cursor** (optional): choose **Connect Cursor…** in the menu bar item and approve the sign‑in in your browser. Cursor's command-line tool is installed if you don't have it.

   <img src="docs/screens/connect-cursor.png" width="460" alt="The Connect Cursor window with its three steps">

   ![Cursor tapped on the AI layer](docs/screens/ai-cursor.png)
4. **Allow location** when macOS asks (only for local weather). Coordinates are rounded to 0.1° (about 11 km), saved locally, and sent in that rounded form to Open‑Meteo to fetch the forecast. Setting `"location": {"auto": false}` turns off location detection; the coordinates of the city you set in `settings.json` are then sent instead. To send nothing at all, remove the temperature and weather tiles from the Status layer.

Running `install.sh` again updates everything in place. It keeps a `profiles.json` you have edited, and your `settings.json`. Use `./scripts/install.sh --reset-profiles` to go back to the default layout.

## Uninstall

```bash
./scripts/uninstall.sh --dry-run   # show what would be removed
./scripts/uninstall.sh             # remove everything
```

Rollback removes the background agents, the app, its settings, cache and logs, the Claude Code status line hook and the `claude` shim. It does not touch Cursor's command-line tool, Node.js, your Claude Code sign‑in, or the location permission (System Settings → Privacy & Security → Location Services).

## How it works

```
   Control Strip "TBL" button, menu bar item, x on the panel
     normal → [ 🤖 AI → 📊 Status → 📅 Apps → 🤖 AI … ] → x → normal  (drawn by TouchBarLayers.app)

   ai-quota.mjs (Node, every 5 min) ──► ~/Library/Caches/touchbar-layers/*.json ──► TouchBarLayers.app (Swift)
     • Codex: codex app-server                    ▲                                  draws the layer with the
     • Cursor: cursor-agent /usage (20 min)       │                                  private Touch Bar API
     • BTC / FX / weather                         │
   claude-probe.py (every 10 min) ──► Claude Code ─┘ status line → rate_limits only
```

- **Layers.** The app adds one **TBL** button to the Control Strip and changes no macOS Touch Bar or Fn setting. A tap on it opens the next layer, which is drawn over the bar next to the Control Strip. The x on the panel closes it, and the menu bar item can open a layer directly.
- **Upgrading from an older version.** Older versions changed the Touch Bar settings and added Fn buttons (Quick Actions). On the first `install.sh` run the installer undoes that once: it restores your saved Touch Bar settings and removes only those Quick Actions (recognised by their content, other Quick Actions stay). It then prints a hint to run `sudo pkill TouchBarServer`, which is needed for the restored settings to take effect; the script never runs `sudo` itself.
- **Codex.** `ai-quota.mjs` talks to the local `codex app-server` over JSON‑RPC (`account/rateLimits/read`). The account id in the response is discarded.
- **Claude.** Claude Code passes `rate_limits` (5‑hour and 7‑day, percent used and reset time) to its status line command. Every 10 minutes `claude-probe.py` opens Claude Code in a pseudo‑terminal, asks the smallest model for a one‑letter reply, and the status line script saves **only** those numbers. No tokens are read, stored or refreshed.
- **Cursor.** Only after **Connect Cursor…**: every 20 minutes `cursor-usage.py` starts Cursor's own command-line tool in an empty folder, opens its `/usage` screen and reads the percentage and the reset date. It sends no prompt and reads no token, and the tool is blocked from Documents, Desktop, Downloads, iCloud Drive and your AI skills meanwhile; the tool keeps its own sign‑in. **Disconnect Cursor** stops it. If a new version of the tool changes that screen, the limits turn grey instead of showing wrong numbers.
- **Status data.** Crypto prices from Coinbase, exchange rates from open.er-api.com, weather from Open‑Meteo. All free, no API keys. Only the pairs that appear as tiles in your layout are requested.
- **No flicker.** Tiles update in place; during a refresh the previous values stay until new ones arrive.

### Customize your layers

Your own copies live in `~/Library/Application Support/touchbar-layers/`. Updates never overwrite a file you have changed; an unchanged `profiles.json` follows the new default (`install.sh --reset-profiles` restores the defaults). After editing, close the layer and open it again from normal to apply; new market tiles get their first value within five minutes.

**`profiles.json`** lists the layers and the tiles on each. Tile types: `tools` (the whole AI layer), `quota`, `appIcon`, `value`, `clock`, `vpn`, `disk`, `battery`, `weatherIcon`, `flexibleSpace`, `text`. Every tile can have `onTap` and `onLongPress` actions (`launchApp`, `openURL`, `refreshQuota`, `switchProfile`).

Rates and prices are `value` tiles. Put any pair in `source`:

```json
{ "type": "value", "label": "ETH",     "source": "crypto:ETH",  "format": "usd"  },
{ "type": "value", "label": "EUR/USD", "source": "fx:EUR/USD",  "format": "rate" },
{ "type": "value", "label": "USD/JPY", "source": "fx:USD/JPY",  "format": "rate" }
```

- `crypto:<SYMBOL>` is the USD price of any coin Coinbase lists, `fx:<BASE>/<QUOTE>` any pair of ISO currency codes.
- `format`: `usd` shows `$48.5K`, `rate` shows `1.09`, `temp` shows `30°C` or `86°F`, following your region settings. The clock follows the system 12/24-hour format.
- Add apps to the Apps layer with `{ "type": "appIcon", "app": "/Applications/Slack.app", "width": 40, "onTap": { "action": "launchApp", "app": "/Applications/Slack.app" } }`. Apps that are not installed are skipped.
- `flexibleSpace` pushes the tiles around it apart, which is how the Status layer gets its left, centre and right groups.

**Language.** The app and its install scripts follow your system language (25 languages, English otherwise). To use another one, pick it under **Language** in the menu bar item.

![Status layer in Urdu](docs/screens/status-urdu.png)

**`settings.json`** controls weather: `"location": {"auto": true}` to follow your Mac's location, or `"auto": false` with a fixed `"weather": {"name": "Berlin", "lat": 52.52, "lon": 13.41}`.

## Privacy and costs, honestly

- **Keychain is never touched.** Earlier designs read the Claude OAuth token; this project deliberately does not.
- **Claude checks use your subscription.** Every check is a real one‑letter request to the smallest model, about 144 a day, which costs a tiny part of your Claude limit. Change `StartInterval` in `com.touchbarlayers.claude-probe.plist` to check less often, or remove that agent to turn Claude checks off.
- **Only official endpoints and local CLIs** for Codex, Claude and Cursor.
- **Weather needs a location.** With automatic location on (the default), your coordinates rounded to 0.1° are sent to Open‑Meteo; with it off, the coordinates of the city in `settings.json` are sent. Remove the weather tiles to send none. Market data requests (Coinbase, open.er-api.com) contain no personal data.
- **Claude checks run only when the status line is ours.** If your Claude Code already has its own status line, the installer leaves it alone and does not start the background checks, so no limit is spent for nothing.
- Caches are written with mode `0600` and contain only percentages, reset times and public prices.

## Caveats

- **Private API.** Custom layers use Apple's private `DFRFoundation` framework (the same approach as MTMR and Pock). It works on macOS 15 but may break in a future release. No SIP changes, no code injection.
- **Ad‑hoc signing.** The app is built locally and signed ad hoc. After a rebuild macOS may ask for the location permission again.
- Code comments are partly in Russian. The interface translations have not been reviewed by native speakers; corrections are welcome in `app/Resources/<language>.lproj`.

## Development

```bash
~/.local/node/bin/node --test test/*.test.mjs   # unit tests for the data layer (Node 18+)
./scripts/build-app.sh                       # build the Swift app into build/
~/.local/node/bin/node ai-quota.mjs --once   # one collection pass, prints a summary
```

Project layout:

```
app/Sources/        Swift app: private Touch Bar wrapper, layers, tiles
ai-quota.mjs        collector daemon (Codex, Claude status line file, market data, weather)
lib/                pure functions, covered by tests
scripts/            install, uninstall, restore of old Touch Bar settings, Claude probe and status line
config/             default profiles and settings
```

## Contributing

Issues and pull requests are welcome, especially new tile types, other AI providers, English translations of comments, and testing on other Touch Bar Macs.

## License

[MIT](LICENSE)

*Not affiliated with Apple, OpenAI or Anthropic. ChatGPT, Codex, Claude and Touch Bar are trademarks of their respective owners.*
