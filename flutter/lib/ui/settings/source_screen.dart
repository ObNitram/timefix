import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/colors.dart';
import '../../domain/models.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../errors.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_dialogs.dart';
import 'conflicts_screen.dart';

/// Whether the password of an account can be changed from the app.
final _passwordChangeProvider = FutureProvider.family<bool, String>((ref, sourceId) async {
  try {
    final source = await ref.watch(repositoryProvider).getSource(sourceId);
    return source != null && await ref.watch(syncServiceProvider).supportsPasswordChange(source);
  } catch (_) {
    // Not reachable: the action appears next time.
    return false;
  }
}, isAutoDispose: true);

/// Manages one account or subscription: synchronise, remove, and edit its
/// calendars.
class SourceScreen extends ConsumerStatefulWidget {
  const SourceScreen({super.key, required this.sourceId});

  final String sourceId;

  @override
  ConsumerState<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends ConsumerState<SourceScreen> {
  /// A change is being sent to the server.
  bool _busy = false;

  /// Runs a change and shows its error, if any. True when it succeeded.
  Future<bool> _run(Future<void> Function() change) async {
    setState(() => _busy = true);
    final revision = ref.read(dataRevisionProvider.notifier);
    final ok = await runGuarded(context, () async {
      try {
        await change();
      } finally {
        revision.bump();
      }
    });
    if (mounted) setState(() => _busy = false);
    return ok;
  }

  /// The setting must not keep a calendar that no longer exists.
  void _forgetDefault(Iterable<CalendarInfo> removed) {
    final chosen = ref.read(settingsProvider).defaultCalendarId;
    if (removed.any((c) => c.id == chosen)) {
      ref.read(settingsProvider.notifier).setDefaultCalendar(null);
    }
  }

  Future<void> _rename(CalendarInfo cal) async {
    final name = await askName(context, title: context.l10n.rename, initial: cal.name);
    if (name == null || name == cal.name || !mounted) return;
    await _run(() => ref.read(syncServiceProvider).updateCalendar(cal, name: name));
  }

  Future<void> _recolor(CalendarInfo cal) async {
    final color = (await showColorPickerSheet(context, selected: cal.color))?.color;
    if (color == null || color == cal.color || !mounted) return;
    await _run(() => ref.read(syncServiceProvider).updateCalendar(cal, color: color));
  }

  Future<void> _deleteCalendar(CalendarSource source, CalendarInfo cal, {required bool isLast}) async {
    final l10n = context.l10n;
    final ok = await confirmDialog(
      context,
      title: l10n.deleteCalendar,
      message: source.type == SourceType.caldav
          ? l10n.deleteServerCalendarConfirm(cal.name)
          : l10n.deleteCalendarConfirm(cal.name),
      confirmLabel: l10n.delete,
    );
    if (!ok || !mounted) return;
    final sync = ref.read(syncServiceProvider);
    final deleted = await _run(() async {
      await sync.deleteCalendar(cal);
      // The phone has no calendar left: its section goes too.
      if (source.type == SourceType.local && isLast) await sync.removeSource(source);
    });
    if (!deleted || !mounted) return;
    _forgetDefault([cal]);
    if (source.type == SourceType.local && isLast) Navigator.pop(context);
  }

  Future<void> _createCalendar(CalendarSource source) async {
    final result =
        await askNewCalendar(context, title: context.l10n.newCalendar, color: calendarPalette[4].color);
    if (result == null || !mounted) return;
    await _run(
        () => ref.read(syncServiceProvider).createCalDavCalendar(source, result.name, result.color));
  }

  Future<void> _updateSavedPassword(CalendarSource source) async {
    final sync = ref.read(syncServiceProvider);
    final revision = ref.read(dataRevisionProvider.notifier);
    final done = await askSavedPassword(context, submit: (password) async {
      try {
        await sync.updateCalDavPassword(source, password);
      } finally {
        revision.bump();
      }
    });
    if (done && mounted) showSnack(context, context.l10n.passwordUpdated);
  }

  Future<void> _changePassword(CalendarSource source) async {
    final sync = ref.read(syncServiceProvider);
    final revision = ref.read(dataRevisionProvider.notifier);
    final done = await askPasswordChange(context, submit: (current, next) async {
      try {
        await sync.changeServerPassword(source, current: current, next: next);
      } finally {
        revision.bump();
      }
    });
    if (done && mounted) showSnack(context, context.l10n.passwordChanged);
  }

  Future<void> _remove(CalendarSource source, List<CalendarInfo> calendars, int waiting) async {
    final l10n = context.l10n;
    final ok = await confirmDialog(
      context,
      title: l10n.removeSource,
      message: [
        l10n.removeSourceConfirm(source.name),
        if (source.type == SourceType.caldav || source.type == SourceType.google) l10n.removeSourceKept,
        if (waiting > 0) l10n.removeSourceWaiting(waiting),
      ].join('\n\n'),
      confirmLabel: l10n.delete,
    );
    if (!ok || !mounted) return;
    final removed = await _run(() => ref.read(syncServiceProvider).removeSource(source));
    if (!removed || !mounted) return;
    _forgetDefault(calendars);
    Navigator.pop(context);
  }

  void _showDetails(String error) => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.errorDetails),
          content: SingleChildScrollView(child: SelectableText(error)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.close)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final source = ref.watch(sourcesByIdProvider)[widget.sourceId];
    if (source == null) return Scaffold(appBar: AppBar());

    final calendars = (ref.watch(calendarsProvider).value ?? const [])
        .where((c) => c.sourceId == widget.sourceId)
        .toList();
    final hasOtherWritable =
        ref.watch(writableCalendarsProvider).any((c) => c.sourceId != widget.sourceId);
    final syncing = ref.watch(syncControllerProvider).running;
    final isLocal = source.type == SourceType.local;
    final isCalDav = source.type == SourceType.caldav;
    final pending = isCalDav ? ref.watch(pendingChangesProvider).value : null;
    final waiting = pending?.waitingBySource[source.id] ?? 0;
    final conflicts = pending?.conflicts.where((c) => c.calendar.sourceId == source.id).length ?? 0;
    final canChangePassword = isCalDav && (ref.watch(_passwordChangeProvider(source.id)).value ?? false);
    final error = source.lastError;
    final passwordRefused = isCalDav && error != null && classifyErrorText(error) == ErrorKind.auth;

    return Scaffold(
      appBar: AppBar(
        title: Text(isLocal ? l10n.sourceTypeLocal : source.name),
        bottom: syncing || _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
        actions: [
          if (source.isRemote)
            IconButton(
              tooltip: l10n.syncNow,
              icon: const Icon(Icons.sync),
              onPressed: syncing
                  ? null
                  : () => runGuarded(context,
                      () => ref.read(syncControllerProvider.notifier).syncSource(source)),
            ),
        ],
      ),
      body: ListView(
        children: [
          if (source.url != null)
            ListTile(
              leading: const Icon(Icons.link),
              title: SelectableText(source.url!),
              subtitle: source.username == null ? null : Text('${l10n.account} : ${source.username}'),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.sync_problem, color: scheme.error),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(describeSyncError(context, error), style: TextStyle(color: scheme.error)),
                        Wrap(
                          children: [
                            if (passwordRefused)
                              TextButton(
                                onPressed: () => _updateSavedPassword(source),
                                child: Text(l10n.updateSavedPassword),
                              ),
                            TextButton(onPressed: () => _showDetails(error), child: Text(l10n.errorDetails)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (conflicts > 0)
            ListTile(
              leading: Icon(Icons.warning_amber, color: scheme.error),
              title: Text(l10n.bannerConflicts(conflicts)),
              subtitle: Text(l10n.conflictsHelp),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => const ConflictsScreen())),
            ),
          if (waiting > 0)
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: Text(l10n.bannerWaiting(waiting)),
            ),
          for (final cal in calendars) _calendarTile(source, cal, calendars.length, hasOtherWritable),
          if (isCalDav) ...[
            const Divider(),
            ListTile(
              leading: const Icon(Icons.add),
              title: Text(l10n.newCalendar),
              onTap: _busy ? null : () => _createCalendar(source),
            ),
            if (canChangePassword)
              ListTile(
                leading: const Icon(Icons.lock_reset),
                title: Text(l10n.changeMyPassword),
                subtitle: Text(l10n.changeMyPasswordSubtitle),
                onTap: () => _changePassword(source),
              ),
            ListTile(
              leading: const Icon(Icons.key_outlined),
              title: Text(l10n.updateSavedPassword),
              subtitle: Text(l10n.updateSavedPasswordSubtitle),
              onTap: () => _updateSavedPassword(source),
            ),
          ],
          if (!isLocal) ...[
            const Divider(),
            ListTile(
              leading: Icon(Icons.delete_outline, color: scheme.error),
              title: Text(l10n.removeSource, style: TextStyle(color: scheme.error)),
              onTap: _busy ? null : () => _remove(source, calendars, waiting + conflicts),
            ),
          ],
        ],
      ),
    );
  }

  Widget _calendarTile(CalendarSource source, CalendarInfo cal, int count, bool hasOtherWritable) {
    final l10n = context.l10n;
    final canRename = switch (source.type) {
      SourceType.local || SourceType.ical => true,
      SourceType.caldav => !cal.readOnly,
      // Google calendars are managed in Google Calendar.
      SourceType.google => false,
    };
    final canDelete = switch (source.type) {
      // The last writable calendar stays: there would be nowhere to create
      // an event.
      SourceType.local => count > 1 || hasOtherWritable,
      SourceType.caldav => !cal.readOnly,
      SourceType.ical || SourceType.google => false,
    };
    return ListTile(
      leading: Semantics(
        button: true,
        label: '${l10n.color} : ${colorLabel(context, cal.color)}',
        child: GestureDetector(
          onTap: _busy ? null : () => _recolor(cal),
          child: CircleAvatar(radius: 12, backgroundColor: cal.color),
        ),
      ),
      title: Text(cal.name),
      subtitle: cal.readOnly
          ? Text(l10n.readOnlyCalendar, style: TextStyle(color: Theme.of(context).colorScheme.mutedText))
          : null,
      trailing: PopupMenuButton<VoidCallback>(
        enabled: !_busy,
        onSelected: (action) => action(),
        itemBuilder: (context) => [
          if (canRename) PopupMenuItem(value: () => _rename(cal), child: Text(l10n.rename)),
          PopupMenuItem(value: () => _recolor(cal), child: Text(l10n.color)),
          if (canDelete)
            PopupMenuItem(
              value: () => _deleteCalendar(source, cal, isLast: count == 1),
              child: Text(l10n.deleteCalendar),
            ),
        ],
      ),
    );
  }
}
