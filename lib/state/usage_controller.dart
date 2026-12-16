import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/diag.dart';
import '../data/cli_usage_source.dart';
import '../data/codex_usage_source.dart';
import '../data/usage_source.dart';
import '../models/usage_error.dart';
import '../models/usage_provider.dart';
import '../models/usage_snapshot.dart';
import '../models/usage_window.dart';
import '../settings/prefs.dart';

/// Serves canned usage data instead of spawning the real `claude` CLI. Off
/// by default; pass `--dart-define=CLAUDEBAR_FAKE_USAGE=true` for UI work on
/// machines without Claude Code, or to exercise every popover row.
const bool kFakeUsage = bool.fromEnvironment('CLAUDEBAR_FAKE_USAGE');

/// The single source of truth for usage data, listened to by both the tray
/// controller and the popover UI (spec §4).
class UsageState {
  final UsageSnapshot? snapshot;
  final UsageError? error;
  final bool loading;

  /// Until this instant, refresh requests are ignored and the Refresh button
  /// is disabled — either the post-refresh cooldown or a 429 backoff window.
  final DateTime? lockedUntil;

  /// The CLI answered at some point this run (anything but "not found") —
  /// it is installed. Sticks through loading, cleared errors and a Show Codex
  /// off/on, so what hangs off it (Codex's card and Settings section) never
  /// blinks out while the CLI is re-read.
  final bool cliFound;

  const UsageState({
    this.snapshot,
    this.error,
    this.loading = false,
    this.lockedUntil,
    this.cliFound = false,
  });

  const UsageState.loading()
    : snapshot = null,
      error = null,
      loading = true,
      lockedUntil = null,
      cliFound = false;

  bool get locked =>
      lockedUntil != null && DateTime.now().isBefore(lockedUntil!);

  /// Claude Code is signed out (or its login expired) — see
  /// [UsageError.needsSignIn].
  bool get needsSignIn => error?.needsSignIn ?? false;

  UsageState copyWith({
    UsageSnapshot? snapshot,
    UsageError? error,
    bool? loading,
    DateTime? lockedUntil,
    bool clearError = false,
    bool clearLock = false,
  }) {
    return UsageState(
      snapshot: snapshot ?? this.snapshot,
      error: clearError ? null : (error ?? this.error),
      loading: loading ?? this.loading,
      lockedUntil: clearLock ? null : (lockedUntil ?? this.lockedUntil),
      cliFound: cliFound,
    );
  }
}

final cliUsageSourceProvider = Provider<CliUsageSource>(
  (ref) => CliUsageSource(),
);

/// The Codex CLI source. Typed as the interface so tests can stand in a fake.
final codexUsageSourceProvider = Provider<UsageSource>(
  (ref) => CodexUsageSource(),
);

/// The source behind each provider's controller. Claude goes through
/// [cliUsageSourceProvider] so overriding that one still reaches everything.
final usageSourceProvider = Provider.family<UsageSource, UsageProvider>(
  (ref, provider) => switch (provider) {
    UsageProvider.claude => ref.watch(cliUsageSourceProvider),
    UsageProvider.codex => ref.watch(codexUsageSourceProvider),
  },
);

class UsageController extends Notifier<UsageState> {
  UsageController(this.provider);

  /// Whose usage this controller reads. Each provider has its own controller,
  /// so one CLI failing — or backing off — never holds up the other.
  final UsageProvider provider;

  /// How long Codex's first probe waits after launch, so the two CLIs never
  /// spawn in the same instant (each briefly costs real memory).
  static const codexFirstProbeDelay = Duration(seconds: 15);

  /// Minimum gap between refreshes once one succeeds — usage data doesn't
  /// move faster than this, and the endpoint's quota has proven tight enough
  /// that even a single extra request minutes after the last one can 429.
  static const _cooldown = Duration(seconds: 60);

  /// The CLI gates its usage fetch to ~once every few minutes, keyed on the
  /// last *successful* fetch and account-wide (the user's own Claude Code
  /// sessions reset it too). A probe inside that window returns only the
  /// preamble (UsageErrorKind.noData) — cheaply, with no API call and without
  /// pushing the gate out. So on noData we retry on this short cadence to catch
  /// the gate the moment it opens, instead of waiting out the full refresh
  /// interval and staying stuck on the last reading.
  static const _retryDelay = Duration(seconds: 45);

  /// Backoff steps for a *failed* probe that isn't the gated noData case — a
  /// killed/non-zero CLI run (surfaced as parseFailed), a network blip, an
  /// unknown error. These used to get no retry at all: the display went stale
  /// and stayed stale until the next interval tick, or until the user hit
  /// Refresh by hand — which is exactly the reported symptom, since one
  /// transient probe failure was enough to strand the reading. Retry soon,
  /// then back off, so a genuinely broken setup isn't probed every 30s.
  static const _errorBackoff = [
    Duration(seconds: 30),
    Duration(seconds: 90),
    Duration(minutes: 3),
    Duration(minutes: 5),
  ];

  /// How often the watchdog checks whether a refresh is due. The refresh
  /// schedule is wall-clock based (last attempt + interval) rather than a
  /// Timer.periodic on the interval itself: a background LSUIElement app gets
  /// its timers coalesced and suspended by macOS (App Nap, sleep/wake), so a
  /// periodic timer can silently skip whole intervals. A short watchdog that
  /// compares timestamps fires as soon as the app runs again, however long it
  /// was frozen.
  static const _watchdogPeriod = Duration(seconds: 20);

  /// A refresh in flight longer than this is treated as dead, so a probe that
  /// somehow never completes can't wedge `_refreshing` true forever and block
  /// every later refresh. Generously above the source's own 20s-per-spawn
  /// timeout (a failing fetch spawns at most three).
  static const _refreshWatchdog = Duration(minutes: 2);

  /// Keep showing the last good reading as current until it's older than this
  /// (~2 fetch-gate cycles). Its "As of HH:MM" already carries the real age;
  /// only past here is a noData failure worth the "No fresh reading" banner.
  static const _staleAfter = Duration(minutes: 11);

  /// When the popover opens on a signed-out reading, re-check if the last
  /// attempt is at least this old — the user may have just signed in from
  /// their own terminal, and the error backoff can be minutes out.
  static const _signedOutRecheck = Duration(seconds: 10);

  Timer? _timer;
  Timer? _unlockTimer;
  Timer? _retryTimer;
  Timer? _firstProbe;

  /// False for Codex while Settings → Show Codex is off: no probes at all.
  bool _enabled = true;

  /// Whether a first probe has been scheduled since the controller was last
  /// enabled — so a settings change that re-runs build keeps the reading.
  bool _started = false;

  /// Mirrors [UsageState.cliFound] across the resets build does.
  bool _cliFound = false;
  bool _refreshing = false;

  /// When the in-flight refresh started (null when none is running).
  DateTime? _startedAt;

  /// When the last refresh attempt began — the anchor for "is a refresh due?".
  DateTime? _lastAttempt;

  /// Consecutive failed probes, indexing into [_errorBackoff].
  int _failures = 0;

  /// Set when a forced refresh arrives mid-probe: that probe started before
  /// whatever forced this one (a fresh sign-in), so its answer is already
  /// out of date — run one more right after it instead of dropping the call.
  bool _rerun = false;

  /// The configured auto-refresh interval, mirrored out of settings so the
  /// watchdog can compare against it without re-reading the provider.
  Duration _interval = const Duration(minutes: 5);

  @override
  UsageState build() {
    final minutes = ref.watch(settingsProvider.select((s) => s.refreshMinutes));
    _interval = Duration(minutes: minutes);
    final enabled = provider == UsageProvider.claude ||
        ref.watch(settingsProvider.select((s) => s.showCodex));

    ref.onDispose(_cancelTimers);
    _cancelTimers();
    _enabled = enabled;
    if (!enabled) {
      // Show Codex is off: forget the reading and stay quiet until it's on.
      _started = false;
      _lastAttempt = null;
      _failures = 0;
      return UsageState(cliFound: _cliFound);
    }
    _timer = Timer.periodic(_watchdogPeriod, (_) => refreshIfDue());

    // Changing the interval re-runs build (it watches refreshMinutes). Keep
    // the current snapshot and cooldown lock — resetting to loading() blanked
    // the menu-bar title to "–" and re-fetched outside the cooldown on every
    // settings tweak. The new timer cadence takes over from here.
    final previous = stateOrNull;
    if (previous != null && _started) return previous;
    final firstRun = previous == null;
    _started = true;

    if (provider == UsageProvider.codex) {
      // Codex stays out of sight (no "Reading usage…") until it answers: on
      // a Mac without Codex there must be nothing to see at all. Its first
      // probe at launch waits a beat so it doesn't spawn alongside Claude's;
      // switched back on in Settings, it reads right away.
      _firstProbe =
          Timer(firstRun ? codexFirstProbeDelay : Duration.zero, refresh);
      return UsageState(cliFound: _cliFound);
    }

    // Kick off the first load after the notifier is constructed.
    Future.microtask(refresh);

    return const UsageState.loading();
  }

  void _cancelTimers() {
    _timer?.cancel();
    _unlockTimer?.cancel();
    _retryTimer?.cancel();
    _firstProbe?.cancel();
  }

  /// Diagnostic line, tagged for Codex so the two probes read apart.
  void _log(String msg) =>
      Diag.log(provider == UsageProvider.claude ? msg : 'codex: $msg');

  /// Probes the CLI for usage and updates state. On failure the last snapshot
  /// is kept (spec §11) — marked stale, except a gated [UsageErrorKind.noData]
  /// reply, which stays current within its grace window and is retried fast.
  ///
  /// The app, not the caller, owns the request rate: calls are dropped while
  /// a fetch is in flight, during the post-success cooldown, and during a 429
  /// backoff window — so neither button-mashing nor the periodic timer can
  /// hammer the endpoint. [force] is for the one event that does warrant an
  /// immediate fetch — Claude Code was just signed back in: it skips the
  /// cooldown, and if a probe is in flight it runs again once that finishes.
  Future<void> refresh({bool force = false}) async {
    if (!_enabled) return;
    if (_inFlight) {
      if (force) _rerun = true;
      return;
    }
    if (state.locked && !force) return;
    _refreshing = true;
    _startedAt = DateTime.now();
    _lastAttempt = _startedAt;
    // A refresh is starting now — drop any queued fast retry; this run (or the
    // success cooldown it sets) supersedes it.
    _retryTimer?.cancel();
    try {
      await _refresh();
    } finally {
      _refreshing = false;
      _startedAt = null;
      if (_rerun) {
        _rerun = false;
        unawaited(refresh(force: true));
      }
    }
  }

  /// Claude Code was just signed back in: fetch right away instead of on the
  /// error backoff, and drop the sign-in prompt now, so the popover reads
  /// "Reading usage…" for the second the probe takes rather than offering a
  /// sign-in that has just finished.
  void refreshAfterSignIn() {
    _failures = 0;
    _log('signed in — refreshing now');
    state = state.copyWith(clearError: true);
    refresh(force: true);
  }

  /// True while a probe is genuinely running. A refresh that has been in
  /// flight past [_refreshWatchdog] is considered dead, so a wedged probe
  /// can't block refreshes for the rest of the run.
  bool get _inFlight {
    if (!_refreshing) return false;
    final started = _startedAt;
    if (started != null &&
        DateTime.now().difference(started) > _refreshWatchdog) {
      _refreshing = false;
      return false;
    }
    return true;
  }

  /// Refreshes only if the last attempt is at least one interval old. This is
  /// the auto-refresh schedule: driven by wall-clock comparison rather than by
  /// a timer that fires exactly on the interval, so suspended or coalesced
  /// timers (App Nap, sleep/wake) catch up instead of skipping a cycle.
  /// Also called when the popover opens and on the tray's minute tick, so the
  /// data is current the moment the user looks at it. [userLooking] marks the
  /// popover-open calls: on a signed-out reading those re-check within
  /// [_signedOutRecheck], since the user may have signed in some other way
  /// (their own terminal, `/login` in a session) and is looking to see it.
  void refreshIfDue({bool userLooking = false}) {
    if (!_enabled) return;
    final last = _lastAttempt;
    if (last == null) {
      refresh();
      return;
    }
    final elapsed = DateTime.now().difference(last);
    if (userLooking && state.needsSignIn && elapsed >= _signedOutRecheck) {
      refresh();
      return;
    }
    if (elapsed < _interval) return;
    // A gap well past the interval means the timers were frozen (App Nap,
    // sleep/wake) — worth naming, since the probe lines alone just look like a
    // hole in the log.
    if (elapsed > _interval * 2) {
      _log('refresh overdue by ${elapsed.inSeconds}s '
          '(interval ${_interval.inMinutes}m) — timers were stalled');
    }
    refresh();
  }

  Future<void> _refresh() async {
    state = state.copyWith(loading: true);

    if (kFakeUsage) {
      state = UsageState(
          snapshot: provider == UsageProvider.claude
              ? _fakeSnapshot()
              : _fakeCodexSnapshot(),
          loading: false,
          cliFound: true);
      _lock(_cooldown);
      return;
    }

    // The CLI is the only source: `claude -p "/usage"` reads credentials
    // inside Claude Code's own process, so it can never trip the macOS
    // Keychain password prompt. Failures come back classified (no CLI /
    // signed out / offline / format changed) — deliberately no silent
    // fallback, which would mask which one happened.
    final result = await ref.read(usageSourceProvider(provider)).fetch();
    // Show Codex was switched off mid-probe: drop the answer.
    if (!ref.mounted || !_enabled) return;
    _cliFound = result.error?.kind != UsageErrorKind.cliMissing;
    if (result.isOk) {
      final fresh = result.snapshot!;
      _failures = 0;
      _log('refresh ok: session ${fresh.session?.percent.round()}% '
          'weekly ${fresh.weekly?.percent.round()}%');
      state = UsageState(snapshot: fresh, loading: false, cliFound: true);
      _lock(_cooldown);
    } else {
      // Keep-last-known (spec §11). For a noData failure — the CLI answered but
      // its fetch was gated — the last reading is still the latest available, so
      // keep showing it as current until it's genuinely old (its "As of HH:MM"
      // carries the age), and retry soon to catch the gate when it opens. Other
      // failures (offline / signed out / format changed) mark it stale at once.
      final err = result.error;
      final last = state.snapshot;
      final transient = err?.kind == UsageErrorKind.noData;
      final fresh = keepLastFresh(err?.kind, last, DateTime.now());
      state = UsageState(
        snapshot: fresh ? last : _stale(),
        error: err,
        loading: false,
        cliFound: _cliFound,
      );
      _failures = transient ? 0 : _failures + 1;
      final delay = transient ? _retryDelay : _backoff();
      // The probe's own exit code says nothing about *why* a refresh went
      // grey — a gated noData reply exits 0 like a good one. Name the outcome
      // so a grey episode is explainable from the log alone.
      // No Codex on this Mac is the normal case for most people, not a
      // failure worth a log line every few minutes.
      if (err?.kind != UsageErrorKind.cliMissing ||
          provider == UsageProvider.claude) {
        _log('refresh failed: ${err?.kind.name} '
            '(kept=${fresh ? 'last' : 'stale'}, retry in ${delay.inSeconds}s)');
      }
      _scheduleRetry(delay);
    }
  }

  /// Backoff for the current failure streak, never longer than the configured
  /// interval — the watchdog would take over at that point anyway.
  Duration _backoff() {
    final step = _errorBackoff[
      (_failures - 1).clamp(0, _errorBackoff.length - 1)
    ];
    return step > _interval ? _interval : step;
  }

  /// One-shot retry after a failed probe, replacing any pending one. After a
  /// gated (noData) reply this is cheap — a gated probe makes no API call — so
  /// it just races to catch the fetch gate the moment it reopens; after a real
  /// failure it walks [_errorBackoff] so a stale reading recovers on its own
  /// instead of waiting for a manual Refresh.
  void _scheduleRetry(Duration delay) {
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, refresh);
  }

  /// Whether a failed refresh should keep showing [last] as the current reading
  /// (true) or mark it stale (false). Only a gated [UsageErrorKind.noData] reply
  /// — where the last reading is still the latest the CLI can offer — keeps the
  /// reading, and only until it's older than [_staleAfter]. Every other failure,
  /// or no prior reading, falls through to stale.
  @visibleForTesting
  static bool keepLastFresh(
    UsageErrorKind? kind,
    UsageSnapshot? last,
    DateTime now,
  ) {
    if (kind != UsageErrorKind.noData || last == null) return false;
    return now.difference(last.fetchedAt) < _staleAfter;
  }

  /// Blocks refreshes for [duration] and schedules the unlock.
  void _lock(Duration duration) {
    _unlockTimer?.cancel();
    state = state.copyWith(lockedUntil: DateTime.now().add(duration));
    _unlockTimer = Timer(duration, () {
      state = state.copyWith(clearLock: true);
    });
  }

  /// The current snapshot marked stale, for keep-last-known display.
  UsageSnapshot? _stale() => state.snapshot?.copyWith(stale: true);

  /// Canned data for [kFakeUsage] dev runs — exercises every popover row.
  UsageSnapshot _fakeSnapshot() {
    final now = DateTime.now();
    return UsageSnapshot(
      session: UsageWindow(
        percent: 42,
        resetsAt: now.add(const Duration(hours: 3)),
        label: 'Session',
      ),
      weekly: UsageWindow(
        percent: 67,
        resetsAt: now.add(const Duration(days: 4)),
        label: 'Weekly',
      ),
      models: const [
        UsageWindow(percent: 18, label: 'Opus · weekly'),
        UsageWindow(percent: 55, label: 'Sonnet · weekly'),
        UsageWindow(percent: 7, label: 'Fable · weekly'),
      ],
      plan: 'Max',
      fetchedAt: now,
    );
  }

  UsageSnapshot _fakeCodexSnapshot() {
    final now = DateTime.now();
    return UsageSnapshot(
      provider: UsageProvider.codex,
      session: UsageWindow(
        percent: 18,
        resetsAt: now.add(const Duration(hours: 2, minutes: 10)),
        label: 'Session · 5h',
        length: const Duration(hours: 5),
      ),
      weekly: UsageWindow(
        percent: 11,
        resetsAt: now.add(const Duration(days: 5, hours: 4)),
        label: 'Weekly · 7d',
        length: const Duration(days: 7),
      ),
      plan: 'Pro Lite',
      fetchedAt: now,
    );
  }
}

/// One controller per provider.
final usageControllerFamily =
    NotifierProvider.family<UsageController, UsageState, UsageProvider>(
  UsageController.new,
);

/// Claude's controller — the name the app used before Codex arrived.
final usageControllerProvider = usageControllerFamily(UsageProvider.claude);

/// A Codex CLI is on this Mac: its last answered probe found one (see
/// [UsageState.cliFound]).
final codexInstalledProvider = Provider<bool>((ref) => ref.watch(
    usageControllerFamily(UsageProvider.codex).select((s) => s.cliFound)));

/// Claude steps aside: its CLI isn't on this Mac while Codex has a reading to
/// show, so a Codex-only Mac never sees an "install Claude Code" nag. With
/// neither CLI, Claude stays to say what to install.
final claudeHiddenProvider = Provider<bool>((ref) {
  final claude = ref.watch(usageControllerProvider);
  return claude.snapshot == null &&
      claude.error?.kind == UsageErrorKind.cliMissing &&
      ref.watch(codexVisibleProvider);
});

/// Codex gets its row in the menu bar and its card in the popover: switched
/// on, and it has a reading. A ChatGPT app whose Codex was never signed in
/// stays out of sight rather than asking for a login.
final codexVisibleProvider = Provider<bool>((ref) {
  final on = ref.watch(settingsProvider.select((s) => s.showCodex));
  return on &&
      ref.watch(usageControllerFamily(UsageProvider.codex)
              .select((s) => s.snapshot)) !=
          null;
});
