// The time tick's color tells the pace: the text color while usage trails the
// clock, amber when it's within 10 points of it, red once it has caught up or
// passed it (at this rate the limit comes before the reset).

import 'package:claude_usage_bar/ui/provider_card.dart';
import 'package:claude_usage_bar/ui/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('pace', () {
    test('trails the clock by more than 10 points: on track', () {
      expect(pace(percent: 24, elapsed: 0.41), Pace.onTrack);
      expect(pace(percent: 30.9, elapsed: 0.41), Pace.onTrack);
    });

    test('within 10 points below the clock: close', () {
      expect(pace(percent: 31, elapsed: 0.41), Pace.close);
      expect(pace(percent: 40.9, elapsed: 0.41), Pace.close);
    });

    test('at or past the clock: over', () {
      expect(pace(percent: 41, elapsed: 0.41), Pace.over);
      expect(pace(percent: 52, elapsed: 0.41), Pace.over);
    });

    test('under 10% used never warns, however early in the window', () {
      expect(pace(percent: 9.9, elapsed: 0.02), Pace.onTrack);
      expect(pace(percent: 10, elapsed: 0.02), Pace.over);
    });

    test('no clock, no pace', () {
      expect(pace(percent: 95, elapsed: null), Pace.onTrack);
    });
  });

  group('paceTickColor', () {
    for (final t in [ClaudeTokens.dark, ClaudeTokens.light]) {
      test('uses the app colors (${t == ClaudeTokens.dark ? 'dark' : 'light'})',
          () {
        Color c(double p) =>
            paceTickColor(percent: p, elapsed: 0.41, normal: t.text1, tokens: t);
        expect(c(24), t.text1);
        expect(c(35), t.amber);
        expect(c(52), t.red);
      });
    }
  });

  group('TickBar', () {
    // Tests run with a light platform brightness, so the light tokens apply.
    const t = ClaudeTokens.light;

    Future<Color> tickColor(WidgetTester tester, double percent) async {
      await tester.pumpWidget(MaterialApp(
        home: Material(
          child: SizedBox(
            width: 200,
            child: TickBar(
              percent: percent,
              color: t.accent,
              track: t.track,
              elapsed: 0.41,
            ),
          ),
        ),
      ));
      final tick = tester.widget<Container>(find.byKey(const Key('pace-tick')));
      return (tick.decoration! as BoxDecoration).color!;
    }

    testWidgets('the popover tick follows the pace too', (tester) async {
      expect(await tickColor(tester, 24), t.text1);
      expect(await tickColor(tester, 35), t.amber);
      expect(await tickColor(tester, 52), t.red);
    });
  });
}
