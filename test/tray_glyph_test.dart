// The menu-bar ring's color: usage level normally, grey when the reading is
// stale, and blue whenever a ClaudeBar update is waiting.

import 'package:claude_usage_bar/app/tray_glyph.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/ui/tokens.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const t = ClaudeTokens.dark;

  group('trayRingColor', () {
    test('follows the usage level when nothing is pending', () {
      expect(trayRingColor(percent: 10, stale: false, updatePending: false, tokens: t),
          t.accent);
      expect(trayRingColor(percent: 80, stale: false, updatePending: false, tokens: t),
          t.amber);
      expect(trayRingColor(percent: 95, stale: false, updatePending: false, tokens: t),
          t.red);
    });

    test('takes a provider color below the warning levels', () {
      expect(
          trayRingColor(
              percent: 10,
              stale: false,
              updatePending: false,
              tokens: t,
              base: t.codex),
          t.codex);
      expect(
          trayRingColor(
              percent: 80,
              stale: false,
              updatePending: false,
              tokens: t,
              base: t.codex),
          t.amber);
    });

    test('is grey for a stale reading', () {
      expect(trayRingColor(percent: 95, stale: true, updatePending: false, tokens: t),
          t.text3);
    });

    test('turns blue while an update is pending, over level and staleness', () {
      for (final percent in [0.0, 50.0, 80.0, 95.0]) {
        for (final stale in [false, true]) {
          expect(
            trayRingColor(
                percent: percent, stale: stale, updatePending: true, tokens: t),
            t.update,
            reason: 'percent=$percent stale=$stale',
          );
        }
      }
    });

    // The arc only covers the used share — at 0–6% it is a dot or nothing at
    // all — so a blue arc alone would leave a fresh window showing no blue.
    // The track goes blue too, so the WHOLE ring reads blue.
    test('tints the track blue while an update is pending', () {
      for (final dark in [true, false]) {
        final p = dark ? ClaudeTokens.dark : ClaudeTokens.light;
        final normal = trayTrackColor(dark: dark, updatePending: false, tokens: p);
        final pending = trayTrackColor(dark: dark, updatePending: true, tokens: p);
        expect(pending, isNot(normal));
        expect(pending.b, greaterThan(pending.r));
        expect(pending.a, lessThan(1.0), reason: 'track stays lighter than the arc');
      }
    });

    testWidgets('a 0% ring is visibly blue while an update is pending',
        (tester) async {
      await tester.runAsync(() async {
        const t = ClaudeTokens.dark;
        const scale = 4.0;
        final png = await renderTrayGlyph(
          percent: 0,
          scale: scale,
          color: trayRingColor(
              percent: 0, stale: false, updatePending: true, tokens: t),
          track: trayTrackColor(dark: true, updatePending: true, tokens: t),
        );
        final image = await decodeImageFromList(png);
        final bytes = (await image.toByteData())!;
        // A point on the ring: 9pt left of center by the 6pt radius → x=3pt.
        final x = (3 * scale).round(), y = (9 * scale).round();
        final i = (y * image.width + x) * 4;
        final r = bytes.getUint8(i), g = bytes.getUint8(i + 1);
        final b = bytes.getUint8(i + 2), a = bytes.getUint8(i + 3);
        expect(a, greaterThan(0), reason: 'ring pixel is drawn');
        expect(b, greaterThan(r));
        expect(b, greaterThan(g));
      });
    });

  });

  group('windowElapsed', () {
    final now = DateTime(2026, 12, 12, 19, 0);

    test('is the share of the window already gone', () {
      // 3h16m left of 5h → 1h44m gone.
      final f = windowElapsed(
        resetsAt: now.add(const Duration(hours: 3, minutes: 16)),
        length: const Duration(hours: 5),
        now: now,
      );
      expect(f, closeTo(104 / 300, 1e-9));
    });

    test('is null without a reset time — the hand is hidden', () {
      expect(
        windowElapsed(resetsAt: null, length: const Duration(hours: 5), now: now),
        isNull,
      );
    });

    test('clamps past the reset and before the window start', () {
      expect(
        windowElapsed(
            resetsAt: now.subtract(const Duration(minutes: 3)),
            length: const Duration(hours: 5),
            now: now),
        1.0,
      );
      expect(
        windowElapsed(
            resetsAt: now.add(const Duration(hours: 9)),
            length: const Duration(hours: 5),
            now: now),
        0.0,
      );
    });

    test('a window is 5h for the session and 7d for the week', () {
      expect(windowLength(MenuBarMetric.session), const Duration(hours: 5));
      expect(windowLength(MenuBarMetric.weekly), const Duration(days: 7));
    });
  });

  group('renderCompactGlyph', () {
    // Bar on top (where a stats widget puts its "CPU" label), the label below
    // at menu-bar text size. Points: bar centered at y=4.75, text below y≈10.
    const scale = 4.0;
    const fill = Color(0xFFE68A5C);
    const track = Color(0x4DFFFFFF);
    const ink = Color(0xFFFFFFFF);

    Future<CompactGlyph> render({
      double percent = 40,
      double? elapsed,
      String label = '3h16m',
    }) =>
        renderCompactGlyph(
          percent: percent,
          color: fill,
          track: track,
          elapsed: elapsed,
          label: label,
          textColor: ink,
          scale: scale,
        );

    Future<List<int>> rgbaAt(CompactGlyph g, double xPt, double yPt) async {
      final image = await decodeImageFromList(g.png);
      final bytes = (await image.toByteData())!;
      final i = ((yPt * scale).floor() * image.width + (xPt * scale).floor()) * 4;
      return [for (var k = 0; k < 4; k++) bytes.getUint8(i + k)];
    }

    Future<bool> anyInkBelowBar(CompactGlyph g) async {
      final image = await decodeImageFromList(g.png);
      final bytes = (await image.toByteData())!;
      for (var y = (10 * scale).round(); y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          if (bytes.getUint8((y * image.width + x) * 4 + 3) > 0) return true;
        }
      }
      return false;
    }

    testWidgets('is 22pt tall and as wide as its label, with a floor',
        (tester) async {
      await tester.runAsync(() async {
        final long = await render(label: 'Signing in…');
        final short = await render(label: '9m');
        expect(long.height, 22);
        expect(long.width, greaterThan(short.width));
        expect(short.width, greaterThanOrEqualTo(24));
        expect(long.width, long.width.roundToDouble(), reason: 'whole points');
        final image = await decodeImageFromList(long.png);
        expect(image.width, (long.width * scale).round());
        expect(image.height, (22 * scale).round());
      });
    });

    testWidgets('fills the bar from the left by the used share', (tester) async {
      await tester.runAsync(() async {
        final g = await render(percent: 40);
        final left = await rgbaAt(g, 1.5, 4.75);
        expect(left, [0xE6, 0x8A, 0x5C, 0xFF]);
        final right = await rgbaAt(g, g.width - 1.5, 4.75);
        expect(right[3], lessThan(0xFF), reason: 'unused part is the track');
      });
    });

    testWidgets('marks elapsed time with a tick set off by a gap',
        (tester) async {
      await tester.runAsync(() async {
        final g = await render(percent: 0, elapsed: 0.5);
        final mid = g.width / 2;
        final tick = await rgbaAt(g, mid, 4.75);
        expect(tick[3], greaterThan(200));
        expect(tick[0], greaterThan(200), reason: 'tick uses the text color');
        expect((await rgbaAt(g, mid - 1.4, 4.75))[3], 0,
            reason: 'a clear gap keeps the tick legible over the fill');
      });
    });

    testWidgets('draws no tick without a reset time', (tester) async {
      await tester.runAsync(() async {
        final g = await render(percent: 0, elapsed: null);
        final at = await rgbaAt(g, g.width / 2, 4.75);
        expect(at[3], lessThan(200));
      });
    });

    testWidgets('draws the label under the bar', (tester) async {
      await tester.runAsync(() async {
        expect(await anyInkBelowBar(await render(label: '3h16m')), isTrue);
        expect(await anyInkBelowBar(await render(label: '')), isFalse);
      });
    });
  });

  group('palette', () {
    test('uses a blue distinct from every usage color in both palettes', () {
      for (final p in [ClaudeTokens.dark, ClaudeTokens.light]) {
        expect([p.accent, p.amber, p.red, p.text3], isNot(contains(p.update)));
        // Blue-dominant.
        expect(p.update.b, greaterThan(p.update.r));
        expect(p.update.b, greaterThan(p.update.g));
      }
    });
  });
}
