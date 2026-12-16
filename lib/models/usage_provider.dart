/// The AI tools whose usage ClaudeBar shows. Each is read through its own CLI
/// (see `lib/data/`), and each gets its own row in the menu bar and its own
/// card in the popover.
enum UsageProvider {
  claude,
  codex;

  /// Short name for headings, e.g. the popover card title.
  String get displayName => switch (this) {
        UsageProvider.claude => 'Claude',
        UsageProvider.codex => 'Codex',
      };

  /// The tool ClaudeBar actually talks to, for messages like "… is signed out".
  String get cliName => switch (this) {
        UsageProvider.claude => 'Claude Code',
        UsageProvider.codex => 'Codex',
      };
}
