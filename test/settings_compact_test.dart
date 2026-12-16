// The compact (ring-only) menu-bar preference: off by default, persisted, and
// switchable from the Settings panel.

import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/ui/settings_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<ProviderContainer> containerWith(Map<String, Object> stored) async {
    SharedPreferences.setMockInitialValues(stored);
    final prefs = await SharedPreferences.getInstance();
    return ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
  }

  test('is off by default, so existing users keep the countdown', () async {
    final c = await containerWith({});
    expect(c.read(settingsProvider).compactMenuBar, isFalse);
  });

  test('persists across launches', () async {
    final c = await containerWith({});
    await c.read(settingsProvider.notifier).setCompactMenuBar(true);
    expect(c.read(settingsProvider).compactMenuBar, isTrue);

    final prefs = await SharedPreferences.getInstance();
    final relaunched = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    expect(relaunched.read(settingsProvider).compactMenuBar, isTrue);
  });

  testWidgets('the Settings panel switch turns it on', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        home: Material(
          child: SingleChildScrollView(
            child: SettingsPanel(onBack: () {}, onQuit: () {}),
          ),
        ),
      ),
    ));

    expect(find.text('COMPACT MENU BAR'), findsOneWidget);
    await tester.tap(find.byKey(const Key('compact-menu-bar-switch')));
    await tester.pump();
    expect(c.read(settingsProvider).compactMenuBar, isTrue);
    // The panel watches whether Codex is installed, which starts Codex's
    // controller and its timers; dispose them with the container.
    await tester.pumpWidget(const SizedBox.shrink());
    c.dispose();
  });
}
