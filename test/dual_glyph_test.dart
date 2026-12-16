// The two-row menu-bar glyph shown when Codex has a reading: Claude's row
// over Codex's, each logo · usage bar with time tick · countdown.

import 'package:claude_usage_bar/app/tray_glyph.dart';
import 'package:claude_usage_bar/app/tray_text.dart';
import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:claude_usage_bar/models/usage_snapshot.dart';
import 'package:claude_usage_bar/models/usage_window.dart';
import 'package:claude_usage_bar/settings/prefs.dart';
import 'package:claude_usage_bar/state/usage_controller.dart';
import 'package:claude_usage_bar/ui/tokens.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const t = ClaudeTokens.dark;

  group('provider colors', () {
    test('Codex is teal in both themes', () {
      expect(ClaudeTokens.dark.codex, const Color(0xFF4FC7B0));
      expect(ClaudeTokens.light.codex, const Color(0xFF0F7A66));
      expect(t.providerColor(UsageProvider.codex), t.codex);
      expect(t.providerColor(UsageProvider.claude), t.accent);
    });

    test('warning levels override the provider color', () {
      expect(levelColor(10, t, base: t.codex), t.codex);
      expect(levelColor(80, t, base: t.codex), t.amber);
      expect(levelColor(95, t, base: t.codex), t.red);
      expect(levelColor(10, t), t.accent, reason: 'Claude default unchanged');
    });

    test('a row is grey when its reading is stale', () {
      expect(trayRowColor(percent: 95, stale: true, base: t.codex, tokens: t),
          t.text3);
      expect(trayRowColor(percent: 20, stale: false, base: t.codex, tokens: t),
          t.codex);
    });
  });

  group('renderDualGlyph', () {
    const scale = 4.0;
    const ink = Color(0xFFFFFFFF);
    const track = Color(0x4DFFFFFF);
    const top = Color(0xFFE68A5C);
    const bottom = Color(0xFF4FC7B0);

    Future<CompactGlyph> render({
      double topPct = 40,
      double bottomPct = 40,
      double? topElapsed,
      double? bottomElapsed,
      String topLabel = '3h16m',
      String bottomLabel = '5d4h',
      Color? bottomTick,
      bool showLogos = true,
    }) =>
        renderDualGlyph(
          top: DualRow(
            provider: UsageProvider.claude,
            percent: topPct,
            color: top,
            elapsed: topElapsed,
            label: topLabel,
          ),
          bottom: DualRow(
            provider: UsageProvider.codex,
            percent: bottomPct,
            color: bottom,
            elapsed: bottomElapsed,
            label: bottomLabel,
            tick: bottomTick,
          ),
          track: track,
          textColor: ink,
          scale: scale,
          showLogos: showLogos,
        );

    Future<List<int>> rgbaAt(CompactGlyph g, double xPt, double yPt) async {
      final image = await decodeImageFromList(g.png);
      final bytes = (await image.toByteData())!;
      final i = ((yPt * scale).floor() * image.width + (xPt * scale).floor()) * 4;
      return [for (var k = 0; k < 4; k++) bytes.getUint8(i + k)];
    }

    testWidgets('is 22pt tall with whole-point width and a floor',
        (tester) async {
      await tester.runAsync(() async {
        final g = await render();
        expect(g.height, 22);
        expect(g.width, greaterThanOrEqualTo(72));
        expect(g.width, g.width.roundToDouble());
        final long = await render(topLabel: 'Signing in…');
        expect(long.width, greaterThan(g.width));
        final image = await decodeImageFromList(g.png);
        expect(image.width, (g.width * scale).round());
        expect(image.height, (22 * scale).round());
      });
    });

    testWidgets('top row is Claude, bottom row is Codex', (tester) async {
      await tester.runAsync(() async {
        final g = await render();
        expect(await rgbaAt(g, 13.5, 5.5), [0xE6, 0x8A, 0x5C, 0xFF]);
        expect(await rgbaAt(g, 13.5, 16.5), [0x4F, 0xC7, 0xB0, 0xFF]);
        final unused = await rgbaAt(g, 40.5, 16.5);
        expect(unused[3], lessThan(0xFF), reason: 'past the fill is track');
      });
    });

    testWidgets('each bar carries its own time tick', (tester) async {
      await tester.runAsync(() async {
        final g = await render(topPct: 0, bottomPct: 0, bottomElapsed: 0.5);
        final x = 12 + 30 * 0.5;
        final tick = await rgbaAt(g, x, 16.5);
        expect(tick[3], greaterThan(200));
        expect(tick[0], greaterThan(200), reason: 'tick uses the text color');
        expect((await rgbaAt(g, x - 1.4, 16.5))[3], 0,
            reason: 'a clear gap around the tick');
        expect((await rgbaAt(g, x, 5.5))[0], lessThan(200),
            reason: 'no tick on the top row without elapsed time');
      });
    });

    testWidgets('a row\'s tick takes its pace color', (tester) async {
      await tester.runAsync(() async {
        const red = Color(0xFFF2645F);
        final g = await render(
            topPct: 0, bottomPct: 60, bottomElapsed: 0.5, bottomTick: red);
        final tick = await rgbaAt(g, 12 + 30 * 0.5, 16.5);
        expect(tick, [0xF2, 0x64, 0x5F, 0xFF]);
      });
    });

    testWidgets('without logos the bars start at the left edge',
        (tester) async {
      await tester.runAsync(() async {
        final withLogos = await render();
        final bare = await render(showLogos: false);
        expect(bare.width, lessThan(withLogos.width));
        expect(await rgbaAt(bare, 1.5, 5.5), [0xE6, 0x8A, 0x5C, 0xFF],
            reason: 'Claude fill where the logo used to be');
        expect(await rgbaAt(bare, 1.5, 16.5), [0x4F, 0xC7, 0xB0, 0xFF]);
      });
    });

    testWidgets('draws a logo at the start of each row', (tester) async {
      await tester.runAsync(() async {
        final g = await render();
        final image = await decodeImageFromList(g.png);
        final bytes = (await image.toByteData())!;
        bool inkIn(double y0, double y1) {
          for (var y = (y0 * scale).round(); y < (y1 * scale).round(); y++) {
            for (var x = 0; x < (9 * scale).round(); x++) {
              if (bytes.getUint8((y * image.width + x) * 4 + 3) > 0) return true;
            }
          }
          return false;
        }

        expect(inkIn(1, 10), isTrue, reason: 'Claude logo');
        expect(inkIn(12, 21), isTrue, reason: 'Codex logo');
      });
    });
  });

  test('dualToolTip has one line per provider', () {
    final now = DateTime(2026, 12, 16, 12);
    UsageState reading(UsageProvider p, double pct) => UsageState(
          snapshot: UsageSnapshot(
            provider: p,
            session: UsageWindow(
                percent: pct,
                resetsAt: now.add(const Duration(hours: 3, minutes: 16)),
                label: 'Session · 5h'),
            weekly: UsageWindow(
                percent: 11,
                resetsAt: now.add(const Duration(days: 5, hours: 4)),
                label: 'Weekly · 7d'),
            plan: 'Max',
            fetchedAt: now,
          ),
        );
    final tip = dualToolTip(
      claude: reading(UsageProvider.claude, 40),
      codex: reading(UsageProvider.codex, 7),
      claudeMetric: MenuBarMetric.session,
      codexMetric: MenuBarMetric.weekly,
      now: now,
    );
    final lines = tip.split('\n');
    expect(lines, hasLength(2));
    expect(lines[0], 'Claude — Session · 5h: 40% · resets in 3h 16m');
    expect(lines[1], startsWith('Codex — Weekly · 7d: 11% · resets '));
  });
}
