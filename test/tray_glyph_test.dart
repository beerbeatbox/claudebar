// The menu-bar ring's color: usage level normally, grey when the reading is
// stale, and blue whenever a ClaudeBar update is waiting.

import 'package:claude_usage_bar/app/tray_glyph.dart';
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
