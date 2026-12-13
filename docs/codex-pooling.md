# Codex pooling

Runout Bar uses [TeamClaude's experimental Codex support](https://github.com/KarpelesLab/teamclaude/blob/master/docs/accounts.md#codex-accounts-experimental)
for your own ChatGPT subscriptions on this Mac. TeamClaude chooses an account for each request
and rotates as limits approach. Claude and Codex have separate quotas and routes.

## Add a subscription

1. Install the Codex CLI and use a local TeamClaude or TeamRouter proxy. Runout Bar can install
   TeamClaude on first launch. A proxy that requires a key needs version 1.1.34 or later.
2. Choose **Sources > Codex pool > Add Codex**. Sign in to the ChatGPT account you want to add.
   Repeat for each subscription. You can also run `teamclaude login --codex` in Terminal.
3. Leave **Automatic** on. When **active** appears, new and resumed `codex` threads route through
   TeamClaude. Already-running Codex processes may need to restart to pick up the updated config.

The regular refresh runs every minute. Runout Bar counts enabled Codex OAuth subscriptions
in the local proxy config and requests a reload if the live count differs and either count
is at least two. Only the running proxy's account list can activate or remove a route. Disabled
accounts, API keys, Claude accounts and the separate `codex login` do not count.

With one subscription or none, the direct CLI supplies usage and banked resets. With two or more,
the Usage tab shows each subscription's windows and one Codex runway. A single full subscription
can hand off to another with room. The routing badge shows TeamClaude's default for a new request.
Model-specific routes and existing sessions can use a different account. To prefer an account, use
the menu under **Codex pool** or **Route here** in the account view (on Mac or iPhone). TeamClaude
resolves switches and banked resets by account name across all providers, so when a local Codex
entry shares a name with a Claude entry (for example the same email), Runout Bar automatically
renames the local Codex entry to `<name> (Codex)` in TeamClaude's config and reloads the proxy
while keeping the clean display name in the UI. Remote or duplicate non-Codex names still disable
name-based controls until made unique. Automatic rotation always works.

## What changes on this Mac

Runout Bar uses the Codex app server's `config/read` and `config/batchWrite` methods to set
`model_provider` and `model_providers.runout_teamclaude` in the CLI's user settings, normally
`~/.codex/config.toml`. The provider sends Responses API requests to the local proxy's
`/backend-api/codex` endpoint. Changes use the version of the settings just read, so a concurrent
edit can cancel the write. Runout Bar leaves a custom provider, endpoint or conflicting entry
alone. It also skips symlinked settings to keep keys out of shared dotfiles.
Profiles and clients that explicitly choose another provider keep that choice.

When pooling activates, Runout Bar also updates `threads.model_provider` from `openai` to
`runout_teamclaude` in Codex's local `state_*.sqlite` index so previously created OpenAI threads
(including resumed T3 Code or Codex CLI threads) use the pool instead of staying pinned to direct
`openai`. Rollout JSONL files and custom-provider threads (such as `openrouter`) are never touched.
When pooling turns off, `runout_teamclaude` rows in `state_*.sqlite` are restored to `openai` so
threads created while pooled stay resumable.

If local requests require authentication, Runout Bar creates the `runout-bar-codex` client in
TeamClaude's `proxy.clientKeys` with `scope` set to `inference`. It reloads the proxy and checks
that the client is denied access to the control API. Codex stores only this client's key in the
provider's `x-api-key` header in owner-only settings (`0600`). Keep that file private. The
proxy's admin key and subscription tokens stay out of Codex settings. An exempt local connection
needs no client key.

The private receipt at `~/Library/Application Support/RunoutBar/codex-routing.json` records the
previous OpenAI default, managed paths, local address, setup progress and a key fingerprint.
It lets Runout Bar resume an interrupted change without keeping another copy of the key.

## Turn it off or resolve a warning

- Turn off **Automatic** before uninstalling Runout Bar or TeamClaude. The same cleanup happens
  when the proxy reports fewer than two subscriptions. Runout Bar restores the previous default,
  removes its provider and revokes its matching client key. Quitting the app leaves the route
  in place. Start a new Codex session after a change.
- A failed status read leaves settings alone. If a saved sign-in is missing from the proxy,
  choose **Retry Reload** in Sources. A reload keeps the running proxy in place.
- If you changed the provider yourself, Runout Bar preserves your edit. Review the selected
  provider and the `runout_teamclaude` entry before retrying. If your CLI lacks the configuration
  methods, update it and refresh.
- **Demo** and **snapshot** runs never configure a provider or create a key.
