import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../models/usage_provider.dart';
import '../settings/prefs.dart';
import '../ui/provider_logo.dart';
import '../ui/tokens.dart';

/// How long a usage window runs, reset to reset.
Duration windowLength(MenuBarMetric metric) => metric == MenuBarMetric.weekly
    ? const Duration(days: 7)
    : const Duration(hours: 5);

/// Share (0–1) of the window already gone — where the compact bar's time tick
/// sits. Null without a reset time (a fresh "Ready" window): no tick then,
/// rather than one parked at the start looking stuck.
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
  Color? base,
}) {
  if (updatePending) return tokens.update;
  if (stale) return tokens.text3;
  return levelColor(percent, tokens, base: base);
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

  final picture = recorder.endRecording();
  final side = (box * scale).round();
  final image = await picture.toImage(side, side);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

/// A rendered compact glyph and its size in points — wider than tall, so the
/// native side has to be told both (tray_manager only sizes square icons).
class CompactGlyph {
  const CompactGlyph({
    required this.png,
    required this.width,
    required this.height,
  });

  final Uint8List png;
  final double width;
  final double height;
}

/// Renders the compact menu-bar glyph: a usage bar on top and [label] (the
/// countdown, "Ready", "Sign in"…) below it — laid out like a menu-bar stats
/// widget (small "CPU" caption over a "12%" value), with the bar in the
/// caption's place and the label at menu-bar text size, so the two sit level.
///
/// The bar fills from the left by [percent]; a tick in [textColor] marks the
/// share of the window already gone ([elapsed], see windowElapsed). Fill past
/// the tick = burning faster than time; [tickColor] (see paceTickColor) says
/// so in amber/red. A clear gap either side keeps the tick
/// readable over the fill on any menu-bar background.
Future<CompactGlyph> renderCompactGlyph({
  required double percent,
  required Color color,
  required Color track,
  required double? elapsed,
  required String label,
  required Color textColor,
  Color? tickColor,
  double scale = 3,
  String fontFamily = '.AppleSystemUIFont',
}) async {
  // Points. Measured against a stats widget in the real menu bar (22pt tall
  // icon, centered): caption caps span y≈2.3–7.3, value caps y≈10.1–19.3 at
  // 13pt — so the bar is centered at 4.75 and the label's baseline is 19.25.
  const double height = 22;
  const double minWidth = 24;
  const double fontSize = 13;
  const double baseline = 19.25;
  const double barMid = 4.75;
  const double barHeight = 4;
  const double inset = 0.5;

  final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
    fontFamily: fontFamily,
    fontSize: fontSize,
    fontWeight: FontWeight.w500,
  ))
    ..pushStyle(ui.TextStyle(
      color: textColor,
      fontFamily: fontFamily,
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
      // Even-width digits: the glyph doesn't twitch as the minutes tick.
      fontFeatures: const [FontFeature.tabularFigures()],
    ))
    ..addText(label);
  final paragraph = builder.build()
    ..layout(const ui.ParagraphConstraints(width: double.infinity));
  final textWidth = paragraph.maxIntrinsicWidth;
  paragraph.layout(ui.ParagraphConstraints(width: textWidth.ceilToDouble() + 1));

  final width = math.max(minWidth, textWidth).ceilToDouble();

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);

  final bar = Rect.fromLTRB(
    inset,
    barMid - barHeight / 2,
    width - inset,
    barMid + barHeight / 2,
  );
  final barShape = RRect.fromRectAndRadius(bar, const Radius.circular(barHeight / 2));
  canvas.drawRRect(barShape, Paint()..color = track);

  final used = percent.clamp(0, 100) / 100;
  if (used > 0) {
    canvas.save();
    canvas.clipRRect(barShape);
    canvas.drawRect(
      Rect.fromLTWH(bar.left, bar.top, bar.width * used, bar.height),
      Paint()..color = color,
    );
    canvas.restore();
  }

  if (elapsed != null) {
    const tickHalf = 0.75;
    const gapHalf = 1.75;
    const overhang = 1.5;
    final x = (bar.left + bar.width * elapsed.clamp(0.0, 1.0))
        .clamp(bar.left + tickHalf, bar.right - tickHalf)
        .toDouble();
    canvas.drawRect(
      Rect.fromLTRB(x - gapHalf, 0, x + gapHalf, bar.bottom + overhang + 0.5),
      Paint()..blendMode = BlendMode.clear,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(
          x - tickHalf,
          bar.top - overhang,
          x + tickHalf,
          bar.bottom + overhang,
        ),
        const Radius.circular(tickHalf),
      ),
      Paint()..color = tickColor ?? textColor,
    );
  }

  canvas.drawParagraph(
    paragraph,
    Offset((width - textWidth) / 2, baseline - paragraph.alphabeticBaseline),
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (width * scale).round(),
    (height * scale).round(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return CompactGlyph(
    png: data!.buffer.asUint8List(),
    width: width,
    height: height,
  );
}

/// A row's bar color in the two-row glyph: the provider's own color at a
/// normal level, amber/red near the limit, grey for a stale reading. (A
/// pending update tints the tracks instead — see [trayTrackColor].)
Color trayRowColor({
  required double percent,
  required bool stale,
  required Color base,
  required ClaudeTokens tokens,
}) {
  if (stale) return tokens.text3;
  return levelColor(percent, tokens, base: base);
}

/// One row of the two-row glyph.
class DualRow {
  const DualRow({
    required this.provider,
    required this.percent,
    required this.color,
    required this.elapsed,
    required this.label,
    this.tick,
  });

  final UsageProvider provider;
  final double percent;
  final Color color;

  /// Share of the window gone (see [windowElapsed]); null = no tick.
  final double? elapsed;

  /// The countdown (or "Ready", "Sign in"…), right-aligned.
  final String label;

  /// The time tick's color (see paceTickColor); null = the text color.
  final Color? tick;
}

/// Renders the two-row menu-bar glyph shown while Codex has a reading:
/// [top] (Claude) over [bottom] (Codex), each row a logo, a usage bar with
/// the compact glyph's time tick, and a small countdown — both providers at
/// a glance in about the width of the ring and its title.
Future<CompactGlyph> renderDualGlyph({
  required DualRow top,
  required DualRow bottom,
  required Color track,
  required Color textColor,
  bool showLogos = true,
  double scale = 3,
  String fontFamily = '.AppleSystemUIFont',
}) async {
  // Points. The 22pt icon splits into two 11pt rows. Without logos the bars
  // move to the left edge and the glyph narrows by the logo's column.
  const double height = 22;
  final double minWidth = showLogos ? 72 : 60;
  const double fontSize = 9;
  const double logoSize = 9;
  final double barLeft = showLogos ? 12 : 0;
  const double barWidth = 30;
  const double barHeight = 4;
  const double labelGap = 4;
  const rowMid = [5.5, 16.5];

  ui.Paragraph paragraph(String text) {
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
      fontFamily: fontFamily,
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
    ))
      ..pushStyle(ui.TextStyle(
        color: textColor,
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
      ))
      ..addText(text);
    final p = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    p.layout(ui.ParagraphConstraints(width: p.maxIntrinsicWidth.ceilToDouble() + 1));
    return p;
  }

  final rows = [top, bottom];
  final labels = [for (final r in rows) paragraph(r.label)];
  final labelWidth =
      labels.map((p) => p.maxIntrinsicWidth).reduce(math.max);
  final width =
      math.max(minWidth, barLeft + barWidth + labelGap + labelWidth).ceilToDouble();

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale);

  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final mid = rowMid[i];

    if (showLogos) {
      paintProviderLogo(
        canvas,
        row.provider,
        Rect.fromLTWH(0, mid - logoSize / 2, logoSize, logoSize),
        textColor,
      );
    }

    final bar = Rect.fromLTWH(barLeft, mid - barHeight / 2, barWidth, barHeight);
    final barShape =
        RRect.fromRectAndRadius(bar, const Radius.circular(barHeight / 2));
    canvas.drawRRect(barShape, Paint()..color = track);
    final used = row.percent.clamp(0, 100) / 100;
    if (used > 0) {
      canvas.save();
      canvas.clipRRect(barShape);
      canvas.drawRect(
        Rect.fromLTWH(bar.left, bar.top, bar.width * used, bar.height),
        Paint()..color = row.color,
      );
      canvas.restore();
    }

    final elapsed = row.elapsed;
    if (elapsed != null) {
      // Same tick as the compact glyph: a text-colored line set off from the
      // fill by a cleared gap either side.
      const tickHalf = 0.75;
      const gapHalf = 1.75;
      const overhang = 1.5;
      final x = (bar.left + bar.width * elapsed.clamp(0.0, 1.0))
          .clamp(bar.left + tickHalf, bar.right - tickHalf)
          .toDouble();
      canvas.drawRect(
        Rect.fromLTRB(x - gapHalf, bar.top - overhang - 0.5, x + gapHalf,
            bar.bottom + overhang + 0.5),
        Paint()..blendMode = BlendMode.clear,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
              x - tickHalf, bar.top - overhang, x + tickHalf, bar.bottom + overhang),
          const Radius.circular(tickHalf),
        ),
        Paint()..color = row.tick ?? textColor,
      );
    }

    final label = labels[i];
    canvas.drawParagraph(
      label,
      Offset(width - label.maxIntrinsicWidth, mid - label.height / 2),
    );
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (width * scale).round(),
    (height * scale).round(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return CompactGlyph(
    png: data!.buffer.asUint8List(),
    width: width,
    height: height,
  );
}
