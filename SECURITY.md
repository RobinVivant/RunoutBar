# Security policy

Runout Bar runs next to tools that hold subscription tokens, so reports about how it handles them
are taken seriously.

## Report a vulnerability

Report it privately through
[GitHub's private vulnerability reporting](https://github.com/RobinVivant/RunoutBar/security/advisories/new).
Do not open a public issue. Keep tokens, `~/.config/teamclaude.json`, `~/.config/teamrouter.json`,
`~/.codex/config.toml` and unredacted `teamclaude status --json` output private.

Include the commit you run, your macOS version, what you did and what happened. This is a
personal project, so answers come as time allows. Fixes land on `main`, the only supported
version; there are no release branches.

## What is in scope

- A token, account name or other secret that the app writes, logs, shows or sends where it should
  not.
- A way to spend a banked reset, enable paid extra usage, switch accounts manually, restart the
  proxy or install a package outside the user's choices and documented first-launch behavior.
- Changes to Codex routing outside the automatic pooling settings.
- A way for a file or a server response to make the app run a command it was not built to run.

A report about TeamClaude, Codex, Antigravity or the services behind them belongs to those projects.

## How the app handles secrets

- Runout Bar uses the TeamClaude CLI and the proxy's control API. It never imports TeamClaude's
  internal modules. The app preserves OAuth credentials during local JSON edits and never logs,
  displays, caches or sends them. Atomic config writes use the proxy's lock and `0600` permissions.
- Claude resets and confirmed **Extra usage** edits can use a key saved in
  `~/.config/runout-bar/proxy-key` (`0600`) or `proxyApiKey` in the app config. **Use Local Key**
  copies `proxy.apiKey` to the private key file. Extra usage edits change only `allowExtraUsage`
  and `maxSpend` on the chosen Claude subscription.
- [Automatic Codex pooling](docs/codex-pooling.md) checks the enabled subscription count on disk
  against the running proxy. On a protected local proxy the app can use the operator key in
  memory for `POST /teamclaude/reload`. It checks the configured port and refuses redirects
  during setup. It adds a dedicated inference-only key to `proxy.clientKeys` and checks the
  client's restricted access with `GET /teamclaude/status`. Only that scoped key goes into
  the private Codex provider settings. The local receipt holds a fingerprint. Keys stay out
  of the companion, usage history, notifications and command-line arguments.
- `codex` and `agy` keep their own logins in their CLI and macOS Keychain stores. Runout Bar runs
  those CLIs directly and leaves their sign-in credentials alone. For Antigravity session
  counts, it opens local `conversation_summaries.db` stores read-only for run status and timestamps
  only — never credentials, OAuth tokens or message contents.
- The app checks the npm registry for updates and calls the running proxy for status, resets and
  reloads. The optional [iOS companion](README.md) uses local networking, Tailscale and optional
  APNs notifications. There is no telemetry.

[docs/banked-resets.md](docs/banked-resets.md) describes the reset flow in detail.
