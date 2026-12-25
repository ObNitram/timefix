import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_utils.dart';
import '../../data/caldav/caldav_client.dart' show CalDavConflictException;
import '../../data/event_service.dart';
import '../../domain/models.dart';
import '../../domain/proposed_event.dart';
import '../../domain/recurrence.dart';
import '../../domain/recurrence_form.dart';
import '../../domain/reminders.dart';
import '../../domain/wall_clock.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/reminder_settings.dart';
import '../../state/settings.dart';
import '../calendars/add_calendar_screen.dart';
import '../calendars/calendar_picker.dart';
import '../errors.dart';
import '../format.dart';
import '../reminders/reminder_list_editor.dart';
import '../reminders/reminder_permissions.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'custom_recurrence_screen.dart';
import 'event_draft.dart';
import 'event_refresh.dart';
import 'event_times.dart';
import 'scope_dialog.dart';
import 'time_zone_picker.dart';

/// Full screen editor to create an event or edit [occurrence]. Closes with
/// true when something was saved.
class EventEditorScreen extends ConsumerStatefulWidget {
  const EventEditorScreen({
    super.key,
    this.occurrence,
    this.initialStart,
    this.initialEnd,
    this.initialAllDay = false,
    this.draft,
  });

  final EventOccurrence? occurrence;
  final DateTime? initialStart;

  /// End of a new event, the last day of an all-day one. By default it lasts
  /// the usual duration, or one day.
  final DateTime? initialEnd;
  final bool initialAllDay;

  /// Content of a new event asked by another app or read from a file.
  final ProposedEvent? draft;

  @override
  ConsumerState<EventEditorScreen> createState() => _EventEditorScreenState();
}

class _EventEditorScreenState extends ConsumerState<EventEditorScreen> {
  final _title = TextEditingController();
  final _location = TextEditingController();
  final _description = TextEditingController();

  /// The occurrence being edited (null: new event). Replaced by the server's
  /// version after a conflict.
  late EventOccurrence? _occurrence = widget.occurrence;

  /// The fields as opened. A difference with [_current] is a change to save.
  late EventDraft _initial;

  /// The fields, except the texts, which are in the controllers.
  late EventDraft _draft;

  /// The user's changes, and the version they were made from, set aside when
  /// a conflict replaced them by the server's version.
  ({EventDraft draft, EventDraft base})? _setAside;

  /// What happened to the event the user was changing, when it cannot be saved
  /// any more: their changes are now those of a new event.
  String? _gone;

  /// False until the user changes the reminders: new events then follow the
  /// default reminders of the all-day / timed mode.
  bool _remindersTouched = false;

  /// Reminders before the last all-day switch and what they became, so that
  /// switching back restores them.
  List<Reminder>? _remindersBeforeSwitch;
  List<Reminder>? _remindersAfterSwitch;

  /// Whether the last build knew about unsaved changes.
  bool _builtDirty = false;
  bool _saving = false;
  bool _asking = false;

  /// Id of a new event, chosen once so that saving twice cannot create two.
  late final String _newEventId = ref.read(eventServiceProvider).newEventId();

  bool get _isNew => _occurrence == null;
  CalendarEvent? get _original => _occurrence?.event;

  bool get _isGoogleInstance => _original?.recurringRemoteId != null;

  /// Modified occurrences can only be edited one at a time.
  bool get _isModifiedOccurrence => !_isGoogleInstance && _original?.recurrenceId != null;

  /// Google instances do not have the rule of their series: not received yet,
  /// or never when offline.
  bool get _seriesUnknown => _isGoogleInstance && _initial.rrule == null;

  EventDraft get _current =>
      _draft.copyWith(title: _title.text, location: _location.text, description: _description.text);

  bool get _dirty => _current != _initial;

  @override
  void initState() {
    super.initState();
    if (_occurrence case final o?) {
      _open(EventDraft.of(o));
      _loadDeviceReminders(o.event);
      _loadSeriesRule(o.event);
    } else {
      _open(_newDraft());
    }
    for (final c in [_title, _location, _description]) {
      c.addListener(_onTextChanged);
    }
  }

  EventDraft _newDraft() {
    final now = ref.read(clockProvider)();
    final proposed = widget.draft;
    final allDay = proposed?.allDay ?? widget.initialAllDay;
    final end = proposed?.end;
    final rule = proposed?.rrule;
    // As for an existing event: only a series needs to stay in UTC.
    final zoneName = rule == null && isUtcZone(proposed?.timeZone) ? null : proposed?.timeZone;
    final draft = EventDraft(
      title: proposed?.title ?? '',
      location: proposed?.location ?? '',
      description: proposed?.description ?? '',
      times: EventTimes.starting(
        proposed?.start ?? widget.initialStart ?? DateTime(now.year, now.month, now.day, now.hour + 1),
        end: end == null ? widget.initialEnd : (allDay ? addDays(end, -1) : end),
        allDay: allDay,
        zoneName: zoneName,
        durationMinutes: ref.read(settingsProvider).defaultDurationMinutes,
      ),
      reminders: ref.read(reminderSettingsProvider).defaultsFor(allDay: allDay),
    );
    if (rule == null) return draft;
    return draft.withRule(ruleWithSameLastDay(rule,
        oldStart: draft.times.start, oldAllDay: allDay, oldZone: draft.times.zone, allDay: true));
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _description.dispose();
    super.dispose();
  }

  /// Shows [draft] as the version without changes.
  void _open(EventDraft draft) {
    _initial = draft;
    _show(draft);
  }

  void _show(EventDraft draft) {
    _draft = draft;
    _title.text = draft.title;
    _location.text = draft.location;
    _description.text = draft.description;
  }

  /// The first text edit rebuilds the screen, so that the back guard
  /// ([PopScope]) asks before discarding it.
  void _onTextChanged() {
    if (_dirty != _builtDirty) setState(() {});
  }

  /// Adds the reminders kept on this device (e.g. Google alarms).
  Future<void> _loadDeviceReminders(CalendarEvent e) async {
    final local = await ref.read(repositoryProvider).localReminders(deviceReminderKeys(e).toSet());
    if (!mounted || _remindersTouched) return;
    if (local.isEmpty) return;
    final effective = effectiveReminders(e, local);
    setState(() {
      _initial = _initial.copyWith(reminders: effective);
      _draft = _draft.copyWith(reminders: effective);
    });
  }

  Future<void> _loadSeriesRule(CalendarEvent e) async {
    if (!_isGoogleInstance) return;
    CalendarEvent? series;
    try {
      series = await ref.read(eventServiceProvider).googleSeriesOf(e);
    } catch (_) {
      // Offline: the rest of the event can still be read.
    }
    if (!mounted || series == null) return;
    setState(() {
      _initial = _initial.withSeries(series!);
      _draft = _draft.withSeries(series);
    });
  }

  void _update(EventDraft draft) => setState(() => _draft = draft);

  void _updateTimes(EventTimes times) => _update(_draft.withTimes(times, stored: _initial.rrule));

  Future<void> _pickDate({required bool isStart}) async {
    final times = _draft.times;
    final current = localDay(isStart ? times.start : times.end);
    final first = DateTime(1900), last = DateTime(2200);
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      // Events of other apps can be older or later.
      firstDate: current.isBefore(first) ? current : first,
      lastDate: current.isAfter(last) ? current : last,
    );
    if (picked == null || !mounted) return;
    _updateTimes(isStart ? times.withStartDate(picked) : times.withEndDate(picked));
  }

  Future<void> _pickTime({required bool isStart}) async {
    final times = _draft.times;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(isStart ? times.start : times.end),
      // The hours typed on the keyboard are checked against this setting, not
      // against the format shown.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: uses24Hours(context)),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    _updateTimes(isStart
        ? times.withStartTime(picked.hour, picked.minute)
        : times.withEndTime(picked.hour, picked.minute));
  }

  Future<void> _pickTimeZone() async {
    final times = _draft.times;
    final picked = await Navigator.of(context).push(MaterialPageRoute<({String? zone})>(
      builder: (_) => TimeZonePicker(selected: times.zoneName, at: times.start),
    ));
    if (picked == null || !mounted) return;
    _updateTimes(times.withZone(picked.zone));
  }

  void _toggleAllDay(bool value) {
    if (value == _draft.times.allDay) return;
    final List<Reminder> reminders;
    if (_isNew && !_remindersTouched) {
      reminders = ref.read(reminderSettingsProvider).defaultsFor(allDay: value);
    } else if (_remindersBeforeSwitch != null && listEquals(_draft.reminders, _remindersAfterSwitch)) {
      reminders = _remindersBeforeSwitch!;
      _remindersBeforeSwitch = _remindersAfterSwitch = null;
    } else {
      // The same delay means something else for all-day events (counted
      // from midnight): convert it.
      _remindersBeforeSwitch = _draft.reminders;
      reminders = _remindersAfterSwitch = convertRemindersForAllDay(_draft.reminders, toAllDay: value);
    }
    _update(_draft.copyWith(
      reminders: reminders,
      times: _draft.times.withAllDay(
        value,
        now: ref.read(clockProvider)(),
        defaultMinutes: ref.read(settingsProvider).defaultDurationMinutes,
      ),
    ));
  }

  Future<void> _pickRecurrence() async {
    final start = _draft.times.start;
    final current = _draft.repeats ? presetForRrule(_draft.rrule, start) : RecurrencePreset.none;
    final hasOther = _draft.repeats && (_draft.rrule == null || current == RecurrencePreset.custom);
    final picked = await showDialog<RecurrencePreset>(
      context: context,
      builder: (context) {
        Widget choice(String label, {required bool selected, required VoidCallback onTap}) => ListTile(
              leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: selected ? Theme.of(context).colorScheme.primary : null),
              title: Text(label),
              selected: selected,
              selectedColor: Theme.of(context).colorScheme.onSurface,
              onTap: onTap,
            );
        return SimpleDialog(
          title: Text(context.l10n.repeat),
          children: [
            for (final p in RecurrencePreset.values)
              if (p != RecurrencePreset.custom)
                choice(
                  recurrencePresetLabel(context, p, start),
                  selected: p == current && !hasOther,
                  onTap: () => Navigator.pop(context, p),
                ),
            if (hasOther)
              choice(_recurrenceText(context), selected: true, onTap: () => Navigator.pop(context)),
            choice(context.l10n.repeatCustomChoice,
                selected: false, onTap: () => Navigator.pop(context, RecurrencePreset.custom)),
          ],
        );
      },
    );
    if (picked == null || !mounted) return;
    if (picked != RecurrencePreset.custom) {
      if (picked != current || hasOther) _update(_draft.withRule(rruleForPreset(picked, start)));
      return;
    }
    final rule = await Navigator.of(context).push(MaterialPageRoute<String>(
      fullscreenDialog: true,
      builder: (_) => CustomRecurrenceScreen(
        start: start,
        rule: _draft.rrule,
        firstWeekday: resolveFirstWeekday(context, ref.read(settingsProvider)),
      ),
    ));
    if (rule != null && rule != _draft.rrule && mounted) _update(_draft.withRule(rule));
  }

  String _recurrenceText(BuildContext context) => switch (_draft.rrule) {
        null when _seriesUnknown => context.l10n.repeatSeries,
        final rule? => describeRule(context.l10n, rule, _draft.times.start, allDay: true),
        // Dates added one by one, without a rule.
        null => _draft.repeats ? context.l10n.repeatCustom : context.l10n.repeatNone,
      };

  Future<void> _pickCalendar(List<CalendarInfo> calendars, String current) async {
    final picked = await showCalendarPicker(context, calendars: calendars, selected: current);
    if (picked != null && mounted) _update(_draft.copyWith(calendarId: picked.calendarId));
  }

  Future<void> _pickColor(Color calendarColor) async {
    final result = await showColorPickerSheet(context,
        selected: _draft.color, allowDefault: true, defaultColor: calendarColor);
    if (result != null && mounted) _update(_draft.withColor(result.color));
  }

  Future<void> _save(String calendarId) async {
    final l10n = context.l10n;
    final service = ref.read(eventServiceProvider);
    final repository = ref.read(repositoryProvider);
    final occurrence = _occurrence;
    FocusManager.instance.primaryFocus?.unfocus();
    final draft = _current;
    final edited = draft.toEvent(calendarId: calendarId, newId: _newEventId, occurrence: occurrence, seriesRule: _initial.rrule);
    RecurrenceScope? scope;
    if (occurrence != null && occurrence.event.isPartOfSeries) {
      final ruleChanged = draft.rrule != _initial.rrule || !listEquals(draft.rdates, _initial.rdates);
      var options = const [RecurrenceScope.thisAndFollowing, RecurrenceScope.all];
      if (!ruleChanged) {
        setState(() => _asking = true); // Google may be slow to give the rule.
        options = await service.scopesFor(occurrence, edited);
        if (!mounted) return;
        setState(() => _asking = false);
      }
      final s = await askRecurrenceScope(context,
          title: l10n.editRecurringTitle, confirmLabel: l10n.ok, options: options);
      if (s == null) return;
      scope = s;
    }
    if (!mounted) return;
    setState(() => _saving = true);
    final revision = ref.read(dataRevisionProvider.notifier);
    // Still there if the user leaves the editor before the end.
    final app = Navigator.of(context).context;
    SaveOutcome? outcome;
    Object? error;
    try {
      if (occurrence == null) {
        outcome = await service.create(edited);
      } else if (await repository.getEvent(occurrence.event.id) != null) {
        outcome = await service.update(original: occurrence, edited: edited, scope: scope);
      }
      // An event saved in a hidden calendar would seem lost.
      final calendar = outcome == null ? null : await repository.getCalendar(calendarId);
      if (calendar != null && !calendar.visible) {
        await repository.upsertCalendar(calendar.copyWith(visible: true));
      }
    } catch (e) {
      error = e;
    } finally {
      // Even after a failure: a conflict refreshes the stored events.
      revision.bump();
    }
    if (!mounted) {
      if (!app.mounted || outcome != null) return;
      showSnack(app, error == null ? app.l10n.eventDeletedElsewhere : describeError(app, error));
      return;
    }
    if (error != null || outcome == null) {
      setState(() => _saving = false);
      if (occurrence != null && (error == null || error is CalDavConflictException)) {
        await _reopen(occurrence, draft, scope);
      } else {
        showSnack(context, describeError(context, error!));
      }
      return;
    }
    // Saving stays disabled until the editor is closed.
    if (outcome == SaveOutcome.savedOffline) showSnack(context, l10n.savedOffline);
    await ensureReminderPermissions(context, edited.reminders);
    if (mounted) closeScreen(context, true);
  }

  /// The event was changed (or deleted) elsewhere: shows its new version and
  /// sets the user's changes aside.
  Future<void> _reopen(EventOccurrence old, EventDraft mine, RecurrenceScope? scope) async {
    final (event, fresh) = await reloadOccurrence(ref.read(repositoryProvider), old);
    if (!mounted) return;
    if (fresh == null) {
      final gone = event == null ? context.l10n.eventDeletedElsewhere : context.l10n.eventMovedElsewhere;
      if (mine == _initial) {
        showSnack(context, gone);
        closeScreen(context, true);
        return;
      }
      setState(() {
        _gone = gone;
        _setAside = null;
        _occurrence = null;
        _remindersTouched = true;
        _remindersBeforeSwitch = _remindersAfterSwitch = null;
        _initial = _newDraft();
        _draft = scope == RecurrenceScope.thisEvent ? mine.withRule(null) : mine;
      });
      return;
    }
    setState(() {
      _setAside = (draft: mine, base: _initial);
      _occurrence = fresh;
      _remindersBeforeSwitch = _remindersAfterSwitch = null;
      _open(EventDraft.of(fresh));
    });
    await _loadDeviceReminders(fresh.event);
    await _loadSeriesRule(fresh.event);
  }

  void _restoreMyChanges() {
    final aside = _setAside!;
    setState(() {
      _setAside = null;
      _show(aside.draft.rebase(base: aside.base, onto: _initial));
    });
  }

  Future<void> _confirmDiscard() async {
    final l10n = context.l10n;
    final discard = await confirmDialog(context,
        title: l10n.discardChangesTitle, confirmLabel: l10n.discard);
    if (discard && mounted) closeScreen(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final writable = ref.watch(writableCalendarsProvider);
    final calendarsById = ref.watch(calendarsByIdProvider);
    final sources = ref.watch(sourcesByIdProvider);
    final calendar = calendarsById[_draft.calendarId] ?? ref.watch(defaultCalendarProvider);
    // Sources are needed too: the default calendar depends on them.
    final loading = [ref.watch(calendarsProvider), ref.watch(sourcesProvider)]
        .any((value) => value.isLoading && !value.hasValue);
    final times = _draft.times;
    final dirty = _builtDirty = _dirty;
    final error = times.endsBeforeStart;
    final busy = _saving || _asking;

    // Members of a series stay in its calendar.
    final calendarChoices = _isGoogleInstance || _isModifiedOccurrence
        ? writable.where((c) => c.id == _original!.calendarId).toList()
        : writable;

    return PopScope(
      // A save cannot be taken back, and it may fail: the editor, which has the
      // only copy of the text, waits for the answer.
      canPop: !dirty && !busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !busy) _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: l10n.close,
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.maybePop(context),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: calendar == null || busy || error ? null : () => _save(calendar.id),
                child: busy
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(l10n.save),
              ),
            ),
          ],
        ),
        body: calendar == null
            ? loading
                ? const Center(child: CircularProgressIndicator())
                : const _NoWritableCalendar()
            : AbsorbPointer(
                // What is typed after "Save" would not be saved.
                absorbing: busy,
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 32),
                  children: [
                    if (_gone case final text?)
                      _Notice(text, advice: l10n.editorSaveAsNew)
                    else if (_setAside case (:final draft, :final base))
                      _Notice(l10n.editorConflict, onRestore: draft == base ? null : _restoreMyChanges),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(64, 8, 16, 8),
                      child: TextField(
                        controller: _title,
                        autofocus: _isNew,
                        textCapitalization: TextCapitalization.sentences,
                        style: const TextStyle(fontSize: 24),
                        decoration: InputDecoration(
                          hintText: l10n.addTitle,
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    const Divider(),
                    _EditorRow(
                      icon: Icons.schedule,
                      child: Row(
                        children: [
                          Expanded(child: Text(l10n.allDay, style: const TextStyle(fontSize: 16))),
                          Switch(value: times.allDay, onChanged: _toggleAllDay),
                        ],
                      ),
                    ),
                    _DateTimeRow(
                      date: formatShortDate(context, times.start),
                      time: times.allDay ? null : formatTime(context, times.start),
                      onDate: () => _pickDate(isStart: true),
                      onTime: () => _pickTime(isStart: true),
                    ),
                    _DateTimeRow(
                      date: formatShortDate(context, times.end),
                      time: times.allDay ? null : formatTime(context, times.end),
                      error: error,
                      onDate: () => _pickDate(isStart: false),
                      onTime: () => _pickTime(isStart: false),
                    ),
                    if (error)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(64, 0, 16, 8),
                        child: Text(l10n.endBeforeStart, style: TextStyle(color: scheme.error)),
                      ),
                    if (!times.allDay)
                      _EditorRow(
                        icon: Icons.public,
                        onTap: _pickTimeZone,
                        child: Text(
                          times.zone == null ? deviceZoneLabel(context) : zoneCity(times.zoneName!),
                          style: const TextStyle(fontSize: 16),
                        ),
                      ),
                    _EditorRow(
                      icon: Icons.repeat,
                      onTap: _isModifiedOccurrence || _seriesUnknown ? null : _pickRecurrence,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_recurrenceText(context), style: const TextStyle(fontSize: 16)),
                          if (_isModifiedOccurrence)
                            Text(l10n.seriesInstanceNote,
                                style: TextStyle(fontSize: 12, color: scheme.mutedText)),
                        ],
                      ),
                    ),
                    const Divider(),
                    ReminderListEditor(
                      reminders: _draft.reminders,
                      allDay: times.allDay,
                      onChanged: (list) {
                        _remindersTouched = true;
                        _update(_draft.copyWith(reminders: list));
                      },
                    ),
                    const Divider(),
                    _EditorRow(
                      icon: Icons.calendar_today_outlined,
                      onTap: calendarChoices.length > 1
                          ? () => _pickCalendar(calendarChoices, calendar.id)
                          : null,
                      child: Row(
                        children: [
                          CircleAvatar(radius: 6, backgroundColor: calendar.color),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(calendar.name, style: const TextStyle(fontSize: 16)),
                                if (sources[calendar.sourceId] case final source?)
                                  Text(accountLabel(context, source),
                                      style: TextStyle(fontSize: 12, color: scheme.mutedText)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    _EditorRow(
                      icon: Icons.palette_outlined,
                      onTap: () => _pickColor(calendar.color),
                      child: Row(
                        children: [
                          CircleAvatar(radius: 6, backgroundColor: _draft.color ?? calendar.color),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              switch (_draft.color) {
                                null => l10n.defaultColor,
                                final color => colorLabel(context, color),
                              },
                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(),
                    _EditorRow(
                      icon: Icons.place_outlined,
                      child: TextField(
                        controller: _location,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                            hintText: l10n.addLocation, border: InputBorder.none),
                      ),
                    ),
                    const Divider(),
                    _EditorRow(
                      icon: Icons.notes,
                      child: TextField(
                        controller: _description,
                        minLines: 1,
                        maxLines: 8,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                            hintText: l10n.addDescription, border: InputBorder.none),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// Shown instead of the form when there is nowhere to save an event.
class _NoWritableCalendar extends StatelessWidget {
  const _NoWritableCalendar();

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(context.l10n.noWritableCalendar, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const AddCalendarScreen())),
                child: Text(context.l10n.addCalendar),
              ),
            ],
          ),
        ),
      );
}

/// Tells that the server's version replaced the one being edited.
/// Tells that the event changed elsewhere, above the fields.
class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.advice, this.onRestore});

  final String text;
  final String? advice;

  /// Null when there is nothing to restore.
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in [text, ?advice])
              Text(line, style: TextStyle(color: scheme.onSecondaryContainer)),
            if (onRestore != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: onRestore, child: Text(context.l10n.editorRestoreChanges)),
              )
            else
              const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

class _EditorRow extends StatelessWidget {
  const _EditorRow({required this.icon, required this.child, this.onTap});

  final IconData icon;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            SizedBox(
              width: 64,
              child: Icon(icon, color: Theme.of(context).colorScheme.mutedText),
            ),
            Expanded(child: child),
            const SizedBox(width: 16),
          ],
        ),
      ),
    );
  }
}

class _DateTimeRow extends StatelessWidget {
  const _DateTimeRow({
    required this.date,
    required this.time,
    this.error = false,
    required this.onDate,
    required this.onTime,
  });

  final String date;
  final String? time;
  final bool error;
  final VoidCallback onDate;
  final VoidCallback onTime;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 16);
    final scheme = Theme.of(context).colorScheme;
    final color = error ? scheme.error : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(left: 52, right: 4),
      child: Row(
        children: [
          Expanded(
            child: TextButton(
              style: TextButton.styleFrom(
                alignment: Alignment.centerLeft,
                foregroundColor: color,
              ),
              onPressed: onDate,
              child: Text(date, style: style),
            ),
          ),
          if (time != null)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: color),
              onPressed: onTime,
              child: Text(time!, style: style),
            ),
        ],
      ),
    );
  }
}
