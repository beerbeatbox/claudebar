import 'dart:async';

import 'package:claude_usage_bar/data/cli_usage_source.dart';
import 'package:claude_usage_bar/data/codex_usage_source.dart';
import 'package:claude_usage_bar/data/usage_source.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/state/sign_in_controller.dart';
import 'package:claude_usage_bar/state/usage_controller.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Claude extends CliUsageSource {
  int calls = 0;
  @override
  Future<CliUsageResult> fetch() async {
    calls++;
    return CliUsageResult.ok(UsageSnapshot(
      session: const UsageWindow(percent: 35, label: 'Session · 5h'),
      weekly: const UsageWindow(percent: 28, label: 'Weekly · 7d'),
      plan: 'Max',
      fetchedAt: DateTime(2026, 12, 16, 12),
    ));
  }
}

class _Codex extends CodexUsageSource {
  _Codex(this.result) : super();
  CliUsageResult result;
  int calls = 0;
  int signIns = 0;
  @override
  Future<CliUsageResult> fetch() async {
    calls++;
    return result;
  }

  @override
  Future<SignInResult> signIn() async {
    signIns++;
    return SignInResult.signedIn;
  }
}

/// Codex whose probes hang until [answer] is called — to look at the state
/// while a probe is in flight.
class _SlowCodex extends CodexUsageSource {
  _SlowCodex(this.result) : super();
  CliUsageResult result;
  Completer<CliUsageResult>? _pending;
  @override
  Future<CliUsageResult> fetch() {
    _pending = Completer();
    return _pending!.future;
  }

  void answer() => _pending?.complete(result);

  @override
  Future<SignInResult> signIn() async => SignInResult.signedIn;
}

final _codexOk = CliUsageResult.ok(UsageSnapshot(
  provider: UsageProvider.codex,
  weekly: const UsageWindow(percent: 11, label: 'Weekly · 7d'),
  plan: 'Pro Lite',
  fetchedAt: DateTime(2026, 12, 16, 12),
));

Future<ProviderContainer> _container(
  UsageSource codex, {
  Map<String, Object> prefs = const {},
  _Claude? claude,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  return ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(p),
    cliUsageSourceProvider.overrideWithValue(claude ?? _Claude()),
    codexUsageSourceProvider.overrideWithValue(codex),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the Claude alias is the claude member of the family', () async {
    final c = await _container(_Codex(_codexOk));
    addTearDown(c.dispose);
    expect(usageControllerProvider, usageControllerFamily(UsageProvider.claude));
    expect(signInControllerProvider,
        signInControllerFamily(UsageProvider.claude));
  });

  test('Codex waits 15 s before its first probe', () async {
    final codex = _Codex(_codexOk);
    final c = await _container(codex);
    fakeAsync((async) {
      c.read(usageControllerFamily(UsageProvider.codex));
      async.elapse(const Duration(seconds: 14));
      expect(codex.calls, 0);
      async.elapse(const Duration(seconds: 2));
      async.flushMicrotasks();
      expect(codex.calls, 1);
      expect(c.read(usageControllerFamily(UsageProvider.codex)).snapshot?.plan,
          'Pro Lite');
      c.dispose();
    });
  });

  test('a failing Codex leaves Claude alone', () async {
    final codex = _Codex(const CliUsageResult.fail(UsageError.codexParseFailed));
    final claude = _Claude();
    final c = await _container(codex, claude: claude);
    fakeAsync((async) {
      c.read(usageControllerProvider);
      c.read(usageControllerFamily(UsageProvider.codex));
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(c.read(usageControllerFamily(UsageProvider.codex)).error,
          same(UsageError.codexParseFailed));
      final claudeState = c.read(usageControllerProvider);
      expect(claudeState.error, isNull);
      expect(claudeState.snapshot?.session?.percent, 35);
      expect(claude.calls, 1);
      c.dispose();
    });
  });

  test('Show Codex off: no probes, not visible', () async {
    final codex = _Codex(_codexOk);
    final c = await _container(codex, prefs: {'showCodex': false});
    fakeAsync((async) {
      c.read(usageControllerFamily(UsageProvider.codex));
      async.elapse(const Duration(minutes: 30));
      async.flushMicrotasks();
      expect(codex.calls, 0);
      expect(c.read(codexVisibleProvider), isFalse);
      c.dispose();
    });
  });

  test('switching Show Codex off stops probing and hides Codex', () async {
    final codex = _Codex(_codexOk);
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(c.read(codexVisibleProvider), isTrue);
      c.read(settingsProvider.notifier).setShowCodex(false);
      async.flushMicrotasks();
      final before = codex.calls;
      async.elapse(const Duration(minutes: 30));
      async.flushMicrotasks();
      expect(codex.calls, before);
      expect(c.read(codexVisibleProvider), isFalse);
      c.dispose();
    });
  });

  test('a signed-out Codex is not visible in the menu bar', () async {
    final codex = _Codex(const CliUsageResult.fail(UsageError.codexNoCredentials));
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(c.read(usageControllerFamily(UsageProvider.codex)).needsSignIn,
          isTrue);
      expect(c.read(codexVisibleProvider), isFalse);
      expect(c.read(codexInstalledProvider), isTrue);
      c.dispose();
    });
  });

  test('no Codex CLI → not installed, not visible', () async {
    final codex = _Codex(const CliUsageResult.fail(UsageError.codexCliMissing));
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(c.read(codexInstalledProvider), isFalse);
      expect(c.read(codexVisibleProvider), isFalse);
      c.dispose();
    });
  });

  test('Codex sign-in refreshes Codex', () async {
    final codex = _Codex(const CliUsageResult.fail(UsageError.codexNoCredentials));
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      codex.result = _codexOk;
      c.read(signInControllerFamily(UsageProvider.codex).notifier).signIn();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 1));
      expect(codex.signIns, 1);
      expect(c.read(codexVisibleProvider), isTrue);
      c.dispose();
    });
  });

  // Review finding: "installed" must not blink off while a probe runs.
  test('Codex stays installed while the post-sign-in probe runs', () async {
    final codex =
        _SlowCodex(const CliUsageResult.fail(UsageError.codexNoCredentials));
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      codex.answer();
      async.flushMicrotasks();
      expect(c.read(codexInstalledProvider), isTrue);
      codex.result = _codexOk;
      c.read(signInControllerFamily(UsageProvider.codex).notifier).signIn();
      async.flushMicrotasks();
      expect(c.read(codexInstalledProvider), isTrue,
          reason: 'the card must not vanish while Codex is re-read');
      codex.answer();
      async.flushMicrotasks();
      expect(c.read(codexVisibleProvider), isTrue);
      c.dispose();
    });
  });

  test('Codex stays installed when Show Codex is switched back on', () async {
    final codex = _SlowCodex(_codexOk);
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      codex.answer();
      async.flushMicrotasks();
      c.read(settingsProvider.notifier).setShowCodex(false);
      async.elapse(Duration.zero);
      expect(c.read(usageControllerFamily(UsageProvider.codex)).snapshot,
          isNull, reason: 'switched off, the reading is dropped');
      c.read(settingsProvider.notifier).setShowCodex(true);
      async.elapse(Duration.zero);
      expect(c.read(usageControllerFamily(UsageProvider.codex)).loading,
          isTrue, reason: 'switched back on, Codex is re-read at once');
      expect(c.read(codexInstalledProvider), isTrue,
          reason: 'Settings keeps the Codex section while it re-reads');
      c.dispose();
    });
  });

  test('a Codex probe on a Mac without Codex never shows as installed',
      () async {
    final codex =
        _SlowCodex(const CliUsageResult.fail(UsageError.codexCliMissing));
    final c = await _container(codex);
    fakeAsync((async) {
      c.listen(usageControllerFamily(UsageProvider.codex), (_, __) {});
      async.elapse(const Duration(seconds: 16));
      expect(c.read(codexInstalledProvider), isFalse,
          reason: 'mid-probe, nothing is known yet');
      codex.answer();
      async.flushMicrotasks();
      expect(c.read(codexInstalledProvider), isFalse);
      c.dispose();
    });
  });

  test('settings persist the Codex metric and switch', () async {
    final c = await _container(_Codex(_codexOk));
    addTearDown(c.dispose);
    expect(c.read(settingsProvider).codexMetric, MenuBarMetric.session);
    expect(c.read(settingsProvider).showCodex, isTrue);
    await c.read(settingsProvider.notifier).setCodexMetric(MenuBarMetric.weekly);
    await c.read(settingsProvider.notifier).setShowCodex(false);
    final prefs = c.read(sharedPreferencesProvider);
    expect(prefs.getInt('codexMenuBarMetric'), MenuBarMetric.weekly.index);
    expect(prefs.getBool('showCodex'), isFalse);
  });

  test('menu-bar logos are on by default and the choice persists', () async {
    final c = await _container(_Codex(_codexOk));
    addTearDown(c.dispose);
    expect(c.read(settingsProvider).showLogos, isTrue);
    await c.read(settingsProvider.notifier).setShowLogos(false);
    expect(c.read(settingsProvider).showLogos, isFalse);
    expect(c.read(sharedPreferencesProvider).getBool('showMenuBarLogos'),
        isFalse);
  });
}
