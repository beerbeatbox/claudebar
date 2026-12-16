# ClaudeBar

A lightweight **macOS menu-bar app** (built in Flutter) that shows your Claude
usage as a live percentage, with a clean popover for the full breakdown —
session (5h) + weekly (7d) windows, per-model weekly, plan badge, reset
countdowns, and manual/auto refresh.

It asks your installed **Claude Code CLI** for the numbers (`claude -p
"/usage"` — handled locally by the CLI, free, no model call). ClaudeBar never
touches your credentials, the Keychain, or the network itself — Claude Code
answers with its own token, in its own process.

Use **Codex** too? ClaudeBar shows its usage alongside Claude's — see
[Codex usage](#codex-usage).

---

## Requirements & toolchain

- macOS 14+ (Apple Silicon or Intel)
- **FVM** pinned to Flutter **3.41.6** (`.fvmrc`) — same as the sibling
  projects. Run `fvm install` if the SDK isn't cached yet.
- The **Claude Code CLI** installed and signed in on the same machine —
  ClaudeBar gets all usage data by asking it directly.

## Run & build (RPS scripts)

This project uses [`rps`](https://pub.dev/packages/rps) for task scripts (see
`scripts:` in `pubspec.yaml`):

```bash
rps pub get      # fvm flutter pub get
rps run          # fvm flutter run -d macos
rps analyze      # fvm flutter analyze
rps build        # fvm flutter build macos --release
rps dist         # rps build + package a drag-to-/Applications DMG
rps clean        # fvm flutter clean && pub get
```

Or directly: `fvm flutter run -d macos`.

### DMG installer

`rps dist` builds the release app and packages it as
`build/dist/ClaudeBar-<version>.dmg` — the classic installer window where you
drag the app icon onto the `/Applications` folder. For the styled window
(icon positions, drop link) install [`create-dmg`](https://github.com/create-dmg/create-dmg)
first:

```bash
brew install create-dmg
```

Without it the script falls back to plain `hdiutil`: the DMG still contains
the app plus an `/Applications` symlink, just with Finder's default layout.

### No Keychain access

ClaudeBar does not read the macOS Keychain at all — usage comes from the
`claude` CLI, which reads its own credentials inside its own process. There
is no fallback path on purpose: a silent fallback would mask a CLI format
change (and quietly bring back the Keychain password prompts this design
eliminates). If a probe fails, the app says exactly why instead: Claude Code
not installed, signed out, offline (keeps showing the last reading), or
"/usage" output changed shape (check for a ClaudeBar update).

### Signed out? One click back

The `claude` CLI signs in separately from Claude Desktop, so its login can
expire while the desktop app looks perfectly fine. ClaudeBar treats that as
the one failure you can fix on the spot: the menu bar switches to **Sign in**
(instead of a grey, still-ticking old reading), and the popover and the
right-click menu offer **Sign in…**. That runs `claude auth login` in the
background; the CLI opens your browser, you approve, and ClaudeBar refreshes
the moment the CLI reports success. **Use Terminal** runs the same sign-in in
a Terminal window instead, for when the browser hand-off can't complete (for
example, if the page asks you to paste a code). Either way the new token goes
into Claude Code's own Keychain item, written by the CLI; ClaudeBar never
reads or writes it.

### Codex usage

If the Codex CLI is on this Mac, ClaudeBar shows Codex's usage under Claude's:
the menu bar becomes two rows (logo · usage bar with time tick · countdown,
Claude on top, Codex in teal below) and the popover gets a Codex card. With no
Codex CLI, or a ChatGPT app whose Codex was never signed in, nothing changes —
no row, no card, no sign-in prompt. On a Mac with Codex but no Claude Code,
ClaudeBar shows Codex alone (a teal gauge, the Codex card) instead of asking
you to install Claude Code.

The time tick on each bar marks how much of the window has gone, and its
color says how you're pacing: the text color while usage trails it, amber
within 10 points of it, red once usage has caught up with it (at this rate
you'd hit the limit before the reset). It stays plain under 10% used. The
row logos are the real Claude and ChatGPT marks in the menu bar's text color;
Settings → **Show logos** hides them for a narrower glyph.

- **Where it looks:** `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`,
  the CLI bundled inside `ChatGPT.app` / `Codex.app`
  (`Contents/Resources/codex-cli/bin/codex`), and once per run your login
  shell's `command -v codex`. Re-checked on every probe, so installing Codex
  later is picked up without a restart.
- **What it runs:** `codex app-server`, a local JSON-RPC process, asked for
  `account/rateLimits/read` and `account/read`, then stopped (20 s timeout,
  SIGTERM then SIGKILL). Codex answers with its own login, in its own
  process; ClaudeBar never reads or writes Codex's credentials. Its first
  probe waits 15 s after launch so the two CLIs never start together.
- **Windows:** Codex reports windows by length, not by name, so a 5 h window
  is "Session" and a 7 d one "Weekly" — some plans have only the weekly one,
  and the Session choice then falls back to it.
- **Settings:** a Session/Weekly choice per provider, and **Show Codex** to
  hide it and stop probing entirely. Codex shows up once it has a reading,
  so sign in with Codex itself (`codex login`); ClaudeBar picks it up on its
  next probe.

---

## Architecture

```
lib/
├── main.dart                  # bootstrap: window_manager, tray, providers
├── app/
│   ├── popover_window.dart     # frameless popover: position under icon, hide on blur
│   ├── tray_controller.dart    # status-item title (%) + context menu
│   └── measure_size.dart       # size the window to its content
├── data/
│   ├── usage_source.dart       # the interface both CLIs implement
│   ├── cli_usage_source.dart   # spawn `claude -p "/usage"` → UsageSnapshot, classify failures; `claude auth login`
│   └── codex_usage_source.dart # `codex app-server` rate limits → UsageSnapshot; `codex login`
├── models/                     # usage_provider, usage_window, usage_snapshot, usage_error
├── state/
│   ├── usage_controller.dart   # Riverpod Notifier family (one per provider): refresh timer + snapshot/error
│   └── sign_in_controller.dart # "Sign in…" for a signed-out CLI → refresh on success (per provider)
├── settings/
│   └── prefs.dart              # interval, menu-bar metric per provider, Show Codex, launch-at-login
└── ui/                         # tokens, popover_panel, provider_card, provider_logo, status_widgets, plan_badge, settings_panel
```

State management is **Riverpod** (house style). Each provider has its own
`UsageController` (`usageControllerFamily`), which owns its refresh timer and
latest `UsageSnapshot`/error, so one CLI failing or backing off never holds up
the other; both the tray and the popover listen to them.

`macos/Runner/Info.plist` sets `LSUIElement = true` (no Dock icon). The
entitlements have **App Sandbox OFF** (`com.apple.security.network.client`
only) so the app can spawn the `claude` CLI and tidy up the session stubs its
probes leave under `~/.claude/projects` — hence it is distributed outside the
Mac App Store.

---

## Verified API shape (the spec's VERIFY step)

Confirmed live against this machine — the parser is built to match:

**Credentials** (`Claude Code-credentials`, nested under `claudeAiOauth`):
`accessToken`, `refreshToken`, `expiresAt` (epoch **ms, int**), `scopes`
(list — must include `user:profile`), `subscriptionType` (e.g. `"max"`),
`rateLimitTier`.

**`GET https://api.anthropic.com/api/oauth/usage`** (headers `Authorization:
Bearer …`, `anthropic-beta: oauth-2025-04-20`) returns:

```jsonc
{
  "five_hour":        { "utilization": 24.0, "resets_at": "2026-06-09T18:29:59.741707+00:00" },
  "seven_day":        { "utilization": 12.0, "resets_at": "2026-06-13T19:00:00+00:00" },
  "seven_day_opus":   null,                      // per-model windows may be null
  "seven_day_sonnet": { "utilization": 0.0, "resets_at": null },
  "extra_usage":      { "is_enabled": false, "monthly_limit": null }
  // (plus extra seven_day_* buckets we ignore)
}
```

Key facts baked into the parser:
- `utilization` is **already 0–100** (not a 0–1 fraction) — we do **not**
  rescale, so a genuine `0.5` stays `0.5%`.
- `resets_at` is **ISO8601 with offset**, or `null`.
- Per-model windows can be `null`; those rows are simply hidden.

---

## Build status

- ✅ **Phase 0** — agent app, no Dock icon, static tray, clean quit.
- ✅ **Phase 1** — Keychain bridge + credentials reader + usage fetch/parse;
  live session/weekly % in the menu bar and context menu; all error states.
- ✅ **Phase 2** — styled frameless popover (meters, per-model rows, plan
  badge, reset countdowns, threshold colors), auto/manual refresh, settings
  (menu-bar metric, interval, launch-at-login), persisted across launches.
- ⬜ **Phase 3** (optional) — local JSONL token analytics, near-limit
  notifications, `$` cost via a maintained pricing map, notarized DMG.

## Tests

`fvm flutter test` covers credential parsing, the verified usage-payload
mapping (0–100 scale, ISO resets, null windows), the 401→expired mapping, and
reset-countdown formatting.

---

Personal tool. Credentials are read-only; nothing is transmitted anywhere
except the authenticated GET to `api.anthropic.com`.
