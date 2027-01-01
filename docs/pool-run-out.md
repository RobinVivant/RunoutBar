# Work-week runway

Runout Bar projects when each **capacity lane** runs out against the end of the work week, and
shows the bottleneck in the menu bar and on the Usage tab.

## Capacity lanes and thresholds

Each fungible quota tank is projected as its own lane:

- **Claude (TeamClaude pool)**: combines every Claude subscription account's weekly window (keeping
  metered `type: "apikey"` entries out of the subscription lane). The pool runs out of included
  quota when every Claude account reaches its switch threshold (`98%` by default, honoring
  per-account and per-window overrides). A single account reaching its threshold while another
  Claude account has headroom is a routine rotation, not a hard stop; if an account has paid extra
  usage armed, Runout Bar distinguishes paid fallback and live billing from a hard stop.
  A spent pool does not read as out while an account's credits carry it.
- **[Codex pool](codex-pooling.md)** combines the weekly windows of two or more enabled Codex
  subscriptions when automatic pooling is on. The proxy's switch thresholds apply here too.
  Only another Codex subscription can take over when one reaches its limit.
- **Direct CLIs** each have an independent lane with a hard stop at `100%`. These include the
  single direct Codex login when pooling is off and the Google AI quota groups.

The target is the end of the work week, Friday `19:00` by default; once it passes, the target is
next Friday.

## How the projection works

- **Pace**: points used per work hour over the last two workdays. A one-point wobble in readings is
  ignored; a larger drop is treated as a reset. A weekly reading that drops and is back within 30
  minutes is a source answering with the old and the new week in turn, and is left out.
  - Usage at night and at the weekend has a pace of its own, in points per hour outside work. It
    never raises the work pace, and it is zero for a lane that rests then.
  - Usage between two readings is spread evenly over the time between them.
  - When at least two work hours exist both today and in the prior workday, pace weights today at
    `65%` and the prior workday at `35%` so shifting load between models shows promptly.
  - When a lane was flat in the prior workday and starts burning today, pace uses today's active
    rate directly once at least two work hours have elapsed today.
  - Lanes with under `0.5` points burned in the window (or untouched `starts on first use`
    windows) appear as **idle**.
- **Budget and pace ratio**: the highest rate (`pts/work h` or `%/work h`) that still lasts until
  Friday `19:00`, with off hours in the same proportion, plus the ratio (`pace / budget`) so lanes
  are directly comparable across providers.
- **Projection**: each lane burns at its work pace during work hours and at its off-hours pace the
  rest of the time, drains the account whose week resets first (for pooled lanes), and adds each
  account's capacity back at its own reset.
- **Units**: a point is one percent of one account's weekly limit, so pooled accounts are treated
  as the same size. Per-model weekly windows and 5-hour windows are tracked separately.

**Menu bar run-out** in the settings menu chooses between **Earliest active lane** (default),
**Claude pool only**, and **Off**.

## When readings are late

Every account in a pooled lane needs a reading that still counts, or the lane shows **stale**.
Normally a reading counts for two usage-check intervals plus a minute. While the provider
rate-limits the usage checks (HTTP 429), the last reading counts for up to 12 hours, and the
account row says when it was taken (`as of 11:05`).
