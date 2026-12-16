import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/usage_provider.dart';
import '../models/usage_window.dart';
import '../settings/prefs.dart';
import '../state/sign_in_controller.dart';
import '../state/usage_controller.dart';
import 'format.dart';
import 'plan_badge.dart';
import 'provider_logo.dart';
import 'status_widgets.dart';
import 'tokens.dart';

/// One provider's usage in the popover: a card tinted with the provider's
/// color, its plan, one hero number (the window its menu-bar row shows) and
/// the other windows as slim rows — each bar with a tick for time gone.
class ProviderCard extends ConsumerWidget {
  const ProviderCard({super.key, required this.provider});

  final UsageProvider provider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ClaudeTokens.of(context);
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final base = t.providerColor(provider);
    final state = ref.watch(usageControllerFamily(provider));
    final signingIn = ref.watch(
        signInControllerFamily(provider).select((s) => s.inProgress));
    final metric = ref.watch(settingsProvider.select((s) =>
        provider == UsageProvider.claude ? s.metric : s.codexMetric));

    final snapshot = state.snapshot;
    final error = state.error;
    final showSignIn = state.needsSignIn || signingIn;
    final hero = snapshot?.windowFor(weekly: metric == MenuBarMetric.weekly);
    final rows = <UsageWindow>[
      if (snapshot != null)
        for (final w in [snapshot.session, snapshot.weekly, ...snapshot.models])
          if (w != null && !identical(w, hero)) w,
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
      decoration: BoxDecoration(
        color: base.withValues(alpha: dark ? 0.08 : 0.07),
        border: Border.all(color: base.withValues(alpha: 0.28), width: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ProviderLogo(provider: provider, color: t.text1, size: 12),
              const SizedBox(width: 6),
              Text(
                provider.displayName,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: t.text1,
                ),
              ),
              const Spacer(),
              if (snapshot != null) PlanBadge(plan: snapshot.plan, color: base),
            ],
          ),
          const SizedBox(height: 10),
          if (showSignIn) ...[
            SignInBlock(error: error, t: t, provider: provider),
            if (snapshot != null) const SizedBox(height: 10),
          ],
          if (snapshot == null && !showSignIn && state.loading)
            LoadingBody(t: t)
          else if (snapshot == null && !showSignIn && error != null)
            StatusBody(title: error.title, message: error.message, t: t)
          else if (snapshot != null && hero != null) ...[
            if (snapshot.stale && error != null && !showSignIn)
              OfflineRow(t: t, message: '${error.staleReason} — showing last sync'),
            _Hero(
              window: hero,
              base: base,
              stale: snapshot.stale,
              fetchedAt: snapshot.fetchedAt,
            ),
            for (final w in rows) _Row(window: w, base: base, stale: snapshot.stale),
          ],
        ],
      ),
    );
  }
}

/// The card's featured window: label, big percent, reset (or "Near limit")
/// and a 6pt bar.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.window,
    required this.base,
    required this.stale,
    required this.fetchedAt,
  });

  final UsageWindow window;
  final Color base;
  final bool stale;
  final DateTime fetchedAt;

  @override
  Widget build(BuildContext context) {
    final t = ClaudeTokens.of(context);
    final color = stale ? t.text3 : levelColor(window.percent, t, base: base);
    final reset = stale ? Fmt.asOf(fetchedAt) : Fmt.resets(window.resetsAt);
    // Said in words too, not by color alone.
    final flag = stale
        ? null
        : window.percent >= kCritThreshold
            ? 'At limit soon'
            : window.percent >= kWarnThreshold
                ? 'Near limit'
                : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              Fmt.pct(window.percent),
              style: TextStyle(
                fontSize: 30,
                height: 1.0,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.5,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const Spacer(),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  window.label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                    color: t.text2,
                  ),
                ),
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(children: [
                    if (flag != null)
                      TextSpan(
                        text: reset == null ? flag : '$flag · ',
                        style: TextStyle(color: color, fontWeight: FontWeight.w600),
                      ),
                    if (reset != null) TextSpan(text: reset),
                  ]),
                  style: TextStyle(fontSize: 11, color: t.text3),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 8),
        TickBar(
          percent: window.percent,
          color: color,
          track: t.track,
          elapsed: stale ? null : _elapsed(window),
          height: 6,
        ),
      ],
    );
  }
}

/// A secondary window: label, slim bar with tick, percent.
class _Row extends StatelessWidget {
  const _Row({required this.window, required this.base, required this.stale});

  final UsageWindow window;
  final Color base;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final t = ClaudeTokens.of(context);
    final color = stale ? t.text3 : levelColor(window.percent, t, base: base);
    final warn = !stale && window.percent >= kWarnThreshold;
    return Padding(
      padding: const EdgeInsets.only(top: 9),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            child: Text(
              window.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: t.text2, letterSpacing: 0.2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TickBar(
              percent: window.percent,
              color: color,
              track: t.track,
              elapsed: stale ? null : _elapsed(window),
              height: 4,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 32,
            child: Text(
              Fmt.pct(window.percent),
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12,
                color: warn ? color : t.text1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

double? _elapsed(UsageWindow w) {
  final reset = w.resetsAt;
  final length = w.length;
  if (reset == null || length == null) return null;
  final left = reset.difference(DateTime.now()).inSeconds / length.inSeconds;
  return (1 - left).clamp(0.0, 1.0).toDouble();
}

/// A rounded usage bar filled by [percent], with an optional tick for the
/// share of the window already gone — the same tick as the menu bar's.
class TickBar extends StatelessWidget {
  const TickBar({
    super.key,
    required this.percent,
    required this.color,
    required this.track,
    required this.elapsed,
    this.height = 6,
  });

  final double percent;
  final Color color;
  final Color track;
  final double? elapsed;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = ClaudeTokens.of(context);
    return SizedBox(
      height: height + 4,
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth;
        final e = elapsed;
        return Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: Stack(children: [
                Container(height: height, width: w, color: track),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 350),
                  curve: Curves.easeOutCubic,
                  height: height,
                  width: w * (percent.clamp(0, 100) / 100),
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ]),
            ),
            if (e != null) ...[
              // A gap of card color either side keeps the tick readable
              // over the fill.
              Positioned(
                left: (w * e).clamp(1.0, w - 1.0) - 1.75,
                width: 3.5,
                height: height,
                child: ColoredBox(color: t.cardBg),
              ),
              Positioned(
                left: (w * e).clamp(1.0, w - 1.0) - 0.75,
                top: 0,
                bottom: 0,
                child: Container(
                  key: const Key('pace-tick'),
                  width: 1.5,
                  decoration: BoxDecoration(
                    color: paceTickColor(
                        percent: percent, elapsed: e, normal: t.text1, tokens: t),
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ],
          ],
        );
      }),
    );
  }
}
