import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../errors.dart';
import '../format.dart';
import '../settings/conflicts_screen.dart';
import '../settings/source_screen.dart';

/// One line above the calendar when the synchronisation needs the user, or
/// when changes are waiting for the server. Takes no space otherwise.
class SyncBanner extends ConsumerWidget {
  const SyncBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final pending = ref.watch(pendingChangesProvider).value;
    final sources = ref.watch(sourcesProvider).value ?? const [];
    final refused = sources
        .where((s) => s.lastError != null && classifyErrorText(s.lastError!) == ErrorKind.auth)
        .firstOrNull;
    void open(Widget screen) =>
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

    if (pending != null && pending.conflicts.isNotEmpty) {
      return _Banner(
        icon: Icons.warning_amber,
        background: scheme.errorContainer,
        foreground: scheme.onErrorContainer,
        text: l10n.bannerConflicts(pending.conflicts.length),
        action: l10n.bannerCheck,
        onAction: () => open(const ConflictsScreen()),
      );
    }
    if (refused != null) {
      return _Banner(
        icon: Icons.lock_outline,
        background: scheme.errorContainer,
        foreground: scheme.onErrorContainer,
        text: l10n.bannerPassword(refused.name),
        action: l10n.bannerFix,
        onAction: () => open(SourceScreen(sourceId: refused.id)),
      );
    }
    if (pending != null && pending.waiting > 0) {
      final running = ref.watch(syncControllerProvider).running;
      return _Banner(
        icon: Icons.cloud_upload_outlined,
        background: scheme.surfaceContainerHighest,
        foreground: scheme.onSurfaceVariant,
        text: l10n.bannerWaiting(pending.waiting),
        action: l10n.bannerRetry,
        onAction: running
            ? null
            : () => ref.read(syncControllerProvider.notifier).syncAll(interactive: true),
      );
    }
    return const SizedBox.shrink();
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.background,
    required this.foreground,
    required this.text,
    required this.action,
    required this.onAction,
  });

  final IconData icon;
  final Color background;
  final Color foreground;
  final String text;
  final String action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Material(
        color: background,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 8),
          child: Row(
            children: [
              Icon(icon, size: 20, color: foreground),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(text, style: TextStyle(color: foreground)),
                ),
              ),
              TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(foregroundColor: foreground),
                child: Text(action),
              ),
            ],
          ),
        ),
      );
}
