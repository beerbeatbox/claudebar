# Codex Usage Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show Codex rate-limit usage next to Claude's in ClaudeBar's menu bar (two-row glyph) and popover (one card per provider).

**Architecture:** Shared models gain a `UsageProvider`; a new `CodexUsageSource` talks JSON-RPC to a short-lived `codex app-server`; `UsageController` and `SignInController` become Riverpod families keyed by provider, with the old provider names kept as Claude aliases.

**Tech Stack:** Flutter 3.44 (FVM), Riverpod 3.2, tray_manager, shared_preferences.

**Spec:** `docs/superpowers/specs/2026-12-16-codex-usage-design.md`

## Global Constraints

- Run everything through FVM: `fvm flutter test`, `fvm flutter analyze`.
- Never read or write Codex/Claude credentials; only spawn their CLIs.
- Every spawned child uses `childEnvironment()` (no `__CFBundleIdentifier`) and `includeParentEnvironment: false`.
- Under `FLUTTER_TEST` with no injected runner, sources must not spawn anything (Codex returns `cliMissing`).
- Codex teal: dark `#4FC7B0`, light `#0F7A66`. Thresholds stay 75 (amber) / 90 (red).
- Dual glyph: 22 pt tall, rows centred at y 5.5 / 16.5, logo 9 pt, bar 30 × 4 pt, label 9 pt w500 tabular figures.
- Codex first probe is deferred 15 s; probe timeout 20 s.
- Existing public names `usageControllerProvider`, `signInControllerProvider`, `cliUsageSourceProvider` keep working (Claude).

## Review Focus

- Codex reply with the weekly window in `primary` and `secondary: null` → shown as Weekly, not Session (Task 2 test `weekly-only reply`).
- Codex installed but signed out → no Codex row in the menu bar, slim sign-in card in the popover (Task 4 `codexVisible false when signed out`, Task 5 widget test).
- `app-server` that never answers → killed at the timeout, `parseFailed`, no lingering process (Task 2 `timeout` test via runner returning null).
- Notifications and other ids arriving before the answers → still parsed (Task 2 `interleaved notifications` test).
- "Show Codex" switched off → Codex controller stops probing and the menu bar returns to the single glyph (Task 3 `showCodex off` test).

---

### Task 1: Provider-aware models

**Files:**
- Create: `lib/models/usage_provider.dart`
- Modify: `lib/models/usage_window.dart`, `lib/models/usage_snapshot.dart`, `lib/models/usage_error.dart`, `lib/data/cli_usage_source.dart` (parser sets `length`)
- Test: `test/usage_models_test.dart`; update `.session.`/`.weekly.` → `!.` in existing tests

**Interfaces — Produces:**
- `enum UsageProvider { claude, codex }` with `String get displayName` ("Claude" / "Codex"), `String get cliName` ("Claude Code" / "Codex").
- `UsageWindow({required double percent, DateTime? resetsAt, required String label, Duration? length})`.
- `UsageSnapshot({UsageProvider provider = claude, UsageWindow? session, UsageWindow? weekly, List<UsageWindow> models = const [], required String plan, required DateTime fetchedAt, bool stale = false})`; `UsageWindow? windowFor(bool weeklyPreferred)` → preferred, else the other.
- `UsageError(kind, message, {UsageProvider provider = claude})`; `title`/`staleReason` use `provider.cliName`; new constants `UsageError.codexCliMissing`, `codexNoCredentials`, `codexNetwork`, `codexParseFailed`.

- [ ] Test: `windowFor(true)` returns weekly; with weekly null returns session; `UsageError.codexNoCredentials.title == 'Codex is signed out'`, `.needsSignIn` true; `UsageError.codexParseFailed.title == 'Update ClaudeBar?'`; Claude parser windows carry `length` 5 h / 7 d.
- [ ] Run, see it fail; implement; run full suite green; commit `feat(models): provider-aware usage models`.

### Task 2: CodexUsageSource

**Files:**
- Create: `lib/data/usage_source.dart` (interface + `UsageResult = CliUsageResult` re-export), `lib/data/codex_usage_source.dart`
- Modify: `lib/data/cli_usage_source.dart` (`implements UsageSource`)
- Test: `test/codex_usage_source_test.dart`

**Interfaces — Produces:**
- `abstract interface class UsageSource { Future<CliUsageResult> fetch(); Future<SignInResult> signIn(); Future<SignInResult> signInInTerminal(); void cancelSignIn(); }`
- `typedef CodexRpc = Future<List<Map<String, dynamic>>?> Function(List<Map<String, dynamic>> requests);` — sends requests, returns every decoded line (null = couldn't run / timed out).
- `CodexUsageSource({DateTime Function()? now})`, `CodexUsageSource.withRpc(CodexRpc rpc, {now})`.
- `static UsageSnapshot? parseRateLimits(Map<String, dynamic> rateLimitsResult, {required String plan, required DateTime now})`.
- `static String planLabel(String? planType)`: `prolite`→`Pro Lite`, `plus`→`Plus`, `pro`→`Pro`, null→`Codex`, else title-case.
- `static Duration`→label: 300 min `Session · 5h`, 10080 `Weekly · 7d`, else `${h}h window` / `${d}d window`.

- [ ] Tests (canned replies copied from the spec's verified shape):
  - `weekly-only reply`: primary 10080 / 11 % / resetsAt 1797913455 → `weekly.percent 11`, `weekly.resetsAt == DateTime.fromMillisecondsSinceEpoch(1797913455000)`, `weekly.length == 7 days`, `session == null`, provider codex.
  - `5h + weekly`: primary 300 / 3 %, secondary 10080 / 0 % → session 3, weekly 0.
  - `slot order swapped`: primary 10080, secondary 300 → still session/weekly by duration.
  - extra limit id `gpt-5-codex-mini` with `limitName: "Mini"` → one model row labelled `Mini · weekly`.
  - `planLabel('prolite') == 'Pro Lite'`.
  - `fetch` via `withRpc`: interleaved notifications + replies by id → ok snapshot, plan `Pro Lite`.
  - `account: null` → `codexNoCredentials`; JSON-RPC `error` on id 2 → `codexParseFailed`; rpc returns null → `codexParseFailed` (or `codexNetwork` when the lookup fails — injectable `hostResolves` seam returning false).
  - no runner under FLUTTER_TEST → `codexCliMissing`.
- [ ] Implement: binary lookup per spec (re-walk candidate files when previously missing; login shell once per run); `_rpc` spawns `app-server`, writes requests as lines, reads stdout lines until ids 2 and 3 answered or 20 s, then kills (SIGTERM then SIGKILL). `signIn` = `codex login` headless; `signInInTerminal` = `.command` script like Claude's with Codex wording.
- [ ] Suite green; commit `feat(data): read Codex usage from codex app-server`.

### Task 3: Controller and sign-in families, settings

**Files:**
- Modify: `lib/state/usage_controller.dart`, `lib/state/sign_in_controller.dart`, `lib/settings/prefs.dart`, `lib/main.dart` (eager-read Codex controller; cancel Codex sign-in on quit)
- Test: `test/usage_controller_family_test.dart`

**Interfaces — Produces:**
- `final usageSourceProvider = Provider.family<UsageSource, UsageProvider>` (claude → `cliUsageSourceProvider`, codex → `codexUsageSourceProvider`).
- `final usageControllerFamily = NotifierProvider.family<UsageController, UsageState, UsageProvider>(UsageController.new)`; `usageControllerProvider = usageControllerFamily(UsageProvider.claude)`.
- `UsageController(this.provider)`; Codex waits `codexFirstProbeDelay = Duration(seconds: 15)` before the first probe; returns `const UsageState()` and never probes when `!settings.showCodex`.
- `final codexVisibleProvider = Provider<bool>` — `showCodex && codex snapshot != null`.
- `final signInControllerFamily` / `signInControllerProvider` alias likewise.
- `Settings.codexMetric` (`MenuBarMetric`, default session, key `codexMenuBarMetric`), `Settings.showCodex` (default true, key `showCodex`); `setCodexMetric`, `setShowCodex`.

- [ ] Tests: Codex source failing leaves Claude state ok; Codex not probed before 15 s (fake async) and probed after; `showCodex` false → zero Codex fetches and `codexVisibleProvider` false; `codexVisible` false when Codex returns `codexNoCredentials`; settings persist both new keys.
- [ ] Implement; suite green (existing controller/sign-in tests unchanged); commit `feat(state): per-provider usage controllers`.

### Task 4: Dual menu-bar glyph and tray

**Files:**
- Modify: `lib/app/tray_glyph.dart` (add `renderDualGlyph`, provider logos, `trayRowColor`), `lib/app/tray_text.dart`, `lib/app/tray_controller.dart`, `lib/ui/tokens.dart` (`codex` color, `providerColor`, `levelColor(percent, t, {Color? base})`)
- Test: `test/tray_glyph_test.dart`, `test/tray_text_test.dart`

**Interfaces — Produces:**
- `class DualRow { percent, Color color, double? elapsed, String label, UsageProvider provider }`.
- `Future<CompactGlyph> renderDualGlyph({required DualRow top, required DualRow bottom, required Color track, required Color textColor, double scale = 3})` — height 22, width = 12 + 30 + 4 + max label width (min 72).
- `String rowLabel({required UsageState state, required bool weekly, bool signingIn = false})` — countdown / Ready / Sign in.
- `String dualToolTip({required UsageState claude, required UsageState codex, required bool claudeWeekly, required bool codexWeekly})` — two lines joined by `\n`.

- [ ] Tests: dual glyph height 22 pt and PNG size = width×3 by 66; top-row bar pixel at fill area has Claude color, bottom-row has teal; tick pixel = text color; `levelColor(80, t, base: t.codex) == t.amber`; tooltip has `Codex` line.
- [ ] Implement; tray uses dual glyph when `codexVisibleProvider`, adds Codex menu lines + `sign-in-codex` item, listens to Codex controller and sign-in; suite green; commit `feat(tray): two-row menu bar for Claude and Codex`.

### Task 5: Popover redesign and settings panel

**Files:**
- Create: `lib/ui/provider_card.dart`, `lib/ui/provider_logo.dart`
- Modify: `lib/ui/popover_panel.dart`, `lib/ui/meter_row.dart` (bars take `elapsed`), `lib/ui/plan_badge.dart` (`color`), `lib/ui/settings_panel.dart`
- Test: `test/popover_codex_test.dart`; existing popover tests stay green

**Interfaces — Produces:**
- `ProviderCard({required UsageProvider provider})` — ConsumerWidget reading that provider's usage/sign-in state and metric.
- `ProviderLogo({required UsageProvider provider, double size, Color color})` — shares the path code with the glyph.

- [ ] Tests: Claude only → no `Codex` text; Codex ok → `Codex` card with `PRO LITE` and `11%`; Codex signed out → `Codex is signed out` + `Sign in…` in the Codex card; 80 % hero → `Near limit`; existing `SESSION · 5H`/`35%` assertions still pass.
- [ ] Implement cards per spec; Settings shows Claude/Codex metric rows and Show Codex switch only when Codex binary found (`codexInstalledProvider` = Codex error kind ≠ cliMissing); suite green; commit `feat(ui): one card per provider in the popover`.

### Task 6: Fake data, docs, real-app check

**Files:**
- Modify: `lib/state/usage_controller.dart` (`kFakeUsage` Codex snapshot), `README.md`

- [ ] `fvm flutter analyze` clean; `fvm flutter test` green.
- [ ] Render the dual glyph at 1× and 3× via a test-only golden dump; build/run the app with fake usage, screenshot menu bar + popover; look at them.
- [ ] README: Codex section (where the binary is found, what is spawned, nothing credential-related); commit `docs: Codex support`.
