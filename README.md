<h1 align="center">
  <img src="docs/banner.png" width="800" alt="Runout Bar: Claude, Codex and Google AI limits in your menu bar">
</h1>

<p align="center">
  <a href="https://github.com/RobinVivant/RunoutBar/actions/workflows/ci.yml"><img src="https://github.com/RobinVivant/RunoutBar/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/iOS-26%2B-black?logo=apple" alt="iOS 26 or later">
</p>

Runout Bar is a macOS menu bar app and Liquid Glass iOS companion that shows Claude subscription
usage from a local [TeamClaude](https://github.com/KarpelesLab/teamclaude) proxy alongside direct
Codex rate limits and Google AI subscription quotas as grouped level bars, with work-week runway
per capacity lane, a pace dashboard, Claude routing and extra-usage spend controls, API-key prepaid
credits, banked resets, automated Tailscale Serve sync, iOS widgets, Live Activities, and direct
APNs push alerts.

<p align="center">
  <img src="docs/screenshots/usage-dark.png" width="32%" align="top" alt="Usage tab: sessions, next limit wall, work-week runway across lanes, weekly pace chart and grouped account rows">
  <img src="docs/screenshots/detail-dark.png" width="32%" align="top" alt="Account view: 5-hour and weekly timelines, extra-usage spend and cap controls, banked resets and session details">
  <img src="docs/screenshots/sources-dark.png" width="32%" align="top" alt="Sources tab: TeamClaude pooling proxy, Claude routing, extra-usage overview, updates, sign-ins and Direct CLIs">
</p>

The screenshots show the made-up accounts of [demo mode](#try-it-without-an-account).

## Quickstart

You need macOS 15 or later on Apple silicon. On a Mac without
[TeamClaude](https://github.com/KarpelesLab/teamclaude), the app installs it on its first launch
to pool Claude accounts, which needs Node.js 20 or later (`brew install node`); a TeamClaude you
already have is used as it is, or set `"teamclaude": ""` in `~/.config/runout-bar/config.json` to
disable TeamClaude when only tracking Codex or Google AI. The Codex and
[Antigravity](https://antigravity.google) (`agy`) CLIs are optional.

```bash
curl -fsSL https://raw.githubusercontent.com/RobinVivant/RunoutBar/main/scripts/get.sh | bash
```

The [script](scripts/get.sh) downloads the latest release, checks it against its SHA-256 file and
its signature, copies `Runout Bar.app` to `~/Applications` and opens it. Grouped level bars appear
in the menu bar; click them for the dashboard. The first launch from an Applications folder
turns on Open at Login. Run the same line again to update.

After a first TeamClaude install the popover shows **Add Account**, which opens claude.ai to sign
in. The proxy starts once it has that account, and again at every login. Claude Code then runs
through it with `~/.local/bin/teamclaude run`.

Version 1.0 was called Usage Bar. The same line updates it: it removes `Usage Bar.app`, and the
first launch of Runout Bar moves your config, history and settings to the new names.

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
  serving on paid extra usage, red at the account's limit (`98%` by default for pooled Claude
  accounts, honoring per-account/per-window switch thresholds, and `100%` for direct Codex and
  Google AI CLIs), and grey when stale. A dot marks the account that TeamClaude routes new Claude
  requests to, and a warning triangle means an active source failed or a sign-in lapsed. Beside the
  bars, **Menu bar run-out** shows active extra-usage spend (`Cl $18` / `Cl paid`) when billing, the
  earliest active lane projected to run short (such as `G Wed 09:33`), or a green `✓` when every
  active lane lasts past the work week (`Earliest active lane`, `Claude pool only`, or `Off` in
  settings). Right click for Refresh, Open Dashboard and Quit.
- **Usage tab**: active sessions across TeamClaude and Google AI, the next real limit wall (keeping
  routine TeamClaude rotations separate from hard walls), and the **Work-week runway** card
  comparing every capacity lane (`Claude` pool, `Codex`, `Gemini`, `Claude and GPT`) against Friday
  19:00 with weekly headroom and pace ratio (`0.6×`, `1.2×`). Click any lane row for its pace,
  budget, paid-fallback status and account breakdown. Below sit banked resets, a **Weekly pace**
  chart (`All | Claude | Direct`) where pooled handoffs stay calm while real walls highlight in
  amber, and account rows grouped by source (`Anthropic · TeamClaude Pool`, `OpenAI · Codex`,
  `Google AI · Antigravity`), with pills for extra usage (`credits`, `credits off`, `billing`,
  `cap hit`, `out of credits`) and prepaid API-key credits (`API key`). Click any row for its window timelines,
  work-week runway, extra-usage controls, banked resets, models and details.
- **Activity tab**: weekly usage over 6 hours, 24 hours or 7 days (`All | Claude | Direct`), burn
  totals (`+X% in 24 h`) and extra-usage spend on every account card, and TeamClaude proxy token
  breakdown.
- **Pointer**: point at a chart for the reading at that time, and at a figure for what it is made
  of. Whatever lights up under the pointer acts on a click: a line in the pace chart, a stat tile,
  a legend entry or an activity card opens its account or tab, and the footer opens the Sources tab.
- **Sources tab**: TeamClaude proxy status, updates, Claude routing (`teamclaude switch`), usage
  check interval (`teamclaude probe`), extra-usage & credits overview, ~30-day Claude OAuth
  sign-ins and proxy health, followed by **Direct CLIs** (`OpenAI Codex` and `Google AI`) with
  their polling cadences and sign-ins.
- **Sign-ins**: a banner with a **Reconnect** (or **Sign In**) button from 5 days before a Claude
  account's sign-in ends, and when a provider refuses a Claude, Codex or Google AI sign-in. The
  account's row and detail view say how long it has left.
- **Notifications**: an account passes 90%, reaches its limit or comes back; every Claude account
  is full (naming any armed paid extra-usage fallback); an account starts or stops billing extra
  usage, reaches its spend cap, or runs out of credits; a sign-in is 5 days or 24 hours from its end, has expired or was
  refused; the proxy stops responding (two failed reads in a row) or recovers; a new TeamClaude
  release is out (once per version). Restarts started from the app do not notify. Click a sign-in
  notification to open that sign-in in the popover.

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
- **Remote controls**: switch TeamClaude routing, toggle `allowExtraUsage` / set monthly `maxSpend`
  caps, restart the TeamClaude proxy, edit manual renewal/cancellation subscription dates, and spend
  banked Codex or Claude resets gated behind Face ID + confirmation + idempotency keys.
- **Direct APNs & local expiry alerts**: configure your own Apple Developer APNs `.p8` key on your
  Mac for direct HTTP/2 push delivery (`low remaining %`, work-week runway, under-utilization
  nudges, prepaid credit balance, subscription renewals/cancellations, banked reset expiry, sign-in
  expiry, extra usage, and proxy health, with quiet hours), backed by on-device
  `UNCalendarNotificationTrigger` reminders for timed expiries when your Mac sleeps.

### Install & pair iOS

1. **Mac side**: in **Runout Bar -> Sources -> iOS Companion**, turn on **Enable iOS Companion API**
   (Runout Bar configures `tailscale serve` automatically when Tailscale is online; also toggle
   **Allow local Wi-Fi** if pairing on LAN). Optionally import an APNs `.p8` key from
   [Apple Developer Keys](https://developer.apple.com/account/resources/authkeys/list) for background
   push alerts.
2. **Sideload / Re-sign `.ipa`**: download `Runout-<version>-iOS-unsigned.ipa` from the
   [latest release](https://github.com/RobinVivant/RunoutBar/releases/latest) (unsigned, with no
   provisioning profiles or device UDIDs) and sign/install it with AltStore, SideStore, Sideloadly,
   or Xcode.
3. **Or build from source** (requires Xcode 26+, `brew install xcodegen`, and a connected iPhone):

   ```bash
   cp iOS/Config/Signing.local.xcconfig.example iOS/Config/Signing.local.xcconfig
   # Set DEVELOPMENT_TEAM = YOUR_TEAM_ID inside iOS/Config/Signing.local.xcconfig
   iOS/scripts/install.sh
   ```

4. Open **Runout** on your iPhone and scan the QR code (or tap the discovered Mac / paste the
   `runoutbar://pair?...` link).

## How it works

- **Work-week runway**: projects when each capacity lane reaches its limit (`98%` switch threshold
  for the pooled Claude accounts, `100%` for direct Codex and Google AI buckets) over work hours
  only, using recency-weighted pace over the last two workdays so mid-week switches between models
  show promptly. See [docs/pool-run-out.md](docs/pool-run-out.md).
- **Extra usage & API credits**: when a Claude subscription has Anthropic extra usage (overage or
  an org credit pool) enabled, Runout Bar surfaces whether TeamClaude is allowed to fall back to it,
  whether it is actively billing, and month-to-date spend against any local `maxSpend` or seat cap
  (plus `out of credits` or `billing error` when an org credit pool runs empty, since Anthropic's
  usage endpoint exposes per-seat spend and limit rather than a shared org balance).
  On a local proxy, the account's **Extra usage** card lets you toggle `allowExtraUsage`, set or
  clear a monthly `maxSpend` cap, and reload TeamClaude live after confirming. Anthropic API-key
  accounts (`type: "apikey"`) are kept separate from the subscription runway and show their
  `accounts[].credit` balance and cycle renewal.
- **Banked resets**: a banked reset clears an account's limits before their own reset. The app
  lists them for Claude and Codex accounts and spends one when you confirm; a spend cannot be
  undone. Its calls to Anthropic go through one queue that waits out rate limits and shows the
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

Account keys are TeamClaude account names; `openai` is the Codex login, and `google.<group>` is a
Google AI quota group (such as `google.gemini` and `google.claude-and-gpt`). Choose **Reload
Accounts** after editing.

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
| `codex` | Searched in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` | Codex CLI; `""` hides the Codex row |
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
- `codex app-server` (`account/rateLimits/read`) about every 2 minutes, and
  `account/rateLimitResetCredit/consume` when you spend a Codex reset.
- `agy -p "/usage" --output-format json` about every 5 minutes when the Antigravity CLI is
  installed. It is a read-only command: no model runs, the CLI holds the Google sign-in, and this
  app never sees a credential. It also reads Antigravity's local `conversation_summaries.db`
  stores (read-only run status and timestamps only) for Google AI session counts.
- `teamclaude login`, `codex login` or `agy acp --stdio` (`authenticate`), only when you choose
  Sign In or Reconnect. The command opens the provider's sign-in page in the browser and saves the
  new sign-in itself; the app reads neither the page nor the tokens.
- `npm install`, once, on a Mac that has no TeamClaude, and when you choose Install.
  `teamclaude service install` follows once TeamClaude has an account, when no LaunchAgent starts
  it yet.
- The npm registry, for the latest release of the installed proxy package (`teamrouter` or
  `@karpeleslab/teamclaude`). This is the app's only network call of its own.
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

To remove the app, choose Quit in its right-click menu, then delete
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
