import 'package:claude_usage_bar/data/cli_usage_source.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 16, 12);
  const session = UsageWindow(percent: 40, label: 'Session · 5h');
  const weekly = UsageWindow(percent: 20, label: 'Weekly · 7d');

  group('UsageSnapshot.windowFor', () {
    test('returns the preferred window', () {
      final s = UsageSnapshot(
          session: session, weekly: weekly, plan: 'Max', fetchedAt: now);
      expect(s.windowFor(weekly: true), same(weekly));
      expect(s.windowFor(weekly: false), same(session));
    });

    test('falls back to the window the provider has', () {
      final weeklyOnly = UsageSnapshot(
        provider: UsageProvider.codex,
        weekly: weekly,
        plan: 'Pro Lite',
        fetchedAt: now,
      );
      expect(weeklyOnly.session, isNull);
      expect(weeklyOnly.windowFor(weekly: false), same(weekly));
      final sessionOnly =
          UsageSnapshot(session: session, plan: 'Plus', fetchedAt: now);
      expect(sessionOnly.windowFor(weekly: true), same(session));
    });

    test('copyWith keeps the provider', () {
      final s = UsageSnapshot(
        provider: UsageProvider.codex,
        weekly: weekly,
        plan: 'Pro Lite',
        fetchedAt: now,
      );
      expect(s.copyWith(stale: true).provider, UsageProvider.codex);
    });
  });

  group('UsageError for Codex', () {
    test('signed out names Codex and offers sign-in', () {
      expect(UsageError.codexNoCredentials.title, 'Codex is signed out');
      expect(UsageError.codexNoCredentials.needsSignIn, isTrue);
      expect(UsageError.codexNoCredentials.provider, UsageProvider.codex);
    });

    test('format change asks for a ClaudeBar update', () {
      expect(UsageError.codexParseFailed.title, 'Update ClaudeBar?');
      expect(UsageError.codexParseFailed.message, contains('Codex'));
    });

    test('Claude errors keep their wording', () {
      expect(UsageError.noCredentials.title, 'Claude Code is signed out');
      expect(UsageError.cliMissing.title, 'Claude Code not found');
      expect(UsageError.noCredentials.provider, UsageProvider.claude);
    });
  });

  test('Claude windows carry their reset-to-reset length', () {
    final snap = CliUsageSource.parseUsageText(
      'Current session: 35% used · resets Jun 13 at 1:49am (Asia/Bangkok)\n'
      'Current week (all models): 28% used · resets Jun 14 at 1:59am\n'
      'Current week (Opus only): 3% used\n',
      plan: 'Max',
      now: DateTime(2026, 6, 12, 20),
    )!;
    expect(snap.session!.length, const Duration(hours: 5));
    expect(snap.weekly!.length, const Duration(days: 7));
    expect(snap.models.single.length, const Duration(days: 7));
    expect(snap.provider, UsageProvider.claude);
  });

  test('provider names', () {
    expect(UsageProvider.claude.displayName, 'Claude');
    expect(UsageProvider.codex.displayName, 'Codex');
    expect(UsageProvider.claude.cliName, 'Claude Code');
    expect(UsageProvider.codex.cliName, 'Codex');
  });
}
