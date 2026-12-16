import 'package:flutter/widgets.dart';

import '../models/usage_provider.dart';

/// Threshold percentages shared across the menu-bar glyph and the popover
/// meters (design reference §tokens).
const double kWarnThreshold = 75;
const double kCritThreshold = 90;

/// Resolves a 0–100 percentage to its threshold color using [ClaudeTokens].
/// Below the warning threshold it is the provider's own color ([base],
/// Claude's accent by default); amber and red mean the same for everyone.
Color levelColor(double percent, ClaudeTokens t, {Color? base}) {
  if (percent >= kCritThreshold) return t.red;
  if (percent >= kWarnThreshold) return t.amber;
  return base ?? t.accent;
}

/// How a reading is pacing against its window's clock (the time tick).
enum Pace { onTrack, close, over }

/// Points below the clock that already count as [Pace.close].
const double kPaceCloseMargin = 10;

/// Below this much usage the tick never warns: a few minutes into a fresh
/// window, any use at all is "ahead of the clock" and means nothing yet.
const double kPaceMinPercent = 10;

/// [percent] used against [elapsed] (share of the window gone, 0–1): over
/// once usage has caught up with the clock — at this rate the limit comes
/// before the reset — and close within [kPaceCloseMargin] points of it.
Pace pace({required double percent, required double? elapsed}) {
  if (elapsed == null || percent < kPaceMinPercent) return Pace.onTrack;
  final clock = elapsed.clamp(0.0, 1.0) * 100;
  if (percent >= clock) return Pace.over;
  if (percent >= clock - kPaceCloseMargin) return Pace.close;
  return Pace.onTrack;
}

/// The time tick's color: [normal] on track, then the app's own amber and red
/// (the same as the popover's "Near limit" / "At limit soon").
Color paceTickColor({
  required double percent,
  required double? elapsed,
  required Color normal,
  required ClaudeTokens tokens,
}) =>
    switch (pace(percent: percent, elapsed: elapsed)) {
      Pace.onTrack => normal,
      Pace.close => tokens.amber,
      Pace.over => tokens.red,
    };

/// Design tokens for ClaudeBar, mirroring the light/dark palettes in
/// `claudebar-design-reference.html`. Pulled from context via [of].
class ClaudeTokens {
  final Color cardBg;
  final Color cardBorder;
  final Color text1;
  final Color text2;
  final Color text3;
  final Color track;
  final Color hairline;
  final Color accent;
  final Color amber;
  final Color red;

  /// "A ClaudeBar update is waiting" — the menu-bar ring turns this color.
  /// macOS system blue: well clear of the orange/amber/red usage levels.
  final Color update;

  /// Codex's color — teal, well clear of Claude's clay and of amber/red.
  final Color codex;

  const ClaudeTokens({
    required this.cardBg,
    required this.cardBorder,
    required this.text1,
    required this.text2,
    required this.text3,
    required this.track,
    required this.hairline,
    required this.accent,
    required this.amber,
    required this.red,
    required this.update,
    required this.codex,
  });

  /// The color that marks [provider]'s usage at a normal level.
  Color providerColor(UsageProvider provider) => switch (provider) {
        UsageProvider.claude => accent,
        UsageProvider.codex => codex,
      };

  // Both palettes use a near-opaque card fill (~93%). A fully transparent fill
  // let the native NSVisualEffectView take on whatever sat behind the window —
  // a dark desktop crushed the light card to mid-grey, a bright one washed the
  // dark card out — wrecking text contrast either way. A firm surface keeps the
  // card legible on ANY background; secondary/tertiary inks and hairlines are
  // also strengthened to clear WCAG AA.
  static const ClaudeTokens dark = ClaudeTokens(
    cardBg: Color(0xED1E1E23),
    cardBorder: Color(0x33FFFFFF),
    text1: Color(0xF2FFFFFF),
    text2: Color(0xA6FFFFFF),
    text3: Color(0x8CFFFFFF),
    track: Color(0x33FFFFFF),
    hairline: Color(0x2EFFFFFF),
    accent: Color(0xFFE68A5C),
    amber: Color(0xFFF0B43C),
    red: Color(0xFFF2645F),
    update: Color(0xFF0A84FF),
    codex: Color(0xFF4FC7B0),
  );

  // Near-opaque (~93%) for the same reason as dark (see above): a firm light
  // surface keeps black ink readable on any background, instead of letting a
  // dark desktop pull the card down to a muddy mid-grey.
  static const ClaudeTokens light = ClaudeTokens(
    cardBg: Color(0xEDF7F7F9),
    cardBorder: Color(0x26000000),
    text1: Color(0xF2000000),
    text2: Color(0xA6000000),
    text3: Color(0x8C000000),
    track: Color(0x2E000000),
    hairline: Color(0x24000000),
    accent: Color(0xFFB84E2A),
    amber: Color(0xFF9C6A0C),
    red: Color(0xFFC42A30),
    update: Color(0xFF007AFF),
    codex: Color(0xFF0F7A66),
  );

  static ClaudeTokens of(BuildContext context) {
    final brightness = MediaQuery.platformBrightnessOf(context);
    return brightness == Brightness.dark ? dark : light;
  }
}
