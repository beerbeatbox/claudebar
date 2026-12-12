import '../models/usage_window.dart';
import '../settings/prefs.dart';
import '../state/usage_controller.dart';
import '../ui/format.dart';

/// The status item's title text — the reset countdown beside the ring.
///
/// Signed out outranks the countdown: a kept reading would otherwise sit there
/// in grey, still ticking down, never saying the one thing that fixes it —
/// exactly how an expired Claude Code login went unnoticed. Mid-sign-in it says
/// so, since the popover closes as the browser opens.
///
/// [compact] (the ring-only menu bar) drops the countdown, "Ready" and the
/// loading placeholder — the ring's hand carries the time — but keeps every
/// label that names something to act on: "Sign in", or an error when there is
/// no reading at all.
String menuBarTitle({
  required UsageState state,
  required MenuBarMetric metric,
  required bool compact,
  required bool signingIn,
  DateTime? now,
}) {
  if (state.needsSignIn) {
    return signingIn ? 'Signing in…' : state.error!.menuBarLabel;
  }
  final snapshot = state.snapshot;
  if (snapshot != null) {
    if (compact) return '';
    final window =
        metric == MenuBarMetric.weekly ? snapshot.weekly : snapshot.session;
    // The % lives in the ring, so the title carries just the countdown
    // (variant G). A fresh window has no reset clock yet (it starts on the
    // first request), so show "Ready" instead of a bare "0%"; fall back to
    // the % for the odd case of usage without a parsed reset time.
    final countdown = Fmt.countdownShort(window.resetsAt, now: now);
    if (countdown != null) return countdown;
    return window.percent == 0 ? 'Ready' : Fmt.pct(window.percent);
  }
  if (state.error != null) return state.error!.menuBarLabel;
  return compact ? '' : '--%';
}

/// Hover text for the status item: the selected window's line, e.g.
/// "Session · 5h: 40% · resets in 3h 16m". It is what a compact menu bar
/// offers for the exact time left.
String menuBarToolTip({
  required UsageState state,
  required MenuBarMetric metric,
  DateTime? now,
}) {
  final snapshot = state.snapshot;
  if (snapshot == null) return 'ClaudeBar';
  return windowLine(
    metric == MenuBarMetric.weekly ? snapshot.weekly : snapshot.session,
    now: now,
  );
}

/// One window as a line of text, for the tray menu and the tooltip.
String windowLine(UsageWindow w, {DateTime? now}) {
  final reset = Fmt.resets(w.resetsAt, now: now);
  final base = '${w.label}: ${Fmt.pct(w.percent)}';
  return reset == null ? base : '$base · ${reset.toLowerCase()}';
}
