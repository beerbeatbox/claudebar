import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tray_manager/tray_manager.dart';

import '../models/usage_provider.dart';
import '../settings/prefs.dart';
import '../state/sign_in_controller.dart';
import '../state/usage_controller.dart';
import '../ui/format.dart';
import '../ui/tokens.dart';
import 'diag.dart';
import 'popover_window.dart';
import 'tray_glyph.dart';
import 'tray_text.dart';
import 'updater.dart';

/// Drives the menu-bar status item: a ring gauge for the usage % with the
/// reset countdown as its title, plus a context menu, reacting to changes in
/// the shared [UsageController] (spec §4, Phase 1).
class TrayController with TrayListener {
  TrayController({required this.container, required this.popover});

  final ProviderContainer container;
  final PopoverWindow popover;

  /// tray_manager only creates the NSStatusItem inside `setIcon`; the rest of
  /// the API (setTitle/setContextMenu) is a silent no-op until that happens.
  /// We drive the icon directly through the channel so we can hand it a
  /// runtime-rendered glyph (base64) instead of a bundled asset.
  static const MethodChannel _trayChannel = MethodChannel('tray_manager');

  /// Native pushes 'recover' here when macOS is liable to have dropped the
  /// status item: a display-topology change (external monitor connect/disconnect,
  /// dock/undock, resolution change) OR sleep/wake. macOS 26 routinely detaches
  /// menu-bar items on those events and leaves them invisible until the status
  /// item is recreated — see the sibling app CodexBar's issues #1077/#1088 for
  /// the same failure mode.
  static const MethodChannel _recoveryChannel = MethodChannel('claudebar/tray');

  Timer? _countdownTimer;

  /// Coalesces a burst of display-change events into a single recovery, once
  /// the topology has settled.
  Timer? _recoverDebounce;

  /// Guards against overlapping recoveries (a display burst and the periodic
  /// self-heal could otherwise run at once).
  bool _recovering = false;

  /// Mirrors a diagnostic line to debugPrint AND to native os_log, so the
  /// recovery flow is visible in Console.app even in release builds, where
  /// debugPrint is stripped.
  void _diag(String msg) => Diag.log(msg);

  Future<void> init() async {
    trayManager.addListener(this);
    _recoveryChannel.setMethodCallHandler(_onRecoveryCall);
    await _rebuild();

    // Re-render whenever usage, the chosen metric, a pending update, or a
    // running sign-in changes.
    container.listen(usageControllerProvider, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(settingsProvider, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(pendingUpdateProvider, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(signInControllerProvider, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(_codexUsage, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(_codexSignIn, (_, __) => _rebuild(), fireImmediately: false);
    container.listen(codexVisibleProvider, (_, __) => _rebuild(), fireImmediately: false);

    // The title carries a minute-granular reset countdown, so tick it along
    // between refreshes (design mockup variant G: ring + "2h14m"). The tick
    // also self-heals the status item if macOS has silently dropped it.
    _countdownTimer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
  }

  static final _codexUsage = usageControllerFamily(UsageProvider.codex);
  static final _codexSignIn = signInControllerFamily(UsageProvider.codex);

  Future<void> _rebuild() async {
    final claude = container.read(usageControllerProvider);
    final settings = container.read(settingsProvider);
    final claudeHidden = container.read(claudeHiddenProvider);
    if (container.read(codexVisibleProvider) && !claudeHidden) {
      await _rebuildDual(claude, settings);
      return;
    }
    // One provider: Claude, or Codex alone on a Mac without Claude Code.
    final provider = claudeHidden ? UsageProvider.codex : UsageProvider.claude;
    final state = claudeHidden ? container.read(_codexUsage) : claude;
    final metric = claudeHidden ? settings.codexMetric : settings.metric;
    final label = menuBarTitle(
      state: state,
      metric: metric,
      signingIn: container.read(signInControllerFamily(provider)).inProgress,
    );
    final compact = settings.compactMenuBar;
    await _updateGlyph(state, metric,
        provider: provider, compactLabel: compact ? label : null);
    // Compact mode draws the label into the glyph, under the bar. Setting the
    // title also has tray_manager re-fit its click area to the item.
    await trayManager.setTitle(compact ? '' : label);
    await trayManager.setToolTip(menuBarToolTip(state: state, metric: metric));
    await trayManager.setContextMenu(_menu(claude));
  }

  /// Both providers at once: the two-row glyph, no title (the countdowns are
  /// in the glyph), and a two-line tooltip.
  Future<void> _rebuildDual(UsageState claude, Settings settings) async {
    final codex = container.read(_codexUsage);
    final dark = WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    final t = dark ? ClaudeTokens.dark : ClaudeTokens.light;
    final updatePending = container.read(pendingUpdateProvider) != null;
    final now = DateTime.now();

    DualRow row(UsageProvider p, UsageState s, MenuBarMetric metric,
        bool signingIn) {
      final w = s.snapshot?.windowFor(weekly: metric == MenuBarMetric.weekly);
      final percent = w?.percent ?? 0;
      final elapsed = windowElapsed(
        resetsAt: w?.resetsAt,
        length: w?.length ?? windowLength(metric),
        now: now,
      );
      return DualRow(
        provider: p,
        percent: percent,
        color: trayRowColor(
          percent: percent,
          stale: s.snapshot?.stale ?? false,
          base: t.providerColor(p),
          tokens: t,
        ),
        elapsed: elapsed,
        tick: paceTickColor(
            percent: percent, elapsed: elapsed, normal: t.text1, tokens: t),
        label: menuBarTitle(
            state: s, metric: metric, signingIn: signingIn, now: now),
      );
    }

    final glyph = await renderDualGlyph(
      top: row(UsageProvider.claude, claude, settings.metric,
          container.read(signInControllerProvider).inProgress),
      bottom: row(UsageProvider.codex, codex, settings.codexMetric,
          container.read(_codexSignIn).inProgress),
      track: trayTrackColor(dark: dark, updatePending: updatePending, tokens: t),
      textColor: t.text1,
      showLogos: settings.showLogos,
    );
    await _setIcon(glyph.png, glyph.height.round());
    await _setIconSize(glyph);
    await trayManager.setTitle('');
    await trayManager.setToolTip(dualToolTip(
      claude: claude,
      codex: codex,
      claudeMetric: settings.metric,
      codexMetric: settings.codexMetric,
      now: now,
    ));
    await trayManager.setContextMenu(_menu(claude));
  }

  /// Minute tick: keep the status item alive, then refresh its countdown. If
  /// macOS has silently dropped the item (a Control Center eviction when the
  /// menu bar is full, with no display event to catch), recreate it instead.
  Future<void> _tick() async {
    // The usage controller's own watchdog is the primary auto-refresh driver;
    // this second nudge costs nothing (it no-ops until the interval is up) and
    // means a tick that survived App Nap also pulls the reading forward.
    container.read(usageControllerProvider.notifier).refreshIfDue();
    container.read(_codexUsage.notifier).refreshIfDue();
    if (!_recovering && await _trayMissing()) {
      await _recover('self-heal');
    } else {
      await _rebuild();
    }
  }

  Future<dynamic> _onRecoveryCall(MethodCall call) async {
    if (call.method == 'recover') {
      final args = call.arguments;
      final force = args is Map && args['force'] == true;
      _recoverDebounce?.cancel();
      if (force) {
        // Explicit user reopen (clicked the app again because the icon is gone).
        // _trayMissing can't see a force-hidden / evicted item — macOS keeps its
        // bounds valid — so the conditional path below would wrongly skip. The
        // user has told us it's gone, so recreate unconditionally; only a tiny
        // settle delay, since there's no display burst to coalesce here.
        _recoverDebounce = Timer(
          const Duration(milliseconds: 200),
          () => _recover('reopen'),
        );
      } else {
        // Recreating the NSStatusItem gives it a fresh menu-bar slot, and
        // menu-bar managers (Ice, Bartender) treat that new item as unmanaged
        // and tuck it into their hidden section — which looked exactly like "the
        // icon vanished after unlock". So DON'T recreate on every wake/unlock;
        // only recreate when the item is genuinely gone. When it's still there
        // (the common case) leave it untouched so it keeps the position the
        // user/Ice gave it. The system is mid-flux right after the event, so let
        // it settle first.
        _recoverDebounce = Timer(
          const Duration(milliseconds: 800),
          () => _recoverIfMissing('display/wake'),
        );
      }
    }
    return null;
  }

  /// Event-driven recovery: recreate only when the status item is actually
  /// missing, so a present item is never needlessly rebuilt (which would reset
  /// its position and trip menu-bar managers into hiding it).
  Future<void> _recoverIfMissing(String reason) async {
    if (_recovering) return;
    if (await _trayMissing()) {
      await _recover(reason);
    } else {
      _diag('recover($reason) skipped: item present, leaving position intact');
    }
  }

  /// Rebuilds the status item from scratch. Re-pushing the icon is not enough
  /// once macOS has detached the item from a screen, so tear it down and
  /// recreate it (setIcon re-creates the NSStatusItem), then verify it actually
  /// landed — macOS can still leave it detached, so retry a few times with
  /// backoff (mirrors CodexBar v0.28.0's settle-and-retry recovery).
  Future<void> _recover(String reason) async {
    if (_recovering) return;
    _recovering = true;
    _diag('recover($reason) start');
    try {
      for (var attempt = 0; attempt < 4; attempt++) {
        if (attempt > 0) {
          await Future.delayed(Duration(milliseconds: 500 * attempt));
        }
        try {
          await trayManager.destroy();
          await _rebuild();
        } catch (e) {
          _diag('recover($reason) attempt $attempt error: $e');
          continue;
        }
        // NOTE: _trayMissing can't see a force-hidden item (macOS keeps its
        // bounds valid), so "missing=false" here does NOT prove the icon is
        // visible — the os_log trail tells us whether recreate actually worked.
        final missing = await _trayMissing();
        _diag('recover($reason) attempt $attempt: missing=$missing');
        if (!missing) return;
      }
      _diag('recover($reason): still missing after retries');
    } finally {
      _recovering = false;
    }
  }

  /// True when the status item has no on-screen presence — no bounds, or a
  /// collapsed (~zero) width — which is how a detached/evicted item reports.
  Future<bool> _trayMissing() async {
    try {
      final bounds = await trayManager.getBounds();
      return bounds == null || bounds.width <= 1;
    } catch (_) {
      return true;
    }
  }

  /// Draws the status-item image for the selected window and installs it:
  /// normally the ring gauge (design mockup variant G — "Ring + countdown"),
  /// with the countdown as the title; in compact mode ([compactLabel] given) a
  /// usage bar with a time tick over the label (see renderCompactGlyph).
  Future<void> _updateGlyph(
    UsageState state,
    MenuBarMetric metric, {
    required UsageProvider provider,
    required String? compactLabel,
  }) async {
    final dark = WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    final t = dark ? ClaudeTokens.dark : ClaudeTokens.light;
    final snapshot = state.snapshot;
    final stale = snapshot?.stale ?? false;
    // Falls back to the window a provider has (Codex can be weekly-only).
    final window = snapshot?.windowFor(weekly: metric == MenuBarMetric.weekly);
    final percent = window?.percent ?? 0;

    // A waiting ClaudeBar update turns the gauge blue (see trayRingColor).
    final updatePending = container.read(pendingUpdateProvider) != null;
    final color = trayRingColor(
      percent: percent,
      stale: stale,
      updatePending: updatePending,
      tokens: t,
      // Claude keeps the accent it always had; Codex alone is teal.
      base: provider == UsageProvider.claude ? null : t.providerColor(provider),
    );
    final track = trayTrackColor(
      dark: dark,
      updatePending: updatePending,
      tokens: t,
    );

    if (compactLabel == null) {
      final png = await renderTrayGlyph(
        percent: percent,
        color: color,
        track: track,
      );
      await _setIcon(png, 18);
      return;
    }

    final elapsed = windowElapsed(
      resetsAt: window?.resetsAt,
      length: window?.length ?? windowLength(metric),
      now: DateTime.now(),
    );
    final glyph = await renderCompactGlyph(
      percent: percent,
      color: color,
      track: track,
      elapsed: elapsed,
      label: compactLabel,
      textColor: t.text1,
      tickColor: paceTickColor(
          percent: percent, elapsed: elapsed, normal: t.text1, tokens: t),
    );
    // tray_manager only makes square icons; widen it natively afterwards.
    await _setIcon(glyph.png, glyph.height.round());
    await _setIconSize(glyph);
  }

  Future<void> _setIconSize(CompactGlyph glyph) async {
    try {
      final found =
          await _recoveryChannel.invokeMethod<bool>('setIconSize', <String, dynamic>{
        'width': glyph.width,
        'height': glyph.height,
      });
      if (found != true) Diag.log('setIconSize: no status-bar button found');
    } catch (e) {
      Diag.log('setIconSize failed: $e');
    }
  }

  Future<void> _setIcon(Uint8List png, int size) =>
      _trayChannel.invokeMethod('setIcon', <String, dynamic>{
        'id': 'glyph',
        'base64Icon': base64Encode(png),
        'isTemplate': false,
        'iconPosition': 'left',
        'iconSize': size,
        'iconPath': '',
      });

  Menu _menu(UsageState state) {
    final items = <MenuItem>[];
    final snapshot = state.snapshot;
    // A Codex-only Mac gets no Claude lines (see claudeHiddenProvider).
    final claudeHidden = container.read(claudeHiddenProvider);

    if (claudeHidden) {
      // Nothing for Claude.
    } else if (snapshot != null) {
      for (final window in [snapshot.session, snapshot.weekly]) {
        if (window != null) items.add(_readonly(windowLine(window)));
      }
      for (final window in snapshot.models) {
        items.add(_readonly(windowLine(window)));
      }
      items.add(MenuItem.separator());
      items.add(_readonly('Plan: ${snapshot.plan}'));
      if (snapshot.stale) {
        final reason = state.error?.staleReason ?? 'Offline';
        items.add(_readonly('$reason — last sync ${Fmt.updated(snapshot.fetchedAt).substring(8)}'));
      }
    } else if (state.error != null) {
      items.add(_readonly(state.error!.title));
    } else {
      items.add(_readonly('Loading…'));
    }

    // Signed out: the fix is one click away, right here in the menu.
    if (!claudeHidden) _signInItems(items, UsageProvider.claude, state);

    // Codex, when it's switched on and has a reading (same rule as its card).
    final codex = container.read(_codexUsage);
    if (container.read(codexVisibleProvider)) {
      if (!claudeHidden) items.add(MenuItem.separator());
      final cs = codex.snapshot;
      if (cs != null) {
        for (final w in [cs.session, cs.weekly, ...cs.models]) {
          if (w != null) items.add(_readonly('Codex ${windowLine(w)}'));
        }
        items.add(_readonly('Codex plan: ${cs.plan}'));
        if (cs.stale) {
          items.add(_readonly(
              '${codex.error?.staleReason ?? 'Offline'} — last sync ${Fmt.updated(cs.fetchedAt).substring(8)}'));
        }
      } else if (codex.error != null) {
        items.add(_readonly(codex.error!.title));
      }
      _signInItems(items, UsageProvider.codex, codex);
    }

    items.add(MenuItem.separator());
    items.add(MenuItem(key: 'open', label: 'Open ClaudeBar'));
    items.add(MenuItem(key: 'refresh', label: 'Refresh'));
    // A scheduled Sparkle check that found an update never pops UI on its own
    // (gentle reminders — see UpdaterChannel); it surfaces here instead, and
    // the click brings the already-found update into focus.
    final pendingUpdate = container.read(pendingUpdateProvider);
    if (pendingUpdate != null) {
      items.add(MenuItem(
        key: 'install-update',
        label: 'Update Available ($pendingUpdate)…',
      ));
    } else {
      items.add(MenuItem(key: 'check-updates', label: 'Check for Updates…'));
    }
    items.add(MenuItem.separator());
    items.add(MenuItem(key: 'quit', label: 'Quit ClaudeBar'));

    return Menu(items: items);
  }

  MenuItem _readonly(String label) => MenuItem(label: label, disabled: true);

  /// "Sign in to …" for a signed-out CLI, or the progress + Cancel of one
  /// already running.
  void _signInItems(List<MenuItem> items, UsageProvider p, UsageState state) {
    final signIn = container.read(signInControllerFamily(p));
    final suffix = p == UsageProvider.claude ? '' : '-${p.name}';
    if (signIn.inProgress) {
      items.add(_readonly(signIn.phase == SignInPhase.terminal
          ? 'Signing in to ${p.cliName} — finish in Terminal…'
          : 'Signing in to ${p.cliName} — finish in your browser…'));
      items.add(MenuItem(key: 'cancel-sign-in$suffix', label: 'Cancel Sign-in'));
    } else if (state.needsSignIn) {
      items.add(MenuItem(key: 'sign-in$suffix', label: 'Sign in to ${p.cliName}…'));
    }
  }

  // ---- TrayListener ----

  @override
  void onTrayIconMouseDown() {
    // Opening the popover is the moment the numbers are actually read, so make
    // sure they aren't a stale leftover from a suspended timer.
    container
        .read(usageControllerProvider.notifier)
        .refreshIfDue(userLooking: true);
    container.read(_codexUsage.notifier).refreshIfDue(userLooking: true);
    popover.toggle();
  }

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        container
            .read(usageControllerProvider.notifier)
            .refreshIfDue(userLooking: true);
        container.read(_codexUsage.notifier).refreshIfDue(userLooking: true);
        popover.show();
        break;
      case 'refresh':
        container.read(usageControllerProvider.notifier).refresh();
        container.read(_codexUsage.notifier).refresh();
        break;
      case 'sign-in':
        // The CLI opens the browser itself; no popover needed (it would hide
        // the moment the browser takes focus anyway).
        container.read(signInControllerProvider.notifier).signIn();
        break;
      case 'cancel-sign-in':
        container.read(signInControllerProvider.notifier).cancel();
        break;
      case 'sign-in-codex':
        container.read(_codexSignIn.notifier).signIn();
        break;
      case 'cancel-sign-in-codex':
        container.read(_codexSignIn.notifier).cancel();
        break;
      case 'check-updates':
        // User-initiated: Sparkle activates the app so its dialog surfaces even
        // though ClaudeBar is an LSUIElement (menu-bar) app — fine here, the
        // user asked. Feed URL and start() ran in main() before the tray exists.
        AppUpdater.checkForUpdates();
        break;
      case 'install-update':
        AppUpdater.showPendingUpdate();
        break;
      case 'quit':
        _quit();
        break;
    }
  }

  Future<void> _quit() async {
    _countdownTimer?.cancel();
    _recoverDebounce?.cancel();
    // exit() doesn't take child processes with it: a headless `auth login`
    // would linger, still holding its localhost callback port.
    container.read(cliUsageSourceProvider).cancelSignIn();
    container.read(codexUsageSourceProvider).cancelSignIn();
    await trayManager.destroy();
    exit(0);
  }
}
