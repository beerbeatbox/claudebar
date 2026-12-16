// The real Claude and ChatGPT (OpenAI) marks, monochrome, scaled into the box
// they're given.

import 'package:claude_usage_bar/models/usage_provider.dart';
import 'package:claude_usage_bar/ui/provider_logo.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final p in UsageProvider.values) {
    test('${p.name} mark fills its box and stays inside it', () {
      const box = Rect.fromLTWH(10, 20, 9, 9);
      final b = providerLogoPath(p, box).getBounds();
      expect(b.left, greaterThanOrEqualTo(box.left - 0.01));
      expect(b.top, greaterThanOrEqualTo(box.top - 0.01));
      expect(b.right, lessThanOrEqualTo(box.right + 0.01));
      expect(b.bottom, lessThanOrEqualTo(box.bottom + 0.01));
      expect(b.width, greaterThan(box.width * 0.9));
      expect(b.height, greaterThan(box.height * 0.9));
    });
  }

  test('the Claude spark leaves its center solid; the OpenAI knot is open',
      () {
    const box = Rect.fromLTWH(0, 0, 24, 24);
    expect(providerLogoPath(UsageProvider.claude, box).contains(box.center),
        isTrue);
    expect(providerLogoPath(UsageProvider.codex, box).contains(box.center),
        isFalse,
        reason: 'the knot has a hexagonal hole in the middle');
  });
}
