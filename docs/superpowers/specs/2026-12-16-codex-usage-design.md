# Codex usage alongside Claude — design

Date: 2026-12-16 · Status: approved in chat (Beer), implementing

## Goal

ClaudeBar shows ChatGPT Codex rate-limit usage next to Claude's, in the menu
bar and the popover, without touching either tool's credentials. People who
don't use Codex see no change in the menu bar.

## Decisions (from the brainstorm)

| Topic | Decision |
|---|---|
| Menu bar | Both at once: a two-row glyph — Claude row over Codex row, each `logo · usage bar with time tick · countdown` (mockup "variant 2"). Replaces both the ring and the compact glyph whenever Codex has a reading. |
| When it appears | Automatic: the dual glyph appears when a Codex binary is found and has a reading. Settings → "Show Codex" turns it off (and stops probing). |
| Window per row | Separate setting per provider (Session / Weekly). Codex falls back to whatever window it has. |
| Popover | Redesigned: one card per provider, stacked (Claude, then Codex). One hero number per card. |
| Provider colors | Claude = existing clay accent. Codex = teal (dark `#4FC7B0`, light `#0F7A66`). Usage ≥75% amber, ≥90% red override the provider color. |
| Data source | `codex app-server` JSON-RPC, spawned per refresh and killed right after. No fallback to session logs. |
| Architecture | Provider abstraction: shared models, `UsageSource` per provider, `UsageController` as a Riverpod family keyed by provider. |
| Platform | Stay on Flutter (measured footprint 71 MB; the transient CLI probes dominate memory, not the UI toolkit). |

## Verified Codex API (live, codex-cli 0.178.0-alpha.5)

Binary: not on PATH here; bundled at
`/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex`.

`codex app-server` speaks newline-delimited JSON-RPC on stdio:

```
→ {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"claudebar","version":"…"}}}
→ {"jsonrpc":"2.0","method":"initialized"}
→ {"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}
→ {"jsonrpc":"2.0","id":3,"method":"account/read","params":{}}
```

Replies arrive interleaved with notifications (`remoteControl/status/changed`,
`skills/changed`, `account/updated`) — match on `id`.

`account/rateLimits/read` result:

```jsonc
{ "rateLimits": {
    "limitId": "codex", "limitName": null,
    "primary":   { "usedPercent": 11, "windowDurationMins": 10080, "resetsAt": 1797913455 },
    "secondary": null,
    "planType": "prolite", … },
  "rateLimitsByLimitId": { "codex": { …same… } }, … }
```

- `usedPercent` is 0–100. `resetsAt` is epoch **seconds**.
- Window slots are not stable: today `primary` is the 7-day window and
  `secondary` is null; a session log from a month earlier had `primary` = 300
  min and `secondary` = 10080 min. **Classify by `windowDurationMins`, never by
  slot.**

`account/read` result: `{"account": {"type":"chatgpt","planType":"prolite",…}}`;
`account` is null when signed out.

## Models (`lib/models/`)

- `enum UsageProvider { claude, codex }` with display name and sign-in label.
- `UsageWindow` gains `Duration? length` (reset-to-reset span, for the time
  tick). Claude's parser sets 5 h / 7 d; Codex sets `windowDurationMins`.
- `UsageSnapshot` gains `provider` (default claude). `session` and `weekly`
  become nullable — Codex may have only one. `windowFor(metric)` returns the
  chosen window, falling back to the other.
- `UsageError` gains `provider` (default claude); `title` / `staleReason`
  name the right tool. New Codex constants carry Codex wording.

## Data (`lib/data/`)

- `UsageSource` interface: `fetch()`, `signIn()`, `signInInTerminal()`,
  `cancelSignIn()`. `CliUsageSource` implements it unchanged.
- `CodexUsageSource` (new):
  - Binary lookup: `~/.local/bin`, Homebrew, `/usr/local/bin`,
    `/Applications/ChatGPT.app/…/codex-cli/bin/codex`,
    `/Applications/Codex.app/…/codex-cli/bin/codex`, then a login shell
    `command -v codex` (once per run). A miss is re-checked on later fetches
    (file checks only), so installing ChatGPT later is picked up.
  - Probe: spawn `app-server` with the sanitised child environment (no
    `__CFBundleIdentifier`, same as the Claude probe), fixed cwd, 20 s timeout,
    then kill. A `CodexRpc` runner seam lets tests feed canned replies.
  - Mapping (pure, unit-tested): every rate-limit slot across
    `rateLimitsByLimitId` → window by duration (300 → "Session · 5h",
    10080 → "Weekly · 7d", else "Nh window"/"Nd window"). The `codex` limit's
    windows become session/weekly; other limit ids become model rows named by
    `limitName` (or the id). Plan: `prolite` → "Pro Lite", `plus` → "Plus",
    else title-cased.
  - Failures: no binary → `cliMissing` (UI hides Codex); `account` null or an
    auth error → `noCredentials`; spawn ok but no reply and the host doesn't
    resolve → `network`; JSON-RPC error / missing fields → `parseFailed`.
  - Sign-in: `codex login` headless (browser), or in Terminal via a
    `.command` script, same mechanics as Claude's.

## State (`lib/state/`)

- `usageControllerFamily` = `NotifierProvider.family` keyed by
  `UsageProvider`; `usageControllerProvider` stays as the Claude alias, so
  existing callers and tests keep working.
- Each instance owns its timers, cooldown, backoff, watchdog and stale logic.
  The 45 s `noData` fast retry stays Claude-only behaviour (it's tied to
  Claude Code's fetch gate) — for Codex `noData` never occurs.
- Codex's first probe starts 15 s after launch so two CLIs never spawn in the
  same instant. When "Show Codex" is off the Codex controller holds an empty
  state and never probes.
- `usageSourceProvider(provider)`: Claude → `cliUsageSourceProvider` (so test
  overrides flow through), Codex → `codexUsageSourceProvider`.
- `codexVisibleProvider`: Codex is on in settings and its controller has a
  snapshot. Drives the dual glyph.
- `signInControllerFamily` keyed by provider, `signInControllerProvider` alias
  for Claude.

## Settings (`lib/settings/prefs.dart`, `lib/ui/settings_panel.dart`)

- `codexMetric` (`MenuBarMetric`, default session) and `showCodex` (default
  true), persisted.
- Panel: "Menu-bar shows" becomes two labelled segmented rows, Claude and
  Codex; the Codex row and "Show Codex" switch appear only when a Codex binary
  was found.

## Menu bar (`lib/app/`)

- `renderDualGlyph` (new, in `tray_glyph.dart`): 22 pt tall, two rows centred
  at y = 5.5 and 16.5. Per row: 9 pt monochrome logo drawn as a path, a
  30 × 4 pt bar (fill = level color on the provider base; stale = text3), the
  same cleared-gap time tick as the compact glyph, and a 9 pt w500
  tabular-figure label right-aligned. A pending update tints both tracks blue.
- Claude row label: countdown, "Ready", or "Sign in" / "Signing in…".
- Tooltip: one line per provider. Context menu: Codex lines under Claude's,
  plus "Sign in to Codex…" when Codex is signed out.

## Popover (`lib/ui/`)

- Header: "ClaudeBar". Below it one `ProviderCard` per visible provider.
- Card: provider tint background (8 % dark / 7 % light over the card) and
  0.5 pt border in the provider color; header row = logo + name + plan badge
  in the provider color.
- Hero: the window chosen for that provider's menu-bar row — 30 pt % in the
  level color, label + reset text right-aligned, 6 pt bar with time tick.
  ≥75 % adds "Near limit" / ≥90 % "At limit soon" text (not color alone).
- Rows: the other window and per-model windows as 4 pt bars with ticks.
- Per-card status: loading, offline/stale row, sign-in block, error body.
- A signed-out Codex shows a slim card with its sign-in block; a missing Codex
  shows nothing.

## Testing

- `codex_usage_source_test.dart`: mapping from the verified live reply
  (weekly only), a 5 h + weekly reply, an extra limit id, signed out,
  JSON-RPC error, malformed JSON, interleaved notifications, timeout.
- Controller: Codex failure leaves Claude untouched; `showCodex` off → no
  probe; first Codex probe deferred.
- Glyph: dual glyph size and pixel checks in the style of
  `tray_glyph_test.dart`; tray text for the dual tooltip.
- Widget: popover with one card, with two cards, Codex signed-out card.
- Existing suites stay green.
- Manual: run the app with `kFakeUsage` and capture menu bar + popover.

## Out of scope

- Rewriting in Swift.
- Reading `~/.codex/sessions` logs.
- Codex credits / spend controls display.
