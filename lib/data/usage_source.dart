import 'cli_usage_source.dart';

export 'cli_usage_source.dart' show CliUsageResult, SignInOutcome, SignInResult;

/// Where one provider's usage comes from: a CLI ClaudeBar spawns, asks, and
/// lets go of. Each provider's [UsageController] and [SignInController] talk
/// to exactly one of these.
abstract interface class UsageSource {
  /// A fresh snapshot, or a classified error saying why there isn't one.
  Future<CliUsageResult> fetch();

  /// Signs the CLI in through its own browser flow, headless.
  Future<SignInResult> signIn();

  /// The same sign-in in a Terminal window, for when the browser hand-off
  /// can't finish by itself.
  Future<SignInResult> signInInTerminal();

  /// Stops the sign-in in flight, if any.
  void cancelSignIn();
}
