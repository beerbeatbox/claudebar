import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/usage_error.dart';
import '../models/usage_snapshot.dart';
import '../models/usage_provider.dart';
import '../state/usage_controller.dart';
import 'format.dart';
import 'provider_card.dart';
import 'settings_panel.dart';
import 'tokens.dart';

/// The popover root — the translucent card with the up-arrow, switching
/// between the usage view, status states, and settings (design reference).
class Popover extends ConsumerStatefulWidget {
  final VoidCallback onQuit;

  /// Arrow-centre distance from the window's right edge, driven by the window
  /// positioner so the arrow tracks the status item.
  final ValueListenable<double> arrowFromRight;

  const Popover({
    super.key,
    required this.onQuit,
    required this.arrowFromRight,
  });

  @override
  ConsumerState<Popover> createState() => _PopoverState();
}

class _PopoverState extends ConsumerState<Popover> {
  bool _showSettings = false;

  @override
  Widget build(BuildContext context) {
    final t = ClaudeTokens.of(context);

    // No fill colour here on purpose: the side/bottom gutter must stay
    // hit-transparent so a tap there falls through to the dismiss layer behind
    // the popover. Only the card itself (the GestureDetector below) swallows
    // taps — clicking anywhere outside the card frame closes the popover.
    return Padding(
      // Side/bottom padding must outrun the shadow: the 36-blur shadow stays
      // visible for ~2 sigma (~42pt) past the card edge, plus the 18pt
      // downward offset at the bottom — anything tighter clips the fade into
      // a hard rectangle. Top is 0 so the arrow tip touches the window's top
      // edge, which the positioner pins right under the menu bar.
      padding: const EdgeInsets.fromLTRB(40, 0, 40, 64),
      child: GestureDetector(
        // Opaque so the whole card frame swallows taps (keeping the popover
        // open), while the inner buttons still win their own taps. Empty.
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: ValueListenableBuilder<double>(
          valueListenable: widget.arrowFromRight,
          builder:
              (context, fromRight, child) => CustomPaint(
                painter: _BubblePainter(
                  color: t.cardBg,
                  border: t.cardBorder,
                  // fromRight measures from the window edge; the painter works
                  // in card coordinates, inside the 40pt transparent gutter.
                  arrowCenterFromRight: fromRight - 40,
                ),
                child: child,
              ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, _kArrowHeight + 16, 18, 14),
            child:
                _showSettings
                    ? SettingsPanel(
                      onBack: () => setState(() => _showSettings = false),
                      onQuit: widget.onQuit,
                    )
                    : _UsageView(
                      onSettings: () => setState(() => _showSettings = true),
                    ),
          ),
        ),
      ),
    );
  }
}

class _UsageView extends ConsumerWidget {
  final VoidCallback onSettings;

  const _UsageView({required this.onSettings});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ClaudeTokens.of(context);
    // Codex only once it has a reading — on a Mac without Codex, or with a
    // ChatGPT app whose Codex was never signed in, the popover looks exactly
    // as it would without Codex support at all. Claude steps aside only on a
    // Codex-only Mac (see claudeHiddenProvider).
    final showCodex = ref.watch(codexVisibleProvider);
    final showClaude = !ref.watch(claudeHiddenProvider);
    // The footer stamp follows whichever provider leads the popover.
    final lead = showClaude
        ? ref.watch(usageControllerProvider)
        : ref.watch(usageControllerFamily(UsageProvider.codex));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'ClaudeBar',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.13,
            color: t.text1,
          ),
        ),
        const SizedBox(height: 12),
        if (showClaude) const ProviderCard(provider: UsageProvider.claude),
        if (showClaude && showCodex) const SizedBox(height: 8),
        if (showCodex) const ProviderCard(provider: UsageProvider.codex),

        // Footer.
        Divider(color: t.hairline, height: 24, thickness: 0.5),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _footerStamp(lead.snapshot, lead.error),
              style: TextStyle(
                fontSize: 11,
                color: t.text3,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            _FootBtn(icon: Icons.settings_outlined, onTap: onSettings, t: t),
          ],
        ),
      ],
    );
  }

  String _footerStamp(UsageSnapshot? snapshot, UsageError? error) {
    if (snapshot != null) return Fmt.updated(snapshot.fetchedAt);
    if (error != null) return 'Not synced';
    return '';
  }
}

class _FootBtn extends StatefulWidget {
  final IconData icon;
  final VoidCallback onTap;
  final ClaudeTokens t;

  const _FootBtn({required this.icon, required this.onTap, required this.t});

  @override
  State<_FootBtn> createState() => _FootBtnState();
}

class _FootBtnState extends State<_FootBtn> {
  bool _pressed = false;
  bool _hover = false;

  /// Quick clicks fire tap-down and tap-up within a few ms — too fast for the
  /// pressed visual to register. Hold it on screen briefly before releasing.
  void _release() {
    Future.delayed(const Duration(milliseconds: 130), () {
      if (mounted) setState(() => _pressed = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final color = _hover ? t.text1 : t.text2;
    final bg =
        _pressed ? t.track : (_hover ? t.hairline : const Color(0x00000000));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => _release(),
        onTapCancel: _release,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed ? 0.9 : 1.0,
          duration: const Duration(milliseconds: 90),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: bg,
            ),
            child: Icon(widget.icon, size: 14, color: color),
          ),
        ),
      ),
    );
  }
}

/// Height of the up-pointing arrow above the card's top edge.
const double _kArrowHeight = 8;

/// Half-width of the arrow at its base.
const double _kArrowHalfWidth = 9;

/// Paints the card and its up-pointing arrow as one continuous path — single
/// fill, single hairline stroke, single shadow — so no seam can appear where
/// they meet. The arrow centre is [arrowCenterFromRight] from the card's
/// right edge, kept under the status item by the window positioner.
class _BubblePainter extends CustomPainter {
  final Color color;
  final Color border;
  final double arrowCenterFromRight;

  const _BubblePainter({
    required this.color,
    required this.border,
    required this.arrowCenterFromRight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final path = _bubblePath(size);

    // The card fill is translucent (native blur shows through it), so the
    // shadows must be clipped to OUTSIDE the bubble — drawn underneath they
    // would darken the glass instead of the desktop around it.
    canvas.save();
    canvas.clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Rect.fromLTRB(-60, -60, size.width + 60, size.height + 80)),
        path,
      ),
    );
    canvas.drawPath(
      path.shift(const Offset(0, 18)),
      Paint()
        ..color = const Color(0x73000000)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma(36)),
    );
    canvas.drawPath(
      path.shift(const Offset(0, 2)),
      Paint()
        ..color = const Color(0x40000000)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, _sigma(8)),
    );
    canvas.restore();

    canvas.drawPath(path, Paint()..color = color);
    canvas.drawPath(
      path,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5,
    );
  }

  Path _bubblePath(Size size) {
    const r = Radius.circular(14);
    const top = _kArrowHeight;
    final w = size.width;
    final h = size.height;
    final cx = w - arrowCenterFromRight;

    return Path()
      ..moveTo(14, top)
      ..lineTo(cx - _kArrowHalfWidth, top)
      // Slightly rounded tip instead of a sharp point.
      ..lineTo(cx - 1.5, 1.33)
      ..quadraticBezierTo(cx, 0, cx + 1.5, 1.33)
      ..lineTo(cx + _kArrowHalfWidth, top)
      ..lineTo(w - 14, top)
      ..arcToPoint(Offset(w, top + 14), radius: r)
      ..lineTo(w, h - 14)
      ..arcToPoint(Offset(w - 14, h), radius: r)
      ..lineTo(14, h)
      ..arcToPoint(Offset(0, h - 14), radius: r)
      ..lineTo(0, top + 14)
      ..arcToPoint(const Offset(14, top), radius: r)
      ..close();
  }

  /// Matches BoxShadow's blur-radius-to-sigma conversion so the shadow looks
  /// identical to the previous DecoratedBox version.
  static double _sigma(double blurRadius) => blurRadius * 0.57735 + 0.5;

  @override
  bool shouldRepaint(_BubblePainter old) =>
      old.color != color ||
      old.border != border ||
      old.arrowCenterFromRight != arrowCenterFromRight;
}
