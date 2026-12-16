// Regression test: changing the refresh interval must NOT blank the usage
// state. UsageController.build watches refreshMinutes, so an interval change
// re-runs build — which used to return loading() (snapshot = null), making
// the menu-bar title flash "–" until the next fetch landed.

import 'dart:async';

import 'package:claude_usage_bar/data/cli_usage_source.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/state/usage_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fails the first probe, then serves a snapshot — mirrors the transient CLI
/// failure that used to strand the display on "showing last sync".
class _FlakyCliSource extends CliUsageSource {
  int calls = 0;

  @override
  Future<CliUsageResult> fetch() async {
    calls++;
    if (calls == 1) return const CliUsageResult.fail(UsageError.parseFailed);
    return CliUsageResult.ok(UsageSnapshot(
      session: const UsageWindow(percent: 35, label: 'Session · 5h'),
      weekly: const UsageWindow(percent: 28, label: 'Weekly · 7d'),
      plan: 'Max',
      fetchedAt: DateTime(2026, 6, 12, 22, 5),
    ));
  }
}

/// The first probe hangs on [gate] and then reports "signed out" — a probe
/// that was already running when the user signed in. Later probes succeed.
class _GatedCliSource extends CliUsageSource {
  final gate = Completer<void>();
  int calls = 0;

  @override
  Future<CliUsageResult> fetch() async {
    calls++;
    if (calls == 1) {
      await gate.future;
      return const CliUsageResult.fail(UsageError.noCredentials);
    }
    return CliUsageResult.ok(UsageSnapshot(
      session: const UsageWindow(percent: 35, label: 'Session · 5h'),
      weekly: const UsageWindow(percent: 28, label: 'Weekly · 7d'),
      plan: 'Max',
      fetchedAt: DateTime(2026, 11, 3, 12, 0),
    ));
  }
}

/// Serves one canned snapshot without spawning the real CLI.
class _FakeCliSource extends CliUsageSource {
  int calls = 0;

  @override
  Future<CliUsageResult> fetch() async {
    calls++;
    return CliUsageResult.ok(UsageSnapshot(
      session: const UsageWindow(percent: 35, label: 'Session · 5h'),
      weekly: const UsageWindow(percent: 28, label: 'Weekly · 7d'),
      plan: 'Max',
      fetchedAt: DateTime(2026, 6, 12, 22, 0),
    ));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('changing the refresh interval keeps the current snapshot', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cli = _FakeCliSource();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        cliUsageSourceProvider.overrideWithValue(cli),
      ],
    );
    addTearDown(container.dispose);

    // First build kicks the initial refresh; let the microtask + fetch land.
    container.read(usageControllerProvider);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final before = container.read(usageControllerProvider);
    expect(before.snapshot, isNotNull, reason: 'initial fetch should land');

    await container.read(settingsProvider.notifier).setRefreshMinutes(15);

    final after = container.read(usageControllerProvider);
    expect(after.snapshot, same(before.snapshot),
        reason: 'interval change must not reset state to loading');
    expect(after.loading, isFalse);
    expect(cli.calls, 1,
        reason: 'interval change must not trigger an extra fetch');
  });

  test('a failed probe leaves nothing blocking the next refresh', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cli = _FlakyCliSource();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        cliUsageSourceProvider.overrideWithValue(cli),
      ],
    );
    addTearDown(container.dispose);

    container.read(usageControllerProvider);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final failed = container.read(usageControllerProvider);
    expect(failed.error?.kind, UsageErrorKind.parseFailed);
    expect(failed.locked, isFalse,
        reason: 'a failure must not hold the refresh lock');

    // The scheduled retry (and the watchdog tick) both land here.
    await container.read(usageControllerProvider.notifier).refresh();
    final recovered = container.read(usageControllerProvider);
    expect(cli.calls, 2);
    expect(recovered.error, isNull);
    expect(recovered.snapshot?.stale, isFalse);

    // Within the interval, a due-check is a no-op — the watchdog polls far
    // faster than the refresh interval and must not spam the CLI.
    container.read(usageControllerProvider.notifier).refreshIfDue();
    await Future<void>.delayed(Duration.zero);
    expect(cli.calls, 2);
  });

  test('refreshAfterSignIn fetches even inside the success cooldown',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cli = _FakeCliSource();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        cliUsageSourceProvider.overrideWithValue(cli),
      ],
    );
    addTearDown(container.dispose);

    container.read(usageControllerProvider);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(usageControllerProvider).locked, isTrue);

    final notifier = container.read(usageControllerProvider.notifier);
    await notifier.refresh();
    expect(cli.calls, 1, reason: 'a plain refresh honours the cooldown');

    notifier.refreshAfterSignIn();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(cli.calls, 2, reason: 'a fresh sign-in is worth a fetch right now');
  });

  // A probe that started before the sign-in finished reports the old
  // signed-out state; dropping the post-sign-in refresh behind it would leave
  // the menu bar on "Sign in" until the error backoff came round.
  test('a sign-in landing mid-probe refreshes again once that probe ends',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cli = _GatedCliSource();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        cliUsageSourceProvider.overrideWithValue(cli),
      ],
    );
    addTearDown(container.dispose);

    container.read(usageControllerProvider);
    await Future<void>.delayed(Duration.zero);
    expect(cli.calls, 1, reason: 'first probe is in flight');

    container.read(usageControllerProvider.notifier).refreshAfterSignIn();
    expect(container.read(usageControllerProvider).needsSignIn, isFalse,
        reason: 'the sign-in prompt goes away at once');

    cli.gate.complete();
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    final state = container.read(usageControllerProvider);
    expect(cli.calls, 2);
    expect(state.error, isNull);
    expect(state.snapshot?.session?.percent, 35);
  });

  // The fetch gate means a noData reply is the latest reading the CLI can give,
  // so it's kept (and quietly retried) rather than flipped to "Offline" — but
  // only within a grace window, and only for noData.
  group('UsageController.keepLastFresh', () {
    final now = DateTime(2026, 6, 13, 21, 0);

    UsageSnapshot snapAt(DateTime t) => UsageSnapshot(
          session: const UsageWindow(percent: 11, label: 'Session · 5h'),
          weekly: const UsageWindow(percent: 6, label: 'Weekly · 7d'),
          plan: 'Max',
          fetchedAt: t,
        );

    test('keeps a recent reading on a gated (noData) reply', () {
      final last = snapAt(now.subtract(const Duration(minutes: 3)));
      expect(UsageController.keepLastFresh(UsageErrorKind.noData, last, now),
          isTrue);
    });

    test('marks a long-gated reading stale once past the grace window', () {
      final last = snapAt(now.subtract(const Duration(minutes: 12)));
      expect(UsageController.keepLastFresh(UsageErrorKind.noData, last, now),
          isFalse);
    });

    test('a real network failure goes stale immediately, however recent', () {
      final last = snapAt(now.subtract(const Duration(seconds: 5)));
      expect(UsageController.keepLastFresh(UsageErrorKind.network, last, now),
          isFalse);
    });

    test('no prior reading is never "fresh"', () {
      expect(UsageController.keepLastFresh(UsageErrorKind.noData, null, now),
          isFalse);
    });
  });
}
