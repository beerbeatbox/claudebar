import '../models/usage_provider.dart';
import '../models/usage_window.dart';
import '../settings/prefs.dart';
import '../state/usage_controller.dart';
import '../ui/format.dart';

/// The status item's label — the reset countdown. Normally the title beside
/// the ring; in compact mode it is drawn into the glyph under the usage bar
/// (see renderCompactGlyph) and the title stays empty.
///
/// Signed out outranks the countdown: a kept reading would otherwise sit there
/// in grey, still ticking down, never saying the one thing that fixes it —
/// exactly how an expired Claude Code login went unnoticed. Mid-sign-in it says
/// so, since the popover closes as the browser opens.
String menuBarTitle({
  required UsageState state,
  required MenuBarMetric metric,
  required bool signingIn,
  DateTime? now,
}) {
  if (state.needsSignIn) {
    return signingIn ? 'Signing in…' : state.error!.menuBarLabel;
  }
  final window =
      state.snapshot?.windowFor(weekly: metric == MenuBarMetric.weekly);
  if (window != null) {
    // The % lives in the ring, so the title carries just the countdown
    // (variant G). A fresh window has no reset clock yet (it starts on the
    // first request), so show "Ready" instead of a bare "0%"; fall back to
    // the % for the odd case of usage without a parsed reset time.
    final countdown = Fmt.countdownShort(window.resetsAt, now: now);
    if (countdown != null) return countdown;
    return window.percent == 0 ? 'Ready' : Fmt.pct(window.percent);
  }
  if (state.error != null) return state.error!.menuBarLabel;
  return '--%';
}

/// Hover text for the status item: the selected window's line, e.g.
/// "Session · 5h: 40% · resets in 3h 16m" — the exact percent, which the
/// compact bar only shows as a length.
String menuBarToolTip({
  required UsageState state,
  required MenuBarMetric metric,
  DateTime? now,
}) {
  final snapshot = state.snapshot;
  if (snapshot == null) return 'ClaudeBar';
  final window = snapshot.windowFor(weekly: metric == MenuBarMetric.weekly);
  if (window == null) return 'ClaudeBar';
  return windowLine(window, now: now);
}

/// One window as a line of text, for the tray menu and the tooltip.
String windowLine(UsageWindow w, {DateTime? now}) {
  final reset = Fmt.resets(w.resetsAt, now: now);
  final base = '${w.label}: ${Fmt.pct(w.percent)}';
  return reset == null ? base : '$base · ${reset.toLowerCase()}';
}

/// Hover text while both providers show: one line each, e.g.
/// "Claude — Session · 5h: 40% · resets in 3h 16m".
String dualToolTip({
  required UsageState claude,
  required UsageState codex,
  required MenuBarMetric claudeMetric,
  required MenuBarMetric codexMetric,
  DateTime? now,
}) {
  String line(UsageProvider p, UsageState s, MenuBarMetric metric) {
    final w = s.snapshot?.windowFor(weekly: metric == MenuBarMetric.weekly);
    if (w == null) return '${p.displayName} — ${s.error?.staleReason ?? 'no reading'}';
    return '${p.displayName} — ${windowLine(w, now: now)}';
  }

  return [
    line(UsageProvider.claude, claude, claudeMetric),
    line(UsageProvider.codex, codex, codexMetric),
  ].join('\n');
}
