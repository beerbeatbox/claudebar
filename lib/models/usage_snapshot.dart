import 'usage_provider.dart';
import 'usage_window.dart';

/// One provider's usage at a point in time (spec §8).
class UsageSnapshot {
  /// Whose usage this is.
  final UsageProvider provider;

  /// The short (5h) window. Claude always has one; Codex may not — its plans
  /// can carry only a weekly limit.
  final UsageWindow? session;

  /// The 7-day window, when the provider has one.
  final UsageWindow? weekly;

  /// Per-model weekly windows (`Current week (<Model> only): …`), in the
  /// order the CLI printed them. Parsed generically so a plan's models —
  /// Opus, Sonnet, Fable, whatever ships next — all surface without a code
  /// change; empty when the payload has none (UI hides the section; not an
  /// error).
  final List<UsageWindow> models;

  /// Plan label, e.g. "Max", "Pro", "Pro Lite".
  final String plan;

  final DateTime fetchedAt;

  /// True when this snapshot is being shown despite a failed refresh (offline).
  final bool stale;

  const UsageSnapshot({
    this.provider = UsageProvider.claude,
    this.session,
    this.weekly,
    this.models = const [],
    required this.plan,
    required this.fetchedAt,
    this.stale = false,
  });

  /// The window to feature: weekly when [weekly] is asked for, else session —
  /// falling back to the other one when the provider lacks the asked-for
  /// window (Codex on a weekly-only plan), so a row never goes blank over a
  /// setting the plan can't honour.
  UsageWindow? windowFor({required bool weekly}) => weekly
      ? (this.weekly ?? session)
      : (session ?? this.weekly);

  UsageSnapshot copyWith({DateTime? fetchedAt, bool? stale}) {
    return UsageSnapshot(
      provider: provider,
      session: session,
      weekly: weekly,
      models: models,
      plan: plan,
      fetchedAt: fetchedAt ?? this.fetchedAt,
      stale: stale ?? this.stale,
    );
  }
}
