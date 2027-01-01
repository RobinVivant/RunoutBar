<h1 align="center">
  <img src="docs/banner.png" width="800" alt="Runout Bar: Claude, Codex and Google AI limits in your menu bar">
</h1>

<p align="center">
  <a href="https://github.com/RobinVivant/RunoutBar/actions/workflows/ci.yml"><img src="https://github.com/RobinVivant/RunoutBar/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/iOS-26%2B-black?logo=apple" alt="iOS 26 or later">
</p>

Runout Bar tracks Claude, Codex and Google AI limits in your Mac menu bar and on your iPhone.
It uses [TeamClaude](https://github.com/KarpelesLab/teamclaude) to rotate Claude and Codex
subscriptions in separate pools. With just one Codex subscription, it reads the CLI directly.

**[Install on Mac](#quickstart)** · **[Pair your iPhone](#install-and-pair-your-iphone)** ·
**[Set up Codex pooling](#automatic-codex-pooling)** ·
**[Downloads and checksums](https://github.com/RobinVivant/RunoutBar/releases/latest)**

<p align="center">
  <img src="docs/screenshots/usage-dark.png" width="32%" align="top" alt="Usage tab: sessions, next limit wall, work-week runway across lanes, weekly pace chart and grouped account rows">
  <img src="docs/screenshots/detail-dark.png" width="32%" align="top" alt="Account view: 5-hour and weekly timelines, extra-usage spend and cap controls, banked resets and session details">
  <img src="docs/screenshots/sources-dark.png" width="32%" align="top" alt="Sources tab with the active Codex pool, Claude routing, sign-ins and direct CLIs">
</p>

The screenshots show the made-up accounts of [demo mode](#try-it-without-an-account).

## Quickstart

You need macOS 15 or later on Apple silicon. On a Mac without
[TeamClaude](https://github.com/KarpelesLab/teamclaude), the app installs it on its first launch
to pool Claude and Codex accounts. This needs Node.js 20 or later (`brew install node`).
Runout Bar uses an existing installation when available. Set `"teamclaude": ""` in
`~/.config/runout-bar/config.json` to track direct CLIs only. The Codex and
[Antigravity](https://antigravity.google) (`agy`) CLIs are optional.

```bash
curl -fsSL https://raw.githubusercontent.com/RobinVivant/RunoutBar/main/scripts/get.sh | bash
```

The [script](scripts/get.sh) checks the Mac download against its SHA-256 file, verifies the app
signature, copies `Runout Bar.app` to `~/Applications` and opens it. Click the level bars in the
menu bar for the dashboard. The first launch from an Applications folder turns on Open at Login.
Run the same command again to update. If you also use Runout on your iPhone, install the
[matching companion](#install-and-pair-your-iphone) to see pooled Codex accounts there.

After a first TeamClaude install, choose **Add Account** for Claude or **Add Codex** for a
ChatGPT subscription. The proxy starts with the first account and at every login. Claude Code runs
through it with `~/.local/bin/teamclaude run`.

Version 1.0 was called Usage Bar. The same line updates it: it removes `Usage Bar.app`, and the
first launch of Runout Bar moves your config, history and settings to the new names.

### Automatic Codex pooling

Starting with 1.8.0, Runout Bar can route new Codex CLI sessions through TeamClaude.
Install the Codex CLI and use a local proxy. TeamClaude describes
[Codex support as experimental](https://github.com/KarpelesLab/teamclaude/blob/master/docs/accounts.md#codex-accounts-experimental).

1. On your Mac, open **Sources > Codex pool > Add Codex** for each ChatGPT subscription you own.
   You can also run `teamclaude login --codex` in Terminal. The separate `codex login` doesn't count.
2. Leave **Automatic** on. With two or more enabled subscriptions, the pool becomes **active**
   on refresh. If both are already configured, skip straight to this step.
3. Start or resume a `codex` thread. TeamClaude rotates requests as limits approach. **Usage** shows
   each account, the next route and one combined Codex runway on your Mac and paired iPhone.
   Runout Bar switches saved `openai` threads in Codex's local `state_*.sqlite` index to its
   managed provider (and restores them to `openai` if you turn pooling off) while leaving custom
   providers untouched; already-running Codex processes may need a restart to pick up the change.
   If a local Codex subscription shares an email with a Claude subscription, Runout Bar
   automatically gives the Codex entry a unique TeamClaude name (`<name> (Codex)`) so manual
   routing and banked resets work for both providers.

If the proxy requires a key, use TeamClaude 1.1.34 or later. Runout Bar creates a dedicated
inference-only key and saves it in owner-only Codex settings. The admin key and subscription
tokens stay out of those settings.

Turning off **Automatic** or dropping below two subscriptions restores the previous default and
revokes the managed key. Runout Bar leaves custom providers and endpoints alone.
[Read the setup and recovery guide](docs/codex-pooling.md).

### Download by hand

1. Download `Runout-Bar-<version>-arm64.zip` from the
   [latest release](https://github.com/RobinVivant/RunoutBar/releases/latest) and unzip it.
2. Move `Runout Bar.app` to `/Applications` or `~/Applications`.
3. Open it. macOS blocks the first launch of a copy downloaded with a browser, because the build
   is not notarized by Apple: choose **Done**, open **System Settings > Privacy & Security**,
   scroll to the message about Runout Bar and choose **Open Anyway**. From a terminal, this does
   the same:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Runout Bar.app"
   ```

If you update from Usage Bar 1.0 by hand, delete `Usage Bar.app` yourself.

The install script does not hit this block: `curl` does not mark its downloads as coming from
the internet, so macOS has nothing to check.

### Build from source

With a Swift 6 toolchain (Xcode or the Command Line Tools), this builds `Runout Bar.app`, copies
it to `~/Applications` and opens it. A build made on your own Mac opens without the block.

```bash
git clone https://github.com/RobinVivant/RunoutBar.git
cd RunoutBar
scripts/install.sh
```

### Try it without an account

Demo mode runs the app on made-up accounts, without TeamClaude, Codex or Google AI. It reads none
of them, saves no history, sends no notifications, and every action answers "Demo data: nothing
was changed".

```bash
swift run RunoutBar --demo
```

## What it shows

- **Menu bar** <img src="docs/screenshots/menubar.png" height="20" alt="Grouped level bars with a pool rail and earliest short lane in the menu bar">:
  one level bar per account grouped by source (with a pool rail under multi-account TeamClaude bars),
  or a single bar per capacity lane in **Per lane (compact)** mode. Bars turn orange at 90% or while
  serving on paid extra usage, red at the account's limit (`98%` by default for pooled Claude and Codex
  accounts, honoring per-account/per-window switch thresholds, and `100%` for direct Codex and
  Google AI CLIs), and grey at the last known level when stale. A dot marks the route in each pool.
  A warning triangle means a source or sign-in needs attention. Beside the
  bars, **Menu bar run-out** shows the earliest active lane projected to run short (such as `G Wed 09:33`), or a green `✓` when every
  active lane lasts past the work week (`Earliest active lane`, `Claude pool only`, or `Off` in
  settings). While paid credits carry the Claude pool, the money spent this month and the cap show
  there instead in every mode (`Cl $18/$500`, or `Cl credits, cap $500` before the amount is known). `low` means every Claude account is
  past its switch threshold with some included quota left, and `credits?` that TeamClaude tries
  credits it has not read yet. Right click for Refresh, Open Dashboard and Quit.
- **Usage tab**: active sessions across TeamClaude and Google AI, the next real limit wall (keeping
  routine TeamClaude rotations separate from hard walls), and the **Work-week runway** card
  comparing every capacity lane (`Claude` pool, `Codex`, `Gemini`, `Claude and GPT`) against Friday
  19:00 with weekly headroom and pace ratio (`0.6×`, `1.2×`). Click any lane row for its pace,
  budget, paid-fallback status and account breakdown. Below sit banked resets, a **Weekly pace**
  chart (`All | Pooled | Direct`) where pooled handoffs stay calm while real walls highlight in
  amber, and account rows grouped by source (`Anthropic · TeamClaude Pool`, pooled or direct Codex,
  `Google AI · Antigravity`), with pills for extra usage (`credits`, `credits off`, `on credits`,
  `cap hit`, `out of credits`, `credits unknown`) and prepaid API-key credits (`API key`). Click any row for its window timelines,
  work-week runway, extra-usage controls, banked resets, models and details.
- **Activity tab** shows weekly usage over 6 hours, 24 hours or 7 days (`All | Pooled | Direct`), burn
  totals (`+X% in 24 h`) and extra-usage spend on every account card, and TeamClaude proxy token
  breakdown.
- **Pointer**: point at a chart for the reading at that time, and at a figure for what it is made
  of. Whatever lights up under the pointer acts on a click: a line in the pace chart, a stat tile,
  a legend entry or an activity card opens its account or tab, and the footer opens the Sources tab.
- **Sources** shows proxy health, updates, Claude and Codex routing, the usage check interval,
  extra usage, credits and sign-ins. **Direct CLIs** includes Codex when it runs outside the pool.
- **Sign-ins**: a banner with a **Reconnect** (or **Sign In**) button from 5 days before a Claude
  account's sign-in ends, and when a provider refuses a Claude, Codex or Google AI sign-in. The
  account's row and detail view say how long it has left.
- **Notifications** cover quota changes, a full Claude or Codex pool, extra-usage billing, spend
  caps and empty credits. Runout Bar also warns of expiring or refused sign-ins, proxy outages
  after two failed reads, recovery and new TeamClaude releases. Restarts started from the app
  stay quiet. Click a sign-in notification to open that sign-in in the popover.

Pace uses the proxy's own forecast when it has one, then the rate measured over the last
30 minutes, then the average since the window began.

## iOS Companion

The native iOS 26+ Liquid Glass companion app (**Runout**) mirrors live readings, pace charts, and
remote controls from your Mac over an encrypted Tailscale tunnel or local Wi-Fi, with Home/Lock
Screen widgets, Dynamic Island Live Activities, and push notifications.

<p align="center">
  <img src="docs/screenshots/ios-usage-dark.png" width="23%" align="top" alt="iOS Usage tab with Liquid Glass runway hero card and per-account level bars">
  <img src="docs/screenshots/ios-detail-dark.png" width="23%" align="top" alt="iOS Account Detail view with rate-limit windows, remote controls, banked resets, and subscription dates">
  <img src="docs/screenshots/ios-activity-dark.png" width="23%" align="top" alt="iOS Activity tab with Swift Charts weekly quota history and burn pace runway">
  <img src="docs/screenshots/ios-alerts-dark.png" width="23%" align="top" alt="iOS Alerts settings showing push status and alert category toggles">
</p>

The iOS screenshots show the built-in [demo mode](#try-it-without-an-account) (`RUNOUT_DEMO=1`).

- **Tailscale Serve & Local Wi-Fi sync**: turning on **Enable iOS Companion API** in **Sources ->
  iOS Companion** automatically runs `tailscale serve --bg --https=8445` when Tailscale is online
  and advertises local Wi-Fi (`_runoutbar._tcp`) when allowed. iOS prefers Tailscale HTTPS and falls
  back to local Wi-Fi automatically, keeping the live connection open over Server-Sent Events (SSE)
  and propagating your Mac's `tailscaleURL` in snapshots.
- **Widgets & Live Activities**: ships Small, Medium, Large, Inline, Circular, and Rectangular
  widgets with an interactive Refresh intent and shared App Group cache (updated silently on push via
  `UNNotificationServiceExtension`), plus Dynamic Island / Lock Screen Live Activities when paying
  extra usage or when work-week runway turns critical.
- **Remote controls**: switch TeamClaude routing (Claude and pooled Codex), toggle
  `allowExtraUsage` / set monthly `maxSpend` caps, restart the TeamClaude proxy, edit manual
  renewal/cancellation subscription dates, and spend banked Claude, direct Codex, or pooled Codex
  resets with Face ID and confirmation.
- **Direct APNs & local expiry alerts**: configure your own Apple Developer APNs `.p8` key on your
  Mac for direct HTTP/2 push delivery (`low remaining %`, work-week runway, under-utilization
  nudges, prepaid credit balance, subscription renewals/cancellations, banked reset expiry, sign-in
  expiry, extra usage, and proxy health, with quiet hours), backed by on-device
  `UNCalendarNotificationTrigger` reminders for timed expiries when your Mac sleeps.

### Install and pair your iPhone

1. On your Mac, go to **Sources > iOS Companion** and turn on **Enable iOS Companion API**.
   Runout Bar configures Tailscale Serve when Tailscale is online. Turn on **Allow local Wi-Fi**
   to pair over your local network.
2. Download `Runout-<version>-iOS-unsigned.ipa` and its `.sha256` file from the
   [same release as the Mac app](https://github.com/RobinVivant/RunoutBar/releases/latest).
   The IPA includes the companion, widgets and notification extension. Sign it before installing
   with AltStore, SideStore or Sideloadly. For a build signed with your own Apple development
   team, follow the [Xcode instructions](#install-with-xcode) below.
3. Open **Runout** on your iPhone. On first setup, scan the QR code in the Mac app or choose
   the discovered Mac. If you already paired these devices, check that **Usage** refreshes.

For background push alerts, you can import an APNs `.p8` key from
[Apple Developer Keys](https://developer.apple.com/account/resources/authkeys/list) on your Mac.

#### Install with Xcode

Use Xcode 26 or later and a connected iPhone. From the repository root, install XcodeGen
and create a local signing file once.

```bash
brew install xcodegen
cp -n iOS/Config/Signing.local.xcconfig.example iOS/Config/Signing.local.xcconfig
```

Set `DEVELOPMENT_TEAM` in `iOS/Config/Signing.local.xcconfig` to your Apple team ID.
Run this command to install or update the companion.

```bash
iOS/scripts/install.sh
```

## How it works

- **Work-week runway**: projects when each capacity lane reaches its limit (`98%` switch threshold
  for pooled Claude and Codex accounts, `100%` for direct Codex and Google AI buckets), using
  recency-weighted pace over the last two workdays so mid-week switches between models show
  promptly. Nights and weekends count at the pace measured then. See [docs/pool-run-out.md](docs/pool-run-out.md).
- **Extra usage & API credits**: when a Claude subscription has Anthropic extra usage (overage or
  an org credit pool) enabled, Runout Bar surfaces whether TeamClaude is allowed to fall back to it,
  whether it is actively billing, and month-to-date spend against any local `maxSpend` or seat cap
  (plus `out of credits` or `billing error` when an org credit pool runs empty, since Anthropic's
  usage endpoint exposes per-seat spend and limit rather than a shared org balance).
  An account that has used up its week and runs on credits has its own **Credits** line with the
  amount and the cap, apart from the limit percentages. Only TeamClaude's usage checks read the
  spending, so a reading older than 10 minutes says when it was taken. `credits unknown` means
  the last check found no credits and none has succeeded since: TeamClaude does not use credits
  added later until one does.
  On a local proxy, the account's **Extra usage** card lets you toggle `allowExtraUsage`, set or
  clear a monthly `maxSpend` cap, and reload TeamClaude live after confirming. Anthropic API-key
  accounts (`type: "apikey"`) are kept separate from the subscription runway and show their
  `accounts[].credit` balance and cycle renewal.
- **Banked resets** clear an account's limits early. You can list and spend a Claude, pooled Codex,
  or direct Codex reset after confirmation (and Face ID on iPhone). A spend cannot be undone.
  Proxy reset calls go through per-provider queues that wait out rate limits and show the
  wait. See [docs/banked-resets.md](docs/banked-resets.md).
- **Sign-ins**: a Claude sign-in ends a fixed time after its login, about 30 days, and the
  account then leaves rotation and its readings stop. TeamClaude reports the end date, and the
  app reads a refused Codex or Google AI CLI login from the error of its limits read. **Reconnect**
  (or **Sign In**) runs `teamclaude login --oauth`, `teamclaude login --codex`, `codex login` or
  `agy acp --stdio` (`authenticate`), which opens the browser with a local callback so no code has
  to be pasted back; the running proxy takes a renewed TeamClaude sign-in without a restart. The
  login renews the account the browser is signed in to, so sign in to claude.ai, chatgpt.com or
  accounts.google.com as that account first; the app says so when another account was renewed
  instead. A long-lived token is renewed in a terminal, and the app copies its command.
- **TeamClaude install**: when the app finds no TeamClaude CLI, no LaunchAgent, no TeamClaude
  config and nothing listening on the proxy's port, it installs the latest release without asking:
  the package with npm and a link to its CLI. It does this once per Mac, and never again after it
  has seen a TeamClaude there. A proxy without an account exits as it starts, so the LaunchAgent
  that `teamclaude service install` writes comes after **Add Account**. With traces of another
  copy, or after a removal, the app shows an **Install** button instead; after a failed attempt,
  **Try Again**. See [docs/teamclaude-updates.md](docs/teamclaude-updates.md#first-install).
- **TeamClaude updates**: the app asks the npm registry for the latest release every 6 hours.
  **Update…** asks for confirmation, installs the release with npm and restarts the proxy. See
  [docs/teamclaude-updates.md](docs/teamclaude-updates.md).

## Configuration

Everything works without a config file. To name, color and order accounts, create
`~/.config/runout-bar/config.json`, or choose **Edit Accounts…** in the settings menu to write a
starter file from the current accounts:

```json
{
  "accounts": {
    "me@example.com": { "letter": "P", "label": "Personal", "color": "#0a84ff", "noFiveHourLimit": true },
    "work@example.com": { "letter": "W", "label": "Work", "color": "#bf5af2" },
    "openai": { "letter": "O", "label": "Codex", "color": "#ff6482" },
    "google.gemini": { "letter": "G", "label": "Gemini", "color": "#e09f00" },
    "google.claude-and-gpt": { "letter": "C", "label": "Claude and GPT", "color": "#64d2ff" }
  },
  "order": ["me@example.com", "work@example.com", "openai", "google.gemini", "google.claude-and-gpt"]
}
```

Use the TeamClaude account name for Claude, `codex:<name>` for pooled Codex (for example
`codex:studio@example.com`), `openai` for direct Codex and `google.<group>` for a Google AI quota
group. Choose **Reload Accounts** after editing.

| Key | Default | Meaning |
|-----|---------|---------|
| `accounts.<name>.letter`, `label`, `color`, `symbol` | From the name and a palette | Badge letter, display name, `#rrggbb` color, SF Symbol |
| `accounts.<name>.noFiveHourLimit` | `false` | The account has no 5-hour session window, for example a verified subscription |
| `order` | Proxy order, followed by Codex and Google AI | Display order of account keys |
| `teamclaude` | `~/.local/bin/teamclaude` | TeamClaude / TeamRouter CLI; also checks `teamrouter` and `teamclaude` across `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, where the LaunchAgent runs it from, and in the Volta, Bun, pnpm, npm and nvm folders. Set to `""` to disable TeamClaude |
| `teamclaudeInstallDir` | `~/.local/share/teamclaude` | npm prefix that holds the proxy (`teamrouter` or `@karpeleslab/teamclaude`) |
| `npm` | `/opt/homebrew/bin/npm` | npm used for the install and for updates |
| `node` | `/opt/homebrew/bin/node` | Node checked before an install; its folder comes first on the `PATH` of the proxy CLI commands the app runs |
| `proxyService` | `com.karpeleslab.teamclaude` | LaunchAgent label to restart (`com.karpeleslab.teamrouter` is also detected automatically) |
| `proxyLog` | `~/Library/Logs/teamclaude.log` | Log opened by the Log button (falls back to the active LaunchAgent log or `~/Library/Logs/teamrouter.log`) |
| `dashboard` | `http://127.0.0.1:3456/teamclaude/dashboard` | Dashboard URL and control-route origin (supports `/teamrouter/...` too) |
| `proxyApiKey` | Unset | Optional `x-api-key` for `/teamclaude/resets*` and `/teamclaude/reload` when `proxy.trustLoopback` is `false` or remote (overrides `~/.config/runout-bar/proxy-key` only when that file is absent) |
| `codex` | Searched in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` | Codex CLI path. Set `""` to hide Codex and turn off automatic pooling |
| `agy` | Searched in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` | Antigravity CLI; `""` hides the Google AI rows |
| `workWeek` | `{"days": ["Mon", "Tue", "Wed", "Thu", "Fri"], "start": "09:00", "end": "19:00"}` | Work days and hours for the work-week runway; the last day's `end` is the target |

Without `noFiveHourLimit`, an account whose 5-hour reading stops updating while its weekly
reading stays fresh drops the old 5-hour value and says "No 5-hour window reported since" in its
detail view.

The settings menu also sets what the menu bar shows (level bars, level bars and percent, or
letters and numbers), bar grouping (per account grouped, or per lane compact), whether numbers
count used or remaining capacity, which work-week run-out time appears in the menu bar,
notifications, and Open at Login.

## What it reads and sends

- `teamclaude status --json` every 60 seconds. The CLI adds the proxy key itself.
- For direct Codex, `codex app-server` reads `account/rateLimits/read` about every 2 minutes and
  calls `account/rateLimitResetCredit/consume` when you confirm a reset.
- For automatic routing, Runout Bar checks the saved and live subscription counts and uses
  `config/read` and `config/batchWrite` to manage the [local Codex provider](docs/codex-pooling.md).
  A protected local proxy gets a dedicated inference-only key in private Codex settings.
- `agy -p "/usage" --output-format json` about every 5 minutes when the Antigravity CLI is
  installed. It is a read-only command: no model runs, the CLI holds the Google sign-in, and this
  app never sees a credential. It also reads Antigravity's local `conversation_summaries.db`
  stores (read-only run status and timestamps only) for Google AI session counts.
- `teamclaude login`, `codex login` or `agy acp --stdio` (`authenticate`), only when you choose
  Add Account, Add Codex, Sign In or Reconnect. The command opens the provider's sign-in page
  in the browser and saves the new sign-in itself.
- `npm install`, once, on a Mac that has no TeamClaude, and when you choose Install.
  `teamclaude service install` follows once TeamClaude has an account, when no LaunchAgent starts
  it yet.
- The npm registry, for the latest release of the installed proxy package (`teamrouter` or
  `@karpeleslab/teamclaude`).
- The running proxy's control routes (`GET /teamclaude/resets`, `POST /teamclaude/resets/read`,
  `POST /teamclaude/resets/redeem`, and `POST /teamclaude/reload`; or `/teamrouter/...`), using
  `~/.config/runout-bar/proxy-key` (`0600`) or `proxyApiKey` in `config.json`. If a local proxy
  returns HTTP `401`, clicking **Use Local Key** copies only `proxy.apiKey` from your local
  TeamRouter/TeamClaude config into `proxy-key` (`0600`). When you explicitly save **Extra usage**
  settings for a local proxy, Runout Bar atomically updates only `allowExtraUsage` and `maxSpend`
  on that account entry (`0600`) and calls `/reload`. It never logs, caches or transmits OAuth
  tokens or imports TeamClaude's `src/` modules.
- `~/Library/Application Support/RunoutBar/history.json`: 8 days of samples for the charts and
  pace.
- `~/Library/Application Support/RunoutBar/alerts.json`: what was last notified.
- When **Enable iOS Companion API** is enabled:
  - Runs an embedded authenticated HTTP/1.1 + SSE server (`NWListener` bound to `127.0.0.1`, or
    local Wi-Fi with `_runoutbar._tcp` Bonjour only when **Allow local Wi-Fi** is enabled) using a
    `0600` Bearer token at `~/.config/runout-bar/companion-token`.
  - Automatically runs `tailscale status --self --json` and `tailscale serve --bg` / `off` when
    Tailscale is installed and online, keeping traffic private inside your tailnet (`tailnet only`).
  - Stores companion settings, registered iOS device push tokens, and manual subscription dates in
    `~/Library/Application Support/RunoutBar/{companion-settings.json,companion-devices.json,subscriptions.json}`
    (`companion-devices.json` with `0600` permissions), and sends APNs pushes directly to
    `api.push.apple.com` / `api.sandbox.push.apple.com` only if you configure an `.p8` key in
    `~/.config/runout-bar/apns-config.json` (`0600`).

There is no telemetry. [SECURITY.md](SECURITY.md) says how to report a vulnerability.

Before removing the app, turn off **Sources > Codex pool > Automatic** and wait for Runout Bar
to restore your Codex settings. Choose Quit in its right-click menu, then delete
`~/Applications/Runout Bar.app`, `~/Library/Application Support/RunoutBar` and
`~/.config/runout-bar`. To remove a TeamClaude that the app installed, run
`~/.local/bin/teamclaude service uninstall`, then delete `~/.local/share/teamclaude` and
`~/.local/bin/teamclaude`. Its accounts are in `~/.config/teamclaude.json`.

## Development

```bash
swift test --package-path Packages/RunoutDomain      # cross-platform RunoutDomain test suite
swift test                                            # RunoutCore & companion server test suite
swift run RunoutBar --demo                            # macOS app on made-up accounts
swift run RunoutBar --snapshot /tmp/runout-bar --demo # macOS screens in dark and light, as PNG files
scripts/build-app.sh                                  # macOS release app bundle in build/
scripts/package-ios-release.sh                        # unsigned iOS .ipa + .sha256 in build/
cd iOS && xcodegen generate                           # regenerate RunoutCompanion.xcodeproj
```

- `Packages/RunoutDomain`: cross-platform models, capacity lanes, work-week runway, alerts, manual
  subscriptions, and companion/widget wire protocol.
- `Sources/RunoutCore`: status, Codex and Google AI parsing, Claude resets and API queue, companion
  HTTP/SSE server, Tailscale helper, direct APNs client, update logic and process helpers. Covered
  by `Tests/RunoutCoreTests`.
- `Sources/RunoutBar`: the macOS status item, popover and SwiftUI views.
- `iOS/`: native iOS 26+ Liquid Glass companion app (`RunoutCompanion`), Home/Lock Screen widgets +
  Live Activity (`RunoutWidgets`), push cache updater (`RunoutNotificationService`), shared
  Keychain/App Group networking (`Shared`), and XcodeGen spec (`iOS/project.yml`).
- `scripts/`: build, install, packaging, icon and brand image scripts.
- `docs/`: how the projection, the resets and the updates work.

Without `--demo`, `swift run RunoutBar` reads your real TeamClaude, Codex and Google AI, and
`--snapshot` renders your real accounts.

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the setup,
the checks and the guidelines, and the [Code of Conduct](CODE_OF_CONDUCT.md) applies to every
project space.

## License

[MIT](LICENSE).

Runout Bar is an independent project. It is not affiliated with or endorsed by Anthropic, OpenAI,
Google or the TeamClaude authors.
