import 'package:claude_usage_bar/data/codex_usage_source.dart';
import 'package:claude_usage_bar/models/usage_error.dart';
import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:flutter_test/flutter_test.dart';

/// The `account/rateLimits/read` result captured live from codex-cli
/// 0.178.0-alpha.5 (2026-12-16): weekly window in `primary`, no `secondary`.
Map<String, dynamic> _weeklyOnly() => {
      'ordinaryUsageAllowed': true,
      'rateLimits': {
        'limitId': 'codex',
        'limitName': null,
        'primary': {
          'usedPercent': 11,
          'windowDurationMins': 10080,
          'resetsAt': 1797913455,
        },
        'secondary': null,
        'planType': 'prolite',
      },
      'rateLimitsByLimitId': {
        'codex': {
          'limitId': 'codex',
          'limitName': null,
          'primary': {
            'usedPercent': 11,
            'windowDurationMins': 10080,
            'resetsAt': 1797913455,
          },
          'secondary': null,
          'planType': 'prolite',
        },
      },
    };

Map<String, dynamic> _limit(String id,
        {String? name, Map<String, dynamic>? primary, Map<String, dynamic>? secondary}) =>
    {
      'limitId': id,
      'limitName': name,
      'primary': primary,
      'secondary': secondary,
      'planType': 'plus',
    };

Map<String, dynamic> _slot(num pct, int mins, [int? resets]) => {
      'usedPercent': pct,
      'windowDurationMins': mins,
      'resetsAt': resets,
    };

/// A scripted app-server session: replies in arrival order, with the
/// notifications the real server interleaves.
CodexRpc _rpc({
  Map<String, dynamic>? rateLimits,
  Map<String, dynamic>? rateLimitsError,
  Object? account = const {'type': 'chatgpt', 'planType': 'prolite'},
  bool fail = false,
  List<List<Map<String, dynamic>>>? sent,
}) {
  return (requests) async {
    sent?.add(requests);
    if (fail) return null;
    return [
      {
        'id': 1,
        'result': {'userAgent': 'claudebar/1', 'platformOs': 'macos'},
      },
      {'method': 'remoteControl/status/changed', 'params': {'status': 'disabled'}},
      {'method': 'skills/changed', 'params': {}},
      if (rateLimitsError != null)
        {'id': 2, 'error': rateLimitsError}
      else
        {'id': 2, 'result': rateLimits ?? _weeklyOnly()},
      {'method': 'account/updated', 'params': {'authMode': 'chatgpt'}},
      {
        'id': 3,
        'result': {'account': account, 'requiresOpenaiAuth': true},
      },
    ];
  };
}

void main() {
  final now = DateTime(2026, 12, 16, 12);

  group('parseRateLimits', () {
    test('weekly-only reply is read as Weekly, not Session', () {
      final snap =
          CodexUsageSource.parseRateLimits(_weeklyOnly(), plan: 'Pro Lite', now: now)!;
      expect(snap.provider, UsageProvider.codex);
      expect(snap.session, isNull);
      expect(snap.weekly!.percent, 11);
      expect(snap.weekly!.resetsAt,
          DateTime.fromMillisecondsSinceEpoch(1797913455 * 1000));
      expect(snap.weekly!.length, const Duration(days: 7));
      expect(snap.weekly!.label, 'Weekly · 7d');
      expect(snap.models, isEmpty);
      expect(snap.plan, 'Pro Lite');
      expect(snap.fetchedAt, now);
    });

    test('5h primary + weekly secondary', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimitsByLimitId': {
          'codex': _limit('codex',
              primary: _slot(3, 300, 1794779759),
              secondary: _slot(0, 10080, 1795170373)),
        },
      }, plan: 'Plus', now: now)!;
      expect(snap.session!.percent, 3);
      expect(snap.session!.label, 'Session · 5h');
      expect(snap.session!.length, const Duration(hours: 5));
      expect(snap.weekly!.percent, 0);
    });

    test('slots are classified by duration, not position', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimitsByLimitId': {
          'codex': _limit('codex',
              primary: _slot(40, 10080), secondary: _slot(70, 300)),
        },
      }, plan: 'Plus', now: now)!;
      expect(snap.session!.percent, 70);
      expect(snap.weekly!.percent, 40);
    });

    test('falls back to rateLimits when the by-id map is missing', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimits': _limit('codex', primary: _slot(5, 300)),
      }, plan: 'Plus', now: now)!;
      expect(snap.session!.percent, 5);
    });

    test('another limit id becomes a model row', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimitsByLimitId': {
          'codex': _limit('codex', primary: _slot(10, 10080)),
          'gpt-5-codex-mini':
              _limit('gpt-5-codex-mini', name: 'Mini', primary: _slot(25, 10080)),
        },
      }, plan: 'Plus', now: now)!;
      expect(snap.models, hasLength(1));
      expect(snap.models.single.label, 'Mini · weekly');
      expect(snap.models.single.percent, 25);
    });

    test('an odd window length gets a label from its duration', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimitsByLimitId': {
          'codex': _limit('codex',
              primary: _slot(10, 1440), secondary: _slot(20, 10080)),
        },
      }, plan: 'Plus', now: now)!;
      // A 24h window is the short one here, so it fills the session slot.
      expect(snap.session!.label, '24h window');
      expect(snap.session!.length, const Duration(hours: 24));
    });

    test('percent is clamped to 0–100', () {
      final snap = CodexUsageSource.parseRateLimits({
        'rateLimitsByLimitId': {
          'codex': _limit('codex', primary: _slot(130, 300)),
        },
      }, plan: 'Plus', now: now)!;
      expect(snap.session!.percent, 100);
    });

    test('no usable window → null', () {
      expect(
          CodexUsageSource.parseRateLimits({
            'rateLimitsByLimitId': {'codex': _limit('codex')},
          }, plan: 'Plus', now: now),
          isNull);
      expect(CodexUsageSource.parseRateLimits({}, plan: 'Plus', now: now),
          isNull);
    });
  });

  test('planLabel', () {
    expect(CodexUsageSource.planLabel('prolite'), 'Pro Lite');
    expect(CodexUsageSource.planLabel('plus'), 'Plus');
    expect(CodexUsageSource.planLabel('pro'), 'Pro');
    expect(CodexUsageSource.planLabel('team'), 'Team');
    expect(CodexUsageSource.planLabel(null), 'Codex');
    expect(CodexUsageSource.planLabel(''), 'Codex');
  });

  group('fetch', () {
    test('reads usage through interleaved notifications', () async {
      final sent = <List<Map<String, dynamic>>>[];
      final source =
          CodexUsageSource.withRpc(_rpc(sent: sent), now: () => now);
      final result = await source.fetch();
      expect(result.isOk, isTrue);
      expect(result.snapshot!.weekly!.percent, 11);
      expect(result.snapshot!.plan, 'Pro Lite');
      final methods = sent.single.map((r) => r['method']).toList();
      expect(methods, [
        'initialize',
        'initialized',
        'account/rateLimits/read',
        'account/read',
      ]);
      expect(sent.single.first['params']['clientInfo']['name'], 'claudebar');
    });

    test('signed out → codexNoCredentials', () async {
      final source = CodexUsageSource.withRpc(_rpc(account: null));
      final result = await source.fetch();
      expect(result.error, same(UsageError.codexNoCredentials));
    });

    test('an auth error on the rate-limit call → codexNoCredentials', () async {
      final source = CodexUsageSource.withRpc(_rpc(
        rateLimitsError: {'code': -32600, 'message': 'not logged in: run codex login'},
        account: null,
      ));
      expect((await source.fetch()).error, same(UsageError.codexNoCredentials));
    });

    test('JSON-RPC error while signed in → codexParseFailed', () async {
      final source = CodexUsageSource.withRpc(_rpc(
        rateLimitsError: {'code': -32601, 'message': 'method not found'},
      ));
      expect((await source.fetch()).error, same(UsageError.codexParseFailed));
    });

    test('unreadable reply → codexParseFailed', () async {
      final source = CodexUsageSource.withRpc(
          _rpc(rateLimits: {'unexpected': true}));
      expect((await source.fetch()).error, same(UsageError.codexParseFailed));
    });

    test('no reply while online → codexParseFailed', () async {
      final source = CodexUsageSource.withRpc(_rpc(fail: true),
          hostResolves: () async => true);
      expect((await source.fetch()).error, same(UsageError.codexParseFailed));
    });

    test('no reply while offline → codexNetwork', () async {
      final source = CodexUsageSource.withRpc(_rpc(fail: true),
          hostResolves: () async => false);
      expect((await source.fetch()).error, same(UsageError.codexNetwork));
    });

    test('no runner under test → codexCliMissing, nothing spawned', () async {
      expect((await CodexUsageSource().fetch()).error,
          same(UsageError.codexCliMissing));
    });
  });

  group('decodeLines', () {
    test('keeps JSON objects, skips noise and partial lines', () {
      final msgs = CodexUsageSource.decodeLines(
          'WARN something\n{"id":1,"result":{}}\n\n{"id":2,\n[1,2]\n{"method":"x"}\n');
      expect(msgs, [
        {'id': 1, 'result': {}},
        {'method': 'x'},
      ]);
    });
  });

  // Review finding: an API-key login has no plan windows; it must not read
  // as "Update ClaudeBar?" or as signed out.
  test('an API-key account reads as no plan limits, hidden', () async {
    final src = CodexUsageSource.withRpc((_) async => [
          {
            'id': 2,
            'error': {'code': -32600, 'message': 'authentication required'}
          },
          {
            'id': 3,
            'result': {
              'account': {'type': 'apiKey'}
            }
          },
        ]);
    final r = await src.fetch();
    expect(r.error?.kind, UsageErrorKind.cliMissing);
    expect(r.error, UsageError.codexApiKey);
    expect(r.error!.needsSignIn, isFalse);
  });
}
