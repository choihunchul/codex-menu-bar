# Codex Menu Bar

Codex Menu Bar is a local Codex, Cursor, and Antigravity plugin plus a macOS menu bar companion app with Claude subscription quota monitoring.

![Codex Menu Bar Screenshot](assets/screenshot.png)

The plugin exposes an MCP status bridge. The companion app watches `~/.codex-menu-bar/status.json` and shows:

- `Codex | / - \` while running
- `Codex` when idle
- `Codex ?` when waiting for input
- `Codex *` when there is a message
- `Codex !` when something needs attention

It also watches recent Codex local activity files under `~/.codex/`. If those files change in the last few seconds, the app automatically switches to the animated running state even when no MCP/CLI status update was sent.

## Cursor, Antigravity & Claude Support

The macOS menu bar app supports multi-agent and multi-editor status monitoring with dedicated LED status dots and usage panels:

* **Cursor Editor Support**:
  - **Activity Watcher**: Monitors user activity via `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb-wal` modifications, and checks background execution logs under `~/Library/Application Support/Cursor/logs/` for active Cursor Agent/Composer tasks.
  - **LED Indicator**: Displays a **Teal LED dot** next to the main status icon, representing active agent or composer execution.
  - **Usage Panel**: Displays API and included usage percentages, included and bonus usage, on-demand spend, and the billing-cycle reset time in the **Cursor Tab**. It reads your session token from Cursor's local storage and queries Cursor's dashboard APIs. Newer Cursor builds encrypt the token with Electron safeStorage; the app decrypts it with the `Cursor Safe Storage` Keychain key. Background refreshes never prompt, so click the **Cursor Quota** menu item once and choose **Always Allow** to grant access.
* **Antigravity (AGY) Support**:
  - **Activity Watcher**: Watches local activity files under `~/.gemini/antigravity/` to track agent operations.
  - **LED Indicator**: Displays a **Purple LED dot** showing current agent task status.
  - **Usage Panel**: Displays Gemini and Claude/GPT weekly and five-hour quotas with reset dates in the **AGY Tab**, using the signed-in Antigravity CLI. Activity information remains available when quotas cannot be read.
* **Claude Subscription Support**:
  - **Usage Panel**: Displays a recent five-hour token graph, today and this week's local token totals, and session, weekly, and available model-specific quota windows in a dedicated **Claude Tab**, with reset times, countdowns, and optional extra usage.
  - **Authentication**: Uses an existing Claude Code subscription login from its credentials file or macOS Keychain, with fallback to a single managed Orca Claude account when the default login is missing or expired. The source is displayed beside the update time. The **Refresh** button can request Keychain access; automatic polling does not display credential prompts.
* **Status Dot Indicators**:
  - **Running/Thinking**: Solid Purple (AGY) / Teal (Cursor) dot.
  - **Awaiting Approval**: Orange blinking dot.
  - **Completed/Done**: Solid Green dot.
  - **Error/Failed**: Solid Red dot.
* **Dynamic UI Adaptability**: If Cursor or Antigravity monitoring is disabled in settings, their respective tabs and menu items (status lines and separators) are automatically hidden. Codex and Claude usage tabs remain available.


## Privacy & Local-First Philosophy

This project is built with a strict **local-first and privacy-centric** design:

* **Zero Data Collection**: We do not collect, store, or transmit any of your personal data, code, activity logs, or configurations to any telemetry or third-party analytics services.
* **Completely Local Operation**: Status monitoring, activity log analysis, and state updates run entirely on your local machine.
* **Direct Provider APIs**: Usage requests go directly to the official ChatGPT, Cursor, or Anthropic endpoints. Antigravity quota requests use its local CLI. Credentials are sent only to the provider they authenticate with; no intermediary proxy or telemetry service receives them.

## Installation via Homebrew

You can install the macOS companion app directly using Homebrew Cask:

```bash
# One-liner install
brew install --cask choihunchul/tap/codex-menu-bar

# Or tap first, then install
brew tap choihunchul/tap
brew install --cask codex-menu-bar
```

## Build The Menu Bar App

```bash
swift build -c release
.build/release/CodexMenuBar
```

The app runs as a menu bar accessory without a Dock icon.

Only one instance runs at a time. If `CodexMenuBar` is launched again while another copy is already running, the new copy asks the old process to quit and then takes over.

## One-Step Setup And Verification

From the project root:

```bash
node scripts/codex-menu-bar-setup.mjs
```

This builds the release app if needed, opens the menu bar app, creates the local status file if missing, and verifies the local snapshot command.

To inspect the current local status snapshot:

```bash
node scripts/codex-status-cli.mjs snapshot --json
```

## Update Status Manually

```bash
node scripts/codex-status-cli.mjs running "Working on the plugin"
node scripts/codex-status-cli.mjs waiting "Waiting for approval"
node scripts/codex-status-cli.mjs idle "Ready"
```

## Auto Watch Settings

Auto watch is enabled by default.

Open the menu bar item and choose `Settings...` to change:

- Auto watch Codex activity
- Auto watch Antigravity activity
- Auto watch Cursor activity
- Active window seconds
- Poll interval seconds
- Weekly limit
- 5-hour limit

Settings are saved to `~/.codex-menu-bar/settings.json` and apply immediately.
The weekly and 5-hour limit fields are shown below the status separator in the menu.
The two thin bars under the menu bar icon show Claude subscription usage (lower: 5-hour, upper: weekly). When Claude quota data is unavailable, they fall back to Codex limits.
When live usage reports available reset credits, the menu also shows `Reset credits: N`. The row is hidden when the count is zero or unavailable.
The AGY tab reads Gemini and Claude/GPT weekly and five-hour quotas, including reset times, using the signed-in `agy` CLI's `/usage` command. Install Antigravity CLI and sign in once to enable these readings.
The Cursor tab separates included usage, bonus usage, and on-demand spend, and shows the billing cycle reset time. It can read usage even when the editor is closed.
The Claude tab reads subscription usage (five-hour, weekly, and available model-specific windows), with reset times and days remaining. It reads `~/.claude/.credentials.json` or the `Claude Code-credentials` Keychain item; `CLAUDE_CONFIG_DIR` selects a credentials-file profile. If the default credentials are empty or expired, it can use the sole registered Orca Claude account via the account-specific `Orca Claude Code Managed Credentials` Keychain item. With multiple Orca accounts, `CODEX_MENU_BAR_CLAUDE_ACCOUNT_ID` explicitly selects an account; the app never guesses between them. An explicit `CLAUDE_CONFIG_DIR` does not fall back to Orca. If Keychain access is needed, click **Refresh** in the Claude tab to allow it. Background refreshes check Keychain unlock status, trusted applications, and partition restrictions before using the same Apple-signed `/usr/bin/security` reader as Claude Code. If permission is missing, polling skips the read instead of starting a credential prompt. Credentials-file Claude Code logins with a refresh token renew automatically within one minute of expiry or after a usage request returns HTTP 401. Renewed tokens are saved back to that file. Shared Keychain token renewal is disabled: writes from an ad-hoc-signed app can change the item’s partition ACL and disrupt Claude Code authentication. Claude Code must renew Keychain logins itself. A stale credentials file no longer hides a newer Keychain login. Renewal follows the existing five-minute awake-only polling schedule and never prompts in the background. Revoked refresh tokens still require signing in again. Orca-managed logins remain renewed by Orca. Extra usage, when enabled, is shown separately.
Claude API spend (month to date, today, and the top model) appears in the Claude tab when an Anthropic Admin API key (`sk-ant-admin...`) is set in Settings or via `ANTHROPIC_ADMIN_KEY`. The key is stored in `~/.codex-menu-bar/anthropic-admin-key` with owner-only permissions. Spend comes from the Usage and Cost Analytics API (`/v1/organizations/analytics/cost`), refreshes every 30 minutes, and lags actual usage by up to 24 hours. It is separate from Claude Code subscription quotas.
Claude token history is read locally from Claude Code project JSONL files, including Orca profile project logs and subagents. The graph covers the last five hours in ten-minute buckets, Today follows the local calendar day, and This week starts on Monday. Totals include input, output, cache creation, and cache reads across local accounts on this Mac; they are separate from account-wide subscription quota percentages. Streaming snapshots, copied sessions, and shared project-directory symlinks are deduplicated. Local totals refresh every 20 seconds using incremental reads, and pause during sleep. Web usage and other devices are outside these local totals.
Cursor, Antigravity, and Claude quotas refresh every five minutes while the Mac is awake. On system sleep, their running requests are cancelled and polling pauses; it resumes after wake. The app does not request a sleep-prevention assertion or schedule a system wake. Temporary failures retain the last reading with a `cached` label. Claude authentication failures clear the prior reading.
When available, the app automatically reads live Codex usage and colors the menu bar title: `C` reflects the 5-hour limit and `X` reflects the weekly limit.
Green means plenty remains, orange means getting low, and red means close to exhausted.
If live usage is unavailable, it falls back to the newest local `codex.rate_limits` event in `~/.codex/logs_2.sqlite`.

Environment variables can still set the defaults when no settings file exists:

```bash
CODEX_MENU_BAR_ACTIVE_WINDOW_SECONDS=10 .build/release/CodexMenuBar
CODEX_MENU_BAR_AUTO_WATCH=0 .build/release/CodexMenuBar
CODEX_MENU_BAR_AGY_WATCH=0 .build/release/CodexMenuBar
CODEX_MENU_BAR_CURSOR_WATCH=0 .build/release/CodexMenuBar
CODEX_MENU_BAR_POLL_INTERVAL_SECONDS=1.5 .build/release/CodexMenuBar
CODEX_MENU_BAR_WEEKLY_LIMIT="42% used, resets Mon" .build/release/CodexMenuBar
CODEX_MENU_BAR_FIVE_HOUR_LIMIT="12 left, resets 17:30" .build/release/CodexMenuBar
```

By default, the app checks these state files by modification time:

* **Codex**:
  - `~/.codex/state_5.sqlite-wal`
  - `~/.codex/state_5.sqlite`
  - `~/.codex/.codex-global-state.json`
* **Cursor**:
  - `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb-wal` (monitors general editor activity)
  - `~/Library/Application Support/Cursor/logs/` (recursively checks `anysphere.cursor-agent-exec` log files for active Cursor Agent/Composer execution)

The log database is intentionally not watched by default because it can be noisy while Codex keeps background connections alive.

## Automatic Updates

The macOS app features an automatic self-updater:
* **Background Check**: If enabled in settings (defaults to enabled), the app queries the GitHub Releases API (`https://api.github.com/repos/choihunchul/codex-menu-bar/releases/latest`) in the background every 12 hours.
* **Manual Check**: You can manually click "Check for Updates..." in the menu at any time.
* **Installation**: When a newer version is found, it prompts you to update, downloads the `.dmg` package, mounts it, overwrites the old app bundle, and automatically relaunches itself.
* **Configuration**: You can toggle this behavior via `Settings...` -> `Auto check for updates`.

## Plugin Files

- `.codex-plugin/plugin.json` registers the plugin.
- `.mcp.json` registers the `codex-menu-bar` MCP server.
- `scripts/codex-status-mcp.mjs` provides `codex_menu_bar_set_status` and `codex_menu_bar_get_status`.
- `Sources/CodexMenuBar/main.swift` contains the macOS menu bar app.

## Current Limitation

Codex does not currently expose a stable public lifecycle event stream to local plugins. This project combines an explicit status bridge with a lightweight local activity watcher.

## CI/CD & Auto-Deployment to Homebrew Tap

This repository has GitHub Actions workflows configured to automate building and publishing:

1. **Tag Push (`v*`) / Manual Release**:
   - Compiles the macOS companion app, builds the `.dmg` package, and uploads it to GitHub Releases.
2. **Cask Publishing**:
   - On successful completion of the release workflow, the Cask publisher automatically downloads the DMG, calculates the sha256, updates the Cask file in the personal tap repository (`choihunchul/homebrew-tap`), and pushes the changes.
