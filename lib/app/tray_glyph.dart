import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../settings/prefs.dart';
import '../ui/tokens.dart';

/// How long a usage window runs, reset to reset.
Duration windowLength(MenuBarMetric metric) => metric == MenuBarMetric.weekly
    ? const Duration(days: 7)
    : const Duration(hours: 5);

/// Share (0–1) of the window already gone — where the compact ring's hand
/// points, clockwise from 12. Null without a reset time (a fresh "Ready"
/// window): no hand then, rather than one parked at 12 looking stuck.
double? windowElapsed({
  required DateTime? resetsAt,
  required Duration length,
  required DateTime now,
}) {
  if (resetsAt == null) return null;
  final left = resetsAt.difference(now).inSeconds / length.inSeconds;
  return (1 - left).clamp(0.0, 1.0).toDouble();
}

/// The ring's color. A waiting ClaudeBar update wins over everything, so it
/// can't be missed — the "Update Available…" menu item alone sat unseen until
/// someone happened to open the menu. Otherwise grey for a stale reading, else
/// the usage level (accent / amber / red).
Color trayRingColor({
  required double percent,
  required bool stale,
  required bool updatePending,
  required ClaudeTokens tokens,
}) {
  if (updatePending) return tokens.update;
  if (stale) return tokens.text3;
  return levelColor(percent, tokens);
}

/// The ring's unfilled track. The arc only covers the used share — a dot at a
/// few percent, nothing at all at 0% — so while an update is waiting the track
/// goes blue as well, making the whole ring read blue. It stays translucent so
/// the arc still shows how much is used.
Color trayTrackColor({
  required bool dark,
  required bool updatePending,
  required ClaudeTokens tokens,
}) {
  if (updatePending) return tokens.update.withValues(alpha: 0.45);
  // The menu bar sits over the wallpaper, so the track needs a touch more
  // contrast than the in-popover token.
  return dark ? const Color(0x4DFFFFFF) : const Color(0x33000000);
}

/// Renders the menu-bar status glyph to PNG bytes — a small ring gauge whose
/// arc tracks the selected usage window, matching variant G ("Ring +
/// countdown") in claudebarbarmockups.html.
///
/// tray_manager's Dart `setIcon` only loads bundled assets, so the glyph is
/// drawn at runtime and handed to the native side as base64 (see TrayController).
Future<Uint8List> renderTrayGlyph({
  required double percent,
  required Color color,
  required Color track,
  double scale = 3,
  double? hand,
  Color handColor = const Color(0xFFFFFFFF),
}) async {
  // Logical 18×18pt icon; the ring is 16pt across including its stroke
  // (r=6 + 2.6pt stroke), centered — same proportions as the mockup's SVG.
  const double box = 18;
  const double radius = 6;
  const double stroke = 2.6;
  const center = Offset(box / 2, box / 2);

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);

  canvas.drawCircle(
    center,
    radius,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = track,
  );

  final sweep = 2 * math.pi * (percent.clamp(0, 100) / 100);
  if (sweep > 0.01) {
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2, // start at 12 o'clock, like the mockup's rotate(-90)
      sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = color,
    );
  }

  // Compact menu bar: a clock hand from the center, sweeping clockwise from
  // 12 as the window runs out. Usage arc ahead of the hand = burning faster
  // than time. No tick at 12 — the arc's rounded start already marks it.
  if (hand != null) {
    const handLength = 3.6;
    final angle = -math.pi / 2 + 2 * math.pi * hand.clamp(0.0, 1.0);
    final tip = center +
        Offset(math.cos(angle) * handLength, math.sin(angle) * handLength);
    final paint = Paint()
      ..color = handColor
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(center, tip, paint);
    canvas.drawCircle(center, 0.95, Paint()..color = handColor);
  }

  final picture = recorder.endRecording();
  final side = (box * scale).round();
  final image = await picture.toImage(side, side);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}
