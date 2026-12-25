import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/caldav/pending_changes.dart';
import '../../state/providers.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Events changed both on this device (offline) and on the server: the user
/// chooses which version to keep.
class ConflictsScreen extends ConsumerStatefulWidget {
  const ConflictsScreen({super.key});

  @override
  ConsumerState<ConflictsScreen> createState() => _ConflictsScreenState();
}

class _ConflictsScreenState extends ConsumerState<ConflictsScreen> {
  bool _busy = false;

  Future<void> _resolve(SyncConflict conflict, {required bool keepMine}) async {
    setState(() => _busy = true);
    final sync = ref.read(syncServiceProvider);
    final revision = ref.read(dataRevisionProvider.notifier);
    await runGuarded(context, () async {
      try {
        await sync.resolveConflict(conflict, keepMine: keepMine);
      } finally {
        revision.bump();
      }
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final conflicts = ref.watch(pendingChangesProvider).value?.conflicts ?? const [];
    final muted = TextStyle(color: Theme.of(context).colorScheme.mutedText);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.conflictsTitle),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      body: conflicts.isEmpty
          ? Center(child: Text(l10n.conflictsNone, style: muted))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(l10n.conflictsHelp, style: muted),
                const SizedBox(height: 16),
                for (final c in conflicts)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(c.title.isEmpty ? l10n.noTitle : c.title,
                              style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 4),
                          Text(
                            [if (c.start case final start?) formatLongDate(context, start), c.calendar.name]
                                .join(' · '),
                            style: muted,
                          ),
                          const SizedBox(height: 8),
                          Text(switch ((c.mineDeleted, c.theirsDeleted)) {
                            // Only a move: deleting it twice is no conflict.
                            (true, true) => l10n.conflictBothGone,
                            (true, false) => l10n.conflictMineDeleted,
                            (false, true) => l10n.conflictTheirsDeleted,
                            (false, false) => l10n.conflictBothChanged,
                          }),
                          const SizedBox(height: 8),
                          OverflowBar(
                            alignment: MainAxisAlignment.end,
                            overflowAlignment: OverflowBarAlignment.end,
                            spacing: 8,
                            children: [
                              TextButton(
                                onPressed: _busy ? null : () => _resolve(c, keepMine: false),
                                child: Text(c.theirsDeleted && !c.mineDeleted
                                    ? l10n.conflictAcceptDeletion
                                    : l10n.conflictKeepTheirs),
                              ),
                              TextButton(
                                onPressed: _busy ? null : () => _resolve(c, keepMine: true),
                                child: Text(c.mineDeleted && !c.theirsDeleted
                                    ? l10n.conflictDeleteAnyway
                                    : l10n.conflictKeepMine),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
