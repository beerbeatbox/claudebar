// Menu-bar title and tooltip text, including the compact (ring-only) mode.

import 'package:claude_usage_bar/app/tray_text.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/state/usage_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 12, 19, 0);

  UsageState withReading({DateTime? sessionReset, UsageError? error}) =>
      UsageState(
        snapshot: UsageSnapshot(
          session: UsageWindow(
              percent: 40, resetsAt: sessionReset, label: 'Session · 5h'),
          weekly: UsageWindow(
              percent: 16,
              resetsAt: DateTime(2026, 12, 13, 2, 0),
              label: 'Weekly · 7d'),
          plan: 'Max',
          fetchedAt: now,
        ),
        error: error,
      );

  String title(UsageState s, {bool compact = false, bool signingIn = false}) =>
      menuBarTitle(
        state: s,
        metric: MenuBarMetric.session,
        compact: compact,
        signingIn: signingIn,
        now: now,
      );

  group('menuBarTitle', () {
    test('shows the countdown normally', () {
      final s = withReading(sessionReset: now.add(const Duration(hours: 3, minutes: 16)));
      expect(title(s), '3h16m');
    });

    test('compact mode drops the countdown — the hand carries the time', () {
      final s = withReading(sessionReset: now.add(const Duration(hours: 3, minutes: 16)));
      expect(title(s, compact: true), '');
    });

    test('compact mode drops "Ready" too', () {
      expect(title(withReading(), compact: true), '');
    });

    test('compact mode still says "Sign in" — it is the one fix to act on', () {
      final s = withReading(
          sessionReset: now.add(const Duration(hours: 1)),
          error: UsageError.noCredentials);
      expect(title(s, compact: true), 'Sign in');
      expect(title(s, compact: true, signingIn: true), 'Signing in…');
    });

    test('compact mode still names an error when there is no reading', () {
      expect(
        title(const UsageState(error: UsageError.cliMissing), compact: true),
        'No CLI',
      );
    });

    test('compact mode shows nothing while the first reading loads', () {
      expect(title(const UsageState.loading(), compact: true), '');
    });
  });

  group('menuBarToolTip', () {
    test('names the window, its percent and the time to reset', () {
      final s = withReading(sessionReset: now.add(const Duration(hours: 3, minutes: 16)));
      expect(
        menuBarToolTip(state: s, metric: MenuBarMetric.session, now: now),
        'Session · 5h: 40% · resets in 3h 16m',
      );
    });

    test('falls back to the app name without a reading', () {
      expect(
        menuBarToolTip(
            state: const UsageState.loading(),
            metric: MenuBarMetric.session,
            now: now),
        'ClaudeBar',
      );
    });
  });
}
