import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app/diag.dart';
import '../models/usage_error.dart';
import '../models/usage_provider.dart';
import '../models/usage_snapshot.dart';
import '../models/usage_window.dart';
import 'cli_usage_source.dart' show sanitizedChildEnvironment;
import 'usage_source.dart';

/// Sends one batch of JSON-RPC messages to a `codex app-server` and returns
/// every message it sent back (replies and notifications, in order), or null
/// when the server couldn't be run or never answered. The real source spawns
/// the binary; tests inject a scripted session.
typedef CodexRpc = Future<List<Map<String, dynamic>>?> Function(
    List<Map<String, dynamic>> requests);

/// Reads Codex rate-limit usage by asking the Codex CLI's app server.
///
/// Same contract as the Claude source: the CLI reads its own ChatGPT login in
/// its own process — ClaudeBar never sees a token — and it is spawned for one
/// exchange and killed right after, so nothing lingers between refreshes.
/// The exchange is `initialize` → `initialized` → `account/rateLimits/read`
/// → `account/read` over newline-delimited JSON on stdio; replies arrive
/// interleaved with notifications, so they are matched by id.
///
/// No fallback to Codex's session logs: those only hold the reading from the
/// last time Codex was used, which can be weeks old, and a silent fallback
/// would hide a broken probe behind old numbers.
class CodexUsageSource implements UsageSource {
  CodexUsageSource({DateTime Function()? now}) : this._(now: now);

  @visibleForTesting
  CodexUsageSource.withRpc(
    CodexRpc rpc, {
    DateTime Function()? now,
    Future<bool> Function()? hostResolves,
  }) : this._(now: now, rpc: rpc, hostResolves: hostResolves);

  CodexUsageSource._({
    DateTime Function()? now,
    CodexRpc? rpc,
    Future<bool> Function()? hostResolves,
  })  : _now = now ?? DateTime.now,
        _rpcOverride = rpc,
        _hostResolves = hostResolves ?? _chatGptResolves;

  final DateTime Function() _now;
  final CodexRpc? _rpcOverride;
  final Future<bool> Function() _hostResolves;

  bool get _underTest =>
      _rpcOverride == null && Platform.environment['FLUTTER_TEST'] == 'true';

  /// Resolved path of the `codex` binary; null until found.
  String? _binary;

  /// The login-shell lookup spawns a shell, so it runs once per run; the
  /// cheap file checks repeat on every fetch until a binary turns up, so
  /// installing the ChatGPT app later is picked up without a restart.
  bool _shellSearched = false;

  /// Last good plan label, kept for a reply that leaves it out.
  String? _plan;

  static const _timeout = Duration(seconds: 20);
  static const _probeDir = '/tmp/claudebar-codex-probe';

  static const _rateLimitsId = 2;
  static const _accountId = 3;


  @override
  Future<CliUsageResult> fetch() async {
    if (_underTest) return const CliUsageResult.fail(UsageError.codexCliMissing);
    if (_rpcOverride == null && await _resolveBinary() == null) {
      return const CliUsageResult.fail(UsageError.codexCliMissing);
    }

    final messages = await (_rpcOverride ?? _rpcViaProcess)(_requests());
    Map<String, dynamic>? reply(int id) {
      for (final m in messages ?? const <Map<String, dynamic>>[]) {
        if (m['id'] == id) return m;
      }
      return null;
    }

    final limits = reply(_rateLimitsId);
    final account = reply(_accountId);
    if (limits == null && account == null) {
      Diag.log('codex: no reply from app-server');
      return CliUsageResult.fail(await _hostResolves()
          ? UsageError.codexParseFailed
          : UsageError.codexNetwork);
    }

    // `account: null` is the app server saying nobody is signed in — checked
    // first, since the rate-limit call then fails with an auth error too.
    final accountResult = account?['result'];
    if (accountResult is Map && accountResult.containsKey('account') &&
        accountResult['account'] == null) {
      return const CliUsageResult.fail(UsageError.codexNoCredentials);
    }
    // An API-key login has no ChatGPT plan, so no windows to show — and its
    // rate-limit reply would otherwise read as "update ClaudeBar".
    final accountType = accountResult is Map && accountResult['account'] is Map
        ? accountResult['account']['type']
        : null;
    if (accountType is String && accountType.toLowerCase() != 'chatgpt') {
      Diag.log('codex: signed in with $accountType — no plan limits');
      return const CliUsageResult.fail(UsageError.codexApiKey);
    }

    final error = limits?['error'];
    if (error != null) {
      final message = error is Map ? '${error['message']}' : '$error';
      Diag.log('codex: rateLimits error — $message');
      return CliUsageResult.fail(_mentionsSignIn(message)
          ? UsageError.codexNoCredentials
          : UsageError.codexParseFailed);
    }

    final result = limits?['result'];
    final accountMap =
        accountResult is Map ? accountResult['account'] : null;
    final planType = (accountMap is Map ? accountMap['planType'] : null) ??
        (result is Map && result['rateLimits'] is Map
            ? result['rateLimits']['planType']
            : null);
    final plan = planType is String && planType.isNotEmpty
        ? (_plan = planLabel(planType))
        : (_plan ?? planLabel(null));

    final snapshot = result is Map<String, dynamic>
        ? parseRateLimits(result, plan: plan, now: _now())
        : null;
    if (snapshot == null) {
      Diag.log('codex: rate limits unreadable');
      return const CliUsageResult.fail(UsageError.codexParseFailed);
    }
    return CliUsageResult.ok(snapshot);
  }

  static bool _mentionsSignIn(String message) {
    final lower = message.toLowerCase();
    return const ['login', 'log in', 'sign in', 'unauthorized', 'not authenticated']
        .any(lower.contains);
  }

  static Future<bool> _chatGptResolves() async {
    try {
      final hits = await InternetAddress.lookup('chatgpt.com')
          .timeout(const Duration(seconds: 5));
      return hits.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  List<Map<String, dynamic>> _requests() => [
        {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {
            'clientInfo': {'name': 'claudebar', 'version': '1'},
          },
        },
        {'jsonrpc': '2.0', 'method': 'initialized'},
        {'jsonrpc': '2.0', 'id': _rateLimitsId, 'method': 'account/rateLimits/read'},
        {
          'jsonrpc': '2.0',
          'id': _accountId,
          'method': 'account/read',
          'params': <String, dynamic>{},
        },
      ];

  // ---- parsing (pure, unit-tested) ----

  /// Maps an `account/rateLimits/read` result to a snapshot, or null when it
  /// carries no readable window.
  ///
  /// Codex's `primary` / `secondary` slots are not stable — the weekly window
  /// has turned up in `primary` with no `secondary`, and in `secondary` behind
  /// a 5h `primary` — so each window is placed by its `windowDurationMins`.
  @visibleForTesting
  static UsageSnapshot? parseRateLimits(
    Map<String, dynamic> result, {
    required String plan,
    required DateTime now,
  }) {
    final byId = result['rateLimitsByLimitId'];
    final limits = <Map<String, dynamic>>[];
    if (byId is Map && byId.isNotEmpty) {
      for (final entry in byId.entries) {
        if (entry.value is Map<String, dynamic>) {
          limits.add({'limitId': entry.key, ...entry.value as Map<String, dynamic>});
        }
      }
    } else if (result['rateLimits'] case final Map<String, dynamic> single) {
      limits.add(single);
    }
    if (limits.isEmpty) return null;

    final main = limits.firstWhere((l) => l['limitId'] == 'codex',
        orElse: () => limits.first);

    final mainSlots = _slots(main)..sort((a, b) => a.$1.compareTo(b.$1));
    UsageWindow? session, weekly;
    if (mainSlots.length >= 2) {
      session = _window(mainSlots.first, _durationLabel(mainSlots.first.$1));
      weekly = _window(mainSlots.last, _durationLabel(mainSlots.last.$1));
    } else if (mainSlots.length == 1) {
      final only = mainSlots.single;
      final w = _window(only, _durationLabel(only.$1));
      if (only.$1 >= const Duration(days: 7)) {
        weekly = w;
      } else {
        session = w;
      }
    }

    final models = <UsageWindow>[
      for (final limit in limits)
        if (!identical(limit, main))
          for (final slot in _slots(limit))
            _window(slot,
                '${limit['limitName'] ?? limit['limitId']} · ${_shortDuration(slot.$1)}'),
    ];

    if (session == null && weekly == null) return null;
    return UsageSnapshot(
      provider: UsageProvider.codex,
      session: session,
      weekly: weekly,
      models: List.unmodifiable(models),
      plan: plan,
      fetchedAt: now,
    );
  }

  /// The readable windows of one limit as (length, slot) pairs.
  static List<(Duration, Map<String, dynamic>)> _slots(Map<String, dynamic> limit) {
    return [
      for (final key in const ['primary', 'secondary'])
        if (limit[key] case final Map<String, dynamic> slot)
          if (slot['usedPercent'] is num && slot['windowDurationMins'] is num)
            (Duration(minutes: (slot['windowDurationMins'] as num).round()), slot),
    ];
  }

  static UsageWindow _window((Duration, Map<String, dynamic>) slot, String label) {
    final (length, data) = slot;
    final resets = data['resetsAt'];
    return UsageWindow(
      percent: (data['usedPercent'] as num).toDouble().clamp(0, 100).toDouble(),
      resetsAt: resets is num
          ? DateTime.fromMillisecondsSinceEpoch((resets * 1000).round())
          : null,
      label: label,
      length: length,
    );
  }

  static String _durationLabel(Duration d) {
    if (d == const Duration(hours: 5)) return 'Session · 5h';
    if (d == const Duration(days: 7)) return 'Weekly · 7d';
    return '${_shortDuration(d)} window';
  }

  /// "5h", "24h", "weekly", "30d", "90m".
  static String _shortDuration(Duration d) {
    if (d == const Duration(days: 7)) return 'weekly';
    final mins = d.inMinutes;
    if (mins % 60 == 0 && mins < 48 * 60) return '${mins ~/ 60}h';
    if (mins % (24 * 60) == 0) return '${mins ~/ (24 * 60)}d';
    return '${mins}m';
  }

  /// `prolite` → "Pro Lite", `plus` → "Plus"; anything else title-cased.
  @visibleForTesting
  static String planLabel(String? planType) {
    if (planType == null || planType.isEmpty) return 'Codex';
    const known = {'prolite': 'Pro Lite', 'plus': 'Plus', 'pro': 'Pro'};
    final lower = planType.toLowerCase();
    return known[lower] ?? lower[0].toUpperCase() + lower.substring(1);
  }

  /// One JSON object per line; anything else (warnings, partial lines) is
  /// skipped.
  @visibleForTesting
  static List<Map<String, dynamic>> decodeLines(String raw) {
    final out = <Map<String, dynamic>>[];
    for (final line in const LineSplitter().convert(raw)) {
      final decoded = _decode(line);
      if (decoded != null) out.add(decoded);
    }
    return out;
  }

  static Map<String, dynamic>? _decode(String line) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('{')) return null;
    try {
      final v = jsonDecode(trimmed);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }

  // ---- process plumbing ----

  /// Spawns `codex app-server`, sends [requests], collects messages until
  /// both answers are in (or [_timeout]), then stops the server.
  Future<List<Map<String, dynamic>>?> _rpcViaProcess(
      List<Map<String, dynamic>> requests) async {
    final bin = await _resolveBinary();
    if (bin == null) return null;
    Diag.log('probe start: codex app-server');
    Process proc;
    try {
      proc = await Process.start(
        bin,
        ['app-server'],
        workingDirectory: _ensureProbeDir(),
        environment: sanitizedChildEnvironment(),
        includeParentEnvironment: false,
      );
    } catch (e) {
      Diag.log('probe failed: codex app-server — $e');
      return null;
    }

    final messages = <Map<String, dynamic>>[];
    final answered = <Object?>{};
    final done = Completer<void>();
    final sub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      final m = _decode(line);
      if (m == null) return;
      messages.add(m);
      if (m['id'] == _rateLimitsId || m['id'] == _accountId) answered.add(m['id']);
      if (answered.length == 2 && !done.isCompleted) done.complete();
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    });
    // Drained and dropped: the server logs to stderr, and a full pipe would
    // stall it.
    final errSub = proc.stderr.listen((_) {});

    try {
      for (final r in requests) {
        proc.stdin.writeln(jsonEncode(r));
      }
      await proc.stdin.flush();
    } catch (e) {
      Diag.log('probe failed: codex app-server stdin — $e');
    }

    var timedOut = false;
    await done.future.timeout(_timeout, onTimeout: () => timedOut = true);
    await sub.cancel();
    await errSub.cancel();
    try {
      await proc.stdin.close();
    } catch (_) {}
    proc.kill();
    Timer(const Duration(seconds: 3), () => proc.kill(ProcessSignal.sigkill));
    Diag.log('probe done: codex app-server '
        '${timedOut ? 'timed out' : 'answered ${answered.length}/2'}');
    if (timedOut && answered.isEmpty) return null;
    return messages;
  }

  /// Where to look for `codex`: the usual CLI install spots, then the copy
  /// the ChatGPT desktop app ships (the only one on many Macs), then the
  /// standalone Codex app.
  static List<String> _candidates() {
    final home = Platform.environment['HOME'];
    return [
      if (home != null) '$home/.local/bin/codex',
      '/opt/homebrew/bin/codex',
      '/usr/local/bin/codex',
      '/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex',
      '/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex',
      if (home != null)
        '$home/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex',
    ];
  }

  Future<String?> _resolveBinary() async {
    final cached = _binary;
    if (cached != null) {
      if (File(cached).existsSync()) return cached;
      _binary = null; // uninstalled since — look again
    }
    for (final c in _candidates()) {
      if (_isExecutable(c)) return _binary = c;
    }
    if (_shellSearched) return null;
    _shellSearched = true;
    try {
      final r = await Process.run(
        '/bin/zsh',
        ['-lc', 'command -v codex'],
        environment: sanitizedChildEnvironment(),
        includeParentEnvironment: false,
      ).timeout(const Duration(seconds: 5));
      final lines = (r.stdout as String)
          .trim()
          .split('\n')
          .where((l) => l.trim().isNotEmpty);
      final path = lines.isEmpty ? '' : lines.last.trim();
      if (r.exitCode == 0 && path.startsWith('/') && _isExecutable(path)) {
        return _binary = path;
      }
    } catch (_) {}
    return null;
  }

  static bool _isExecutable(String path) {
    try {
      final f = File(path);
      return f.existsSync() && (f.statSync().mode & 0x49) != 0;
    } catch (_) {
      return false;
    }
  }

  String _ensureProbeDir() {
    try {
      Directory(_probeDir).createSync(recursive: true);
      return _probeDir;
    } catch (_) {
      return Directory.systemTemp.path;
    }
  }

  // ---- sign-in ----

  static const _signInTimeout = Duration(minutes: 10);
  static const _terminalSignInTimeout = Duration(minutes: 15);

  Process? _signInProc;
  bool _signInCancelled = false;
  int _signInAttempt = 0;

  /// `codex login`, headless: it starts a localhost callback, opens the
  /// browser, stores the ChatGPT login in Codex's own files and exits 0.
  @override
  Future<SignInResult> signIn() async {
    if (_underTest) {
      return const SignInResult.failed('Sign-in isn’t available in tests.');
    }
    final bin = await _resolveBinary();
    if (bin == null) return SignInResult.failed(UsageError.codexCliMissing.message);
    cancelSignIn();
    final attempt = ++_signInAttempt;
    _signInCancelled = false;
    Diag.log('sign-in start: codex login (browser)');
    try {
      final proc = _signInProc = await Process.start(
        bin,
        ['login'],
        workingDirectory: _ensureProbeDir(),
        environment: sanitizedChildEnvironment(),
        includeParentEnvironment: false,
      );
      // stdout carries the sign-in URL — drained, never logged.
      final outF = proc.stdout.drain<void>();
      final errF = proc.stderr.transform(utf8.decoder).join();
      var timedOut = false;
      final exit = await proc.exitCode.timeout(_signInTimeout, onTimeout: () {
        timedOut = true;
        proc.kill();
        return -1;
      });
      await outF.timeout(const Duration(seconds: 2), onTimeout: () {});
      final err = await errF.timeout(const Duration(seconds: 2), onTimeout: () => '');
      Diag.log('sign-in done: codex exit=$exit');
      if (attempt != _signInAttempt || _signInCancelled) {
        return SignInResult.cancelled;
      }
      if (exit == 0) return SignInResult.signedIn;
      if (timedOut) {
        return const SignInResult.failed(
            'Sign-in timed out. Try again when you’re ready.');
      }
      final last = err
          .split('\n')
          .map((l) => l.trim())
          .lastWhere((l) => l.isNotEmpty, orElse: () => '');
      return SignInResult.failed(last.isEmpty
          ? 'Sign-in didn’t finish (Codex exited with code $exit). Try again.'
          : 'Sign-in didn’t finish: $last');
    } catch (e) {
      Diag.log('sign-in failed to start: codex — $e');
      return const SignInResult.failed('Couldn’t start Codex’s sign-in.');
    } finally {
      if (attempt == _signInAttempt) _signInProc = null;
    }
  }

  /// `codex login` in a Terminal window, reporting its exit code back through
  /// a side file — the same mechanics as the Claude source's fallback.
  @override
  Future<SignInResult> signInInTerminal() async {
    if (_underTest) {
      return const SignInResult.failed('Sign-in isn’t available in tests.');
    }
    final bin = await _resolveBinary();
    if (bin == null) return SignInResult.failed(UsageError.codexCliMissing.message);
    cancelSignIn();
    final attempt = ++_signInAttempt;
    _signInCancelled = false;
    Directory? dir;
    try {
      dir = await Directory.systemTemp.createTemp('claudebar-codex-sign-in-');
      final script = File('${dir.path}/Sign in to Codex.command');
      final exitCodeFile = File('${dir.path}/exit-code');
      await script.writeAsString(
          signInScript(codex: bin, exitCodeFile: exitCodeFile.path));
      final chmod = await Process.run('/bin/chmod', ['700', script.path]);
      if (chmod.exitCode != 0) {
        return const SignInResult.failed('Couldn’t prepare the Terminal sign-in.');
      }
      final open = await Process.run(
        '/usr/bin/open',
        ['-a', 'Terminal', script.path],
        environment: sanitizedChildEnvironment(),
        includeParentEnvironment: false,
      );
      if (open.exitCode != 0) {
        return const SignInResult.failed('Couldn’t open Terminal.');
      }
      Diag.log('sign-in start: codex login (Terminal)');
      final deadline = DateTime.now().add(_terminalSignInTimeout);
      while (attempt == _signInAttempt && !_signInCancelled) {
        if (await exitCodeFile.exists()) {
          final code = int.tryParse((await exitCodeFile.readAsString()).trim());
          if (code != null) {
            return code == 0
                ? SignInResult.signedIn
                : const SignInResult.failed(
                    'The Terminal sign-in didn’t finish. Try again.');
          }
        }
        if (DateTime.now().isAfter(deadline)) {
          return const SignInResult.failed(
              'Timed out waiting for the Terminal sign-in.');
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      return SignInResult.cancelled;
    } catch (e) {
      Diag.log('sign-in (Terminal) failed: codex — $e');
      return const SignInResult.failed('Couldn’t start the Terminal sign-in.');
    } finally {
      try {
        await dir?.delete(recursive: true);
      } catch (_) {}
    }
  }

  @override
  void cancelSignIn() {
    _signInCancelled = true;
    final proc = _signInProc;
    _signInProc = null;
    if (proc != null) {
      proc.kill();
      Timer(const Duration(seconds: 3), () => proc.kill(ProcessSignal.sigkill));
    }
  }

  @visibleForTesting
  static String signInScript({
    required String codex,
    required String exitCodeFile,
  }) {
    String q(String s) => "'${s.replaceAll("'", r"'\''")}'";
    final done = q(exitCodeFile);
    final part = q('$exitCodeFile.part');
    return '''
#!/bin/zsh
# Written by ClaudeBar: signs the Codex CLI in to ChatGPT, then hands the exit
# code back to ClaudeBar, which refreshes your usage the moment it lands.
report() { print -r -- "\$1" > $part && mv -f $part $done; }
trap 'report 129; exit 129' HUP INT TERM
clear 2>/dev/null
print 'ClaudeBar — signing in to Codex'
print
${q(codex)} login
code=\$?
trap - HUP INT TERM
report \$code
print
if (( code == 0 )); then
  print 'Signed in. ClaudeBar is refreshing your usage — you can close this window.'
else
  print 'Sign-in didn’t finish. Close this window and try again from ClaudeBar.'
fi
exit \$code
''';
  }
}
