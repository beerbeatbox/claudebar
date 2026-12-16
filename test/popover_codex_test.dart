// The popover's provider cards: Claude unless its CLI is missing while Codex
// shows, Codex only once it has a reading — each with its own hero number,
// rows and sign-in.

import 'package:claude_usage_bar/data/cli_usage_source.dart';
import 'package:claude_usage_bar/data/codex_usage_source.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/state/usage_controller.dart';
import 'package:claude_usage_bar/ui/popover_panel.dart';
import 'package:claude_usage_bar/ui/provider_logo.dart';
import 'package:claude_usage_bar/ui/settings_panel.dart';
import 'package:claude_usage_bar/ui/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Claude extends CliUsageSource {
  _Claude([this.sessionPct = 35]);
  final double sessionPct;
  @override
  Future<CliUsageResult> fetch() async => CliUsageResult.ok(UsageSnapshot(
        session: UsageWindow(percent: sessionPct, label: 'Session · 5h'),
        weekly: const UsageWindow(percent: 28, label: 'Weekly · 7d'),
        plan: 'Max',
        fetchedAt: DateTime(2026, 12, 16, 12),
      ));
}

class _Codex extends CodexUsageSource {
  _Codex(this.result) : super();
  final CliUsageResult result;
  @override
  Future<CliUsageResult> fetch() async => result;
}

final _codexOk = CliUsageResult.ok(UsageSnapshot(
  provider: UsageProvider.codex,
  weekly: UsageWindow(
    percent: 11,
    label: 'Weekly · 7d',
    resetsAt: DateTime.now().add(const Duration(days: 5, hours: 4)),
    length: const Duration(days: 7),
  ),
  plan: 'Pro Lite',
  fetchedAt: DateTime(2026, 12, 16, 12),
));

class _NoClaude extends CliUsageSource {
  @override
  Future<CliUsageResult> fetch() async =>
      const CliUsageResult.fail(UsageError.cliMissing);
}

Future<void> _pump(WidgetTester tester,
    {required CliUsageResult codex,
    double claudePct = 35,
    CliUsageSource? claude}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      cliUsageSourceProvider.overrideWithValue(claude ?? _Claude(claudePct)),
      codexUsageSourceProvider.overrideWithValue(_Codex(codex)),
    ],
    child: MaterialApp(
      home: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Popover(onQuit: () {}, arrowFromRight: ValueNotifier(70)),
        ),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  // Codex's first probe waits 15 s after launch.
  await tester.pump(const Duration(seconds: 16));
  await tester.pump();
}

void main() {
  testWidgets('without Codex there is only the Claude card', (tester) async {
    await _pump(tester, codex: const CliUsageResult.fail(UsageError.codexCliMissing));
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('Codex'), findsNothing);
    expect(find.text('MAX'), findsOneWidget);
    expect(find.text('SESSION · 5H'), findsOneWidget);
    expect(find.text('35%'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a Codex reading gets its own card', (tester) async {
    await _pump(tester, codex: _codexOk);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('PRO LITE'), findsOneWidget);
    expect(find.text('11%'), findsOneWidget);
    // Weekly-only Codex falls back to weekly as its hero.
    expect(find.text('WEEKLY · 7D'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a signed-out Codex stays out of the popover', (tester) async {
    await _pump(tester,
        codex: const CliUsageResult.fail(UsageError.codexNoCredentials));
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('Codex'), findsNothing,
        reason: 'ChatGPT without a Codex login must not ask to sign in');
    expect(find.text('Codex is signed out'), findsNothing);
    expect(find.text('Sign in…'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('without Claude Code only the Codex card shows', (tester) async {
    await _pump(tester, codex: _codexOk, claude: _NoClaude());
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('Claude'), findsNothing);
    expect(find.textContaining('Install Claude Code'), findsNothing);
    expect(find.text('Not synced'), findsNothing,
        reason: 'the footer stamp follows Codex when Claude is hidden');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('with neither CLI the Claude card still says what to install',
      (tester) async {
    await _pump(tester,
        codex: const CliUsageResult.fail(UsageError.codexCliMissing),
        claude: _NoClaude());
    expect(find.text('Claude'), findsOneWidget);
    expect(find.text('Codex'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('card logos are monochrome, in the text color', (tester) async {
    await _pump(tester, codex: _codexOk);
    final logos = tester.widgetList<ProviderLogo>(find.byType(ProviderLogo));
    expect(logos, hasLength(2));
    for (final l in logos) {
      expect(l.color, ClaudeTokens.light.text1, reason: l.provider.name);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('near the limit says so in words', (tester) async {
    await _pump(tester,
        codex: const CliUsageResult.fail(UsageError.codexCliMissing),
        claudePct: 80);
    expect(find.textContaining('Near limit'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('settings show the Codex choices once Codex is found',
      (tester) async {
    await _pump(tester, codex: _codexOk);
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SettingsPanel), findsOneWidget);
    expect(find.text('SHOW CODEX'), findsOneWidget);
    expect(find.text('CODEX'), findsOneWidget);
    expect(find.text('CLAUDE'), findsOneWidget);
    expect(find.text('SHOW LOGOS'), findsOneWidget);
    await tester.tap(find.byKey(const Key('show-logos-switch')));
    await tester.pump();
    final logos = tester.widget<Switch>(find.byKey(const Key('show-logos-switch')));
    expect(logos.value, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('settings hide the Codex choices without Codex', (tester) async {
    await _pump(tester, codex: const CliUsageResult.fail(UsageError.codexCliMissing));
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('SHOW CODEX'), findsNothing);
    expect(find.text('CODEX'), findsNothing);
    expect(find.text('SHOW LOGOS'), findsNothing,
        reason: 'logos only show in the two-row menu bar');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
