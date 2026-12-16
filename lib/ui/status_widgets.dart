import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/usage_error.dart';
import '../models/usage_provider.dart';
import '../state/sign_in_controller.dart';
import 'tokens.dart';

// Status pieces shared by the popover's provider cards: the offline row,
// status card, sign-in card, action buttons and the loading line.

class OfflineRow extends StatelessWidget {
  final ClaudeTokens t;
  final String message;

  const OfflineRow({
    super.key,required this.t, required this.message});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: t.text3, shape: BoxShape.circle),
          ),
          const SizedBox(width: 9),
          Text(message, style: TextStyle(fontSize: 12, color: t.text2)),
        ],
      ),
    );
  }
}

/// A status card: amber dot (or [leading]) + heading, a body line, and an
/// optional row of [actions].
class StatusBody extends StatelessWidget {
  final String title;
  final String message;
  final ClaudeTokens t;

  /// Replaces the amber dot, e.g. with a spinner while waiting.
  final Widget? leading;
  final List<Widget> actions;

  const StatusBody({
    super.key,
    required this.title,
    required this.message,
    required this.t,
    this.leading,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, top: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 10,
                height: 10,
                child: Center(
                  child: leading ??
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: t.amber,
                          shape: BoxShape.circle,
                        ),
                      ),
                ),
              ),
              // 10 + 7 keeps the heading where the old 8pt dot + 9 put it.
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: t.text1,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            message,
            style: TextStyle(fontSize: 12, height: 1.45, color: t.text2),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: actions),
          ],
        ],
      ),
    );
  }
}

/// The signed-out card: what happened and a one-click way back — "Sign in…"
/// runs the CLI's browser sign-in headless, "Use Terminal" the same sign-in
/// in a Terminal window — then, while one runs, what to finish and a Cancel.
/// Either way usage refreshes by itself the moment the sign-in lands.
class SignInBlock extends ConsumerWidget {
  /// The usage error that brought the card up; null in the moment between a
  /// sign-in starting and the next probe.
  final UsageError? error;
  final ClaudeTokens t;

  /// Whose CLI to sign in.
  final UsageProvider provider;

  const SignInBlock({
    super.key,
    required this.error,
    required this.t,
    this.provider = UsageProvider.claude,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final signIn = ref.watch(signInControllerFamily(provider));
    final controller = ref.read(signInControllerFamily(provider).notifier);

    final Widget body;
    if (signIn.inProgress) {
      final inTerminal = signIn.phase == SignInPhase.terminal;
      body = StatusBody(
        t: t,
        leading: SizedBox(
          width: 10,
          height: 10,
          child: CircularProgressIndicator(strokeWidth: 1.5, color: t.text3),
        ),
        title: 'Waiting for sign-in…',
        message: inTerminal
            ? 'A Terminal window is open — finish signing in there, and '
                'ClaudeBar refreshes on its own.'
            // The headless flow can't take a pasted code (the page offers one
            // only if its hand-back to the CLI fails), so point at the route
            // that can — one tap away below.
            : 'Your browser should be open — finish signing in there, and '
                'ClaudeBar refreshes on its own. Asked to paste a code? Use '
                'Terminal instead.',
        actions: [
          ActionBtn(label: 'Cancel', onTap: controller.cancel, t: t),
          if (!inTerminal)
            ActionBtn(
              label: 'Use Terminal',
              onTap: () => controller.signIn(terminal: true),
              t: t,
            ),
        ],
      );
    } else {
      final failure = signIn.error;
      final shown = error ??
          (provider == UsageProvider.claude
              ? UsageError.noCredentials
              : UsageError.codexNoCredentials);
      body = StatusBody(
        t: t,
        title: shown.title,
        message: failure ?? shown.message,
        actions: [
          ActionBtn(
            label: failure == null ? 'Sign in…' : 'Try again',
            primary: true,
            onTap: controller.signIn,
            t: t,
          ),
          ActionBtn(
            label: 'Use Terminal',
            onTap: () => controller.signIn(terminal: true),
            t: t,
          ),
        ],
      );
    }
    return body;
  }
}

/// A compact text button for a status card's actions: accent-tinted for the
/// primary one, plain for the rest (same hover/press feel as [_FootBtn]).
class ActionBtn extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final bool primary;
  final ClaudeTokens t;

  const ActionBtn({
    super.key,
    required this.label,
    required this.onTap,
    required this.t,
    this.primary = false,
  });

  @override
  State<ActionBtn> createState() => ActionBtnState();
}

class ActionBtnState extends State<ActionBtn> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final Color fg;
    final Color bg;
    if (widget.primary) {
      fg = t.accent;
      bg = t.accent.withValues(alpha: _pressed ? 0.30 : (_hover ? 0.22 : 0.15));
    } else {
      fg = _hover ? t.text1 : t.text2;
      bg = _pressed ? t.track : (_hover ? t.hairline : const Color(0x00000000));
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: widget.primary ? FontWeight.w600 : FontWeight.w500,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }
}

class LoadingBody extends StatelessWidget {
  final ClaudeTokens t;
  const LoadingBody({
    super.key,required this.t});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: t.text3),
          ),
          const SizedBox(width: 10),
          Text(
            'Reading usage…',
            style: TextStyle(fontSize: 12, color: t.text2),
          ),
        ],
      ),
    );
  }
}
