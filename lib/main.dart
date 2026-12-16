import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'app/measure_size.dart';
import 'app/popover_window.dart';
import 'app/tray_controller.dart';
import 'app/updater.dart';
import 'models/usage_provider.dart';
import 'settings/prefs.dart';
import 'state/usage_controller.dart';
import 'ui/popover_panel.dart';

late final PopoverWindow _popover;
late final ProviderContainer _container;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();

  final container = _container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
    ],
  );

  // In-app auto-update (Sparkle, driven natively by UpdaterChannel with gentle
  // reminders — see MainFlutterWindow.swift for why the auto_updater plugin
  // was dropped). Configure before start(): the stable or beta appcast per the
  // user's opt-in (Settings → "Receive beta updates") and a scheduled check
  // every 6 hours (a daily check left a release unseen for up to a day). A
  // scheduled find never shows UI or takes focus; it only lights up the
  // tray's "Update Available…" item and turns the ring blue
  // (pendingUpdateProvider, wired by AppUpdater.init). The tray's "Check for Updates…" stays a user-initiated,
  // focused Sparkle flow.
  AppUpdater.init(container);
  final beta = prefs.getBool(kBetaUpdatesPref) ?? false;
  await AppUpdater.setFeedURL(appcastUrlFor(beta));
  await AppUpdater.setScheduledCheckInterval(6 * 60 * 60);
  await AppUpdater.start();

  // Register the login-item handle so the Settings toggle can enable/disable
  // "Open at login" (spec §10, Phase 2).
  launchAtStartup.setup(
    appName: 'ClaudeBar',
    appPath: Platform.resolvedExecutable,
  );

  _popover = PopoverWindow();
  await _popover.init();

  final tray = TrayController(container: container, popover: _popover);
  await tray.init();

  // Eagerly create the usage controller so the tray starts refreshing even
  // before the popover is ever opened.
  container.read(usageControllerProvider);
  container.read(usageControllerFamily(UsageProvider.codex));

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const ClaudeBarApp(),
    ),
  );
}

/// Quits the whole app (used by the popover's Settings → Quit).
Future<void> quitApp() async {
  // exit() doesn't take child processes with it — stop a headless sign-in
  // first (see TrayController._quit).
  _container.read(cliUsageSourceProvider).cancelSignIn();
  _container.read(codexUsageSourceProvider).cancelSignIn();
  await trayManager.destroy();
  exit(0);
}

class ClaudeBarApp extends StatelessWidget {
  const ClaudeBarApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.transparent,
        canvasColor: Colors.transparent,
        fontFamily: '.AppleSystemUIFont',
      ),
      // The window is a fixed, pre-warmed height (it never shrinks — see
      // PopoverWindow), so pin the card to the top and let the unused space
      // below stay transparent. Stretch keeps the card full-width while the
      // Column's default (max) main-axis size fills the taller window.
      home: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            // The window extends well below the card, so a tap in that empty
            // region must dismiss — otherwise it reads as a dead/buggy click.
            // It sits under the card in the stack, so taps on the card itself
            // (and its widgets) are handled there first.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _popover.hide,
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MeasureSize(
                  onChange: (size) => _popover.setContentHeight(size.height),
                  child: Popover(
                    onQuit: quitApp,
                    arrowFromRight: _popover.arrowFromRight,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
