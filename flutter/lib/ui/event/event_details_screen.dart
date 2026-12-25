import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/event_service.dart';
import '../../domain/models.dart';
import '../../domain/reminders.dart';
import '../../state/providers.dart';
import '../calendars/calendar_picker.dart';
import '../errors.dart';
import '../format.dart';
import '../navigation.dart';
import '../reminders/reminder_format.dart';
import '../reminders/reminder_list_editor.dart';
import '../reminders/reminder_permissions.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'event_refresh.dart';
import 'scope_dialog.dart';

/// Details of an occurrence. They follow the changes made to the event while
/// they are shown, and close when it no longer exists.
class EventDetailsScreen extends ConsumerStatefulWidget {
  const EventDetailsScreen({super.key, required this.occurrence});

  final EventOccurrence occurrence;

  @override
  ConsumerState<EventDetailsScreen> createState() => _EventDetailsScreenState();
}

class _EventDetailsScreenState extends ConsumerState<EventDetailsScreen> {
  /// True while the user edits or deletes the event from this screen, which
  /// then closes by itself: the occurrence may have disappeared meanwhile.
  bool _changing = false;

  /// True while the server is asked to delete the event.
  bool _deleting = false;

  void _onReloaded(ReloadedOccurrence reloaded) {
    final (event, occurrence) = reloaded;
    if (occurrence != null || _changing || !mounted) return;
    final l10n = context.l10n;
    showSnack(context, event == null ? l10n.eventDeletedElsewhere : l10n.eventMovedElsewhere);
    // A dialog may be open above this screen.
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).removeRoute(route);
    }
  }

  /// Runs a change made by the user. [change] returns true to close the
  /// details.
  Future<void> _run(Future<bool> Function() change) async {
    setState(() => _changing = true);
    var close = false;
    try {
      close = await change();
    } finally {
      _changing = false;
    }
    if (!mounted) return;
    setState(() {});
    if (close) {
      Navigator.of(context).pop();
    } else {
      final reloaded = await reloadOccurrence(ref.read(repositoryProvider), widget.occurrence);
      if (mounted) _onReloaded(reloaded);
    }
  }

  Future<void> _edit(EventOccurrence occurrence) =>
      _run(() async => await openEventEditor(context, occurrence: occurrence) ?? false);

  Future<void> _delete(EventOccurrence occurrence) => _run(() async {
        final l10n = context.l10n;
        final event = occurrence.event;
        var scope = RecurrenceScope.all;
        if (event.isPartOfSeries) {
          final s = await askRecurrenceScope(
            context,
            title: l10n.deleteRecurringTitle,
            confirmLabel: l10n.delete,
          );
          if (s == null) return false;
          scope = s;
        } else if (!await confirmDialog(context, title: l10n.deleteEventTitle, confirmLabel: l10n.delete)) {
          return false;
        }
        if (!mounted) return false;
        final service = ref.read(eventServiceProvider);
        final revision = ref.read(dataRevisionProvider.notifier);
        setState(() => _deleting = true);
        try {
          final outcome = await service.delete(occurrence, scope: scope);
          if (mounted) {
            showSnack(context, outcome == SaveOutcome.savedOffline ? l10n.savedOffline : l10n.eventDeleted);
          }
          return true;
        } catch (e) {
          if (mounted) showSnack(context, describeError(context, e));
          return false;
        } finally {
          if (mounted) setState(() => _deleting = false);
          // Even after a failure: a conflict refreshes the stored events.
          revision.bump();
        }
      });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final provider = currentOccurrenceProvider(widget.occurrence);
    ref.listen(provider, (_, next) {
      if (next case AsyncData(:final value, isLoading: false)) _onReloaded(value);
    });
    final occurrence = ref.watch(provider).value?.$2 ?? widget.occurrence;
    final event = occurrence.event;
    final calendar = ref.watch(calendarsByIdProvider)[event.calendarId];
    final source = calendar == null ? null : ref.watch(sourcesByIdProvider)[calendar.sourceId];
    final editable = calendar != null && !calendar.readOnly;
    final notSent = ref.watch(pendingChangesProvider).value?.eventIds.contains(event.id) ?? false;
    final otherZone = formatOccurrenceInZone(context, occurrence);
    final textTheme = Theme.of(context).textTheme;
    final muted = Theme.of(context).colorScheme.mutedText;

    return Scaffold(
      appBar: AppBar(
        bottom: _deleting
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
        actions: [
          if (editable)
            IconButton(
              tooltip: l10n.edit,
              icon: const Icon(Icons.edit_outlined),
              onPressed: _changing ? null : () => _edit(occurrence),
            ),
          if (editable)
            IconButton(
              tooltip: l10n.delete,
              icon: const Icon(Icons.delete_outline),
              onPressed: _changing ? null : () => _delete(occurrence),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(0, 8, 16, 32),
        children: [
          _Row(
            leading: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: occurrence.color,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  eventTitle(context, event),
                  style: event.isDeclined
                      ? textTheme.headlineSmall?.copyWith(decoration: TextDecoration.lineThrough)
                      : textTheme.headlineSmall,
                ),
                const SizedBox(height: 6),
                Text(formatOccurrenceDetails(context, occurrence), style: textTheme.bodyMedium),
                if (otherZone != null) ...[
                  const SizedBox(height: 2),
                  Text(otherZone, style: textTheme.bodyMedium?.copyWith(color: muted)),
                ],
                if (event.isRecurring) ...[
                  const SizedBox(height: 2),
                  Text(describeRecurrence(context, event),
                      style: textTheme.bodyMedium?.copyWith(color: muted)),
                ],
              ],
            ),
          ),
          if (notSent)
            _Row(
              leading: const Icon(Icons.cloud_upload_outlined),
              child: Text(l10n.notSentYet, style: textTheme.bodyMedium?.copyWith(color: muted)),
            ),
          if (event.attendees.isNotEmpty) _GuestsSection(event: event),
          _RemindersSection(event: event, editable: editable),
          if (event.location?.isNotEmpty ?? false)
            _Row(
              leading: const Icon(Icons.place_outlined),
              child: SelectableText(event.location!, style: textTheme.bodyLarge),
            ),
          if (event.description?.isNotEmpty ?? false)
            _Row(
              leading: const Icon(Icons.notes),
              child: SelectableText(event.description!, style: textTheme.bodyLarge),
            ),
          if (calendar != null)
            _Row(
              leading: const Icon(Icons.calendar_today_outlined),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(calendar.name, style: textTheme.bodyLarge),
                  if (source != null)
                    Text(accountLabel(context, source), style: textTheme.bodySmall?.copyWith(color: muted)),
                  if (calendar.readOnly)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(l10n.readOnlyCalendar, style: textTheme.bodySmall?.copyWith(color: muted)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Guests with their answers. They can only be read: invitations are sent by
/// the service that organises the event.
class _GuestsSection extends StatefulWidget {
  const _GuestsSection({required this.event});

  final CalendarEvent event;

  @override
  State<_GuestsSection> createState() => _GuestsSectionState();
}

class _GuestsSectionState extends State<_GuestsSection> {
  /// Longer lists are folded.
  static const _shown = 5;

  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final event = widget.event;
    // The organizer first, then the others in the order of the event.
    final guests = [
      ...event.attendees.where((a) => a.isOrganizer),
      ...event.attendees.where((a) => !a.isOrganizer),
    ];
    final visible = _expanded || guests.length <= _shown + 1 ? guests : guests.take(_shown).toList();
    final muted = TextStyle(color: Theme.of(context).colorScheme.mutedText, fontSize: 12);
    int count(AttendeeStatus s) => guests.where((a) => a.status == s).length;

    return _Row(
      leading: const Icon(Icons.people_outline),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.guestCount(guests.length), style: Theme.of(context).textTheme.bodyLarge),
          Text(
            [
              if (count(AttendeeStatus.accepted) case final n when n > 0) l10n.guestsYes(n),
              if (count(AttendeeStatus.declined) case final n when n > 0) l10n.guestsNo(n),
              if (count(AttendeeStatus.tentative) case final n when n > 0) l10n.guestsMaybe(n),
              if (count(AttendeeStatus.needsAction) case final n when n > 0) l10n.guestsWaiting(n),
            ].join(', '),
            style: muted,
          ),
          if (event.selfResponse case final answer?)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(l10n.yourAnswer(_answer(context, answer))),
            ),
          const SizedBox(height: 4),
          for (final a in visible)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    switch (a.status) {
                      AttendeeStatus.accepted => Icons.check_circle_outline,
                      AttendeeStatus.declined => Icons.cancel_outlined,
                      AttendeeStatus.tentative => Icons.help_outline,
                      AttendeeStatus.needsAction => Icons.schedule,
                    },
                    size: 18,
                    color: muted.color,
                    semanticLabel: _answer(context, a.status),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text((a.name?.trim().isNotEmpty ?? false) ? a.name!.trim() : a.email),
                        if (a.isOrganizer || a.isSelf)
                          Text(
                            [if (a.isOrganizer) l10n.guestOrganizer, if (a.isSelf) l10n.guestYou].join(' · '),
                            style: muted,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (visible.length < guests.length)
            TextButton(
              onPressed: () => setState(() => _expanded = true),
              child: Text(l10n.guestsShowAll(guests.length)),
            ),
        ],
      ),
    );
  }

  static String _answer(BuildContext context, AttendeeStatus status) => switch (status) {
        AttendeeStatus.accepted => context.l10n.answerYes,
        AttendeeStatus.declined => context.l10n.answerNo,
        AttendeeStatus.tentative => context.l10n.answerMaybe,
        AttendeeStatus.needsAction => context.l10n.answerWaiting,
      };
}

class _Row extends StatelessWidget {
  const _Row({required this.leading, required this.child});
  final Widget leading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 64, child: Center(child: leading)),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// Reminders of the event. Events of read-only calendars can get reminders
/// kept on this device; other events are changed in the editor.
class _RemindersSection extends ConsumerWidget {
  const _RemindersSection({required this.event, required this.editable});

  final CalendarEvent event;
  final bool editable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The most specific entry wins (occurrence, then series), as for the
    // alerts themselves.
    final keys = deviceReminderKeys(event);
    final stored = ref.watch(localRemindersProvider(keys.join('\n'))).value ?? const {};
    final local = deviceReminders(event, stored);
    final all = Reminder.normalize([...event.reminders, ...local]);
    final muted = Theme.of(context).colorScheme.mutedText;

    if (editable) {
      if (all.isEmpty) return const SizedBox.shrink();
      return _Row(
        leading: const Icon(Icons.notifications_outlined),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final r in all)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(reminderTypeIcon(r.type), size: 18, color: muted),
                    const SizedBox(width: 8),
                    Expanded(child: Text(context.reminderSummary(r, allDay: event.allDay))),
                  ],
                ),
              ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ReminderListEditor(
            reminders: local,
            readOnly: event.reminders,
            allDay: event.allDay,
            onChanged: (list) async {
              var wholeSeries = false;
              // A modified occurrence of a series: this one or all of them?
              if (keys.length > 1) {
                final l10n = context.l10n;
                final scope = await askRecurrenceScope(
                  context,
                  title: l10n.deviceRemindersScopeTitle,
                  confirmLabel: l10n.ok,
                  options: const [RecurrenceScope.thisEvent, RecurrenceScope.all],
                );
                if (scope == null) return;
                wholeSeries = scope == RecurrenceScope.all;
              }
              await ref.read(eventServiceProvider).setDeviceReminders(event, list, wholeSeries: wholeSeries);
              ref.read(dataRevisionProvider.notifier).bump();
              if (context.mounted) await ensureReminderPermissions(context, list);
            },
          ),
          Padding(
            padding: const EdgeInsets.only(left: 64, top: 2),
            child: Text(context.l10n.remindersDeviceOnly, style: TextStyle(fontSize: 12, color: muted)),
          ),
        ],
      ),
    );
  }
}
