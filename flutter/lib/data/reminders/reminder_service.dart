import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Color, Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier, setEquals;
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/occurrences.dart';
import '../../domain/reminder_planner.dart';
import '../../domain/reminder_settings.dart';
import '../../domain/reminders.dart';
import '../../l10n/generated/app_localizations.dart';
import '../calendar_repository.dart';
import 'reminder_platform.dart';

/// Ids reserved for alerts that are not tied to a planned reminder.
const testAlertIds = {
  ReminderType.push: 101,
  ReminderType.fullScreen: 102,
  ReminderType.alarm: 103,
};

/// "Open the app" notification placed after the last scheduled alert when
/// some reminders could not be scheduled yet.
const sentinelAlertId = 104;

/// Keeps the device's scheduled alerts in sync with the events.
///
/// * Only the next alerts are scheduled (the platform's horizon, at most
///   [ReminderPlatform.maxPending]); [reschedule] runs on every app start,
///   return to the foreground and data change, and in the background.
/// * Alerts whose time has passed are never cancelled: they may be ringing
///   or waiting in the notification shade. They stay known for a week, so
///   that tapping them still works.
/// * A reminder already due when its event arrives (created or synced late) is
///   delivered at once as a notification, see [lateFor].
/// * The first run of a process schedules everything again when the saved
///   alerts are no longer scheduled (force-stop, restored backup), as does
///   any change of permissions; otherwise only changed alerts are touched.
class ReminderService {
  ReminderService({
    required this.platform,
    required this.repository,
    required this.prefs,
    required this.settings,
    this.horizon,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ReminderPlatform platform;
  final CalendarRepository repository;
  final SharedPreferences prefs;
  final ReminderSettings Function() settings;
  /// Overrides the platform's planning horizon (tests).
  final Duration? horizon;
  final DateTime Function() _clock;

  static const _stateKey = 'scheduledReminders.v2';
  static const _permissionsKey = 'reminderPermissions';
  static const _snoozesKey = 'snoozedReminders';
  static const _deliveredKey = 'deliveredReminders';
  static const _testsKey = 'testReminders';
  static const _calendarsKey = 'reminderCalendars';

  /// How long a delivered alert is still accepted when tapped.
  static const deliveredFor = Duration(days: 7);

  /// A reminder due for less than this is still worth a notification.
  static const lateFor = Duration(hours: 1);

  Future<void>? _running;
  bool _again = false;
  bool _fullNext = true;

  Duration get planningHorizon => horizon ?? platform.planningHorizon;

  final _upcomingRinging = ValueNotifier<List<ReminderAlert>>(const []);

  /// Full-screen and alarm alerts still to come (planned, snoozed and test
  /// alerts, earliest first), so the app can show the ringing screen itself
  /// while it is in the foreground (the system gives no callback when a
  /// notification fires).
  ValueListenable<List<ReminderAlert>> get upcomingRingingListenable => _upcomingRinging;
  List<ReminderAlert> get upcomingRinging => _upcomingRinging.value;

  final _plannedTypes = ValueNotifier<Set<ReminderType>>(const {});

  /// Kinds of reminders still to come, which tell the permissions needed.
  ValueListenable<Set<ReminderType>> get plannedTypesListenable => _plannedTypes;

  void _setUpcomingRinging(Iterable<ReminderAlert> alerts) {
    _upcomingRinging.value = [
      for (final a in alerts)
        if (a.type != ReminderType.push) a
    ]..sort((a, b) => a.fireAt.compareTo(b.fireAt));
  }

  AlarmOptions get alarmOptions {
    final s = settings();
    final l10n = localizations();
    return AlarmOptions(
      sound: s.alarmSound,
      vibrate: s.vibrate,
      autoStop: Duration(minutes: s.autoStopMinutes),
      snooze: Duration(minutes: s.snoozeMinutes),
      stopLabel: l10n.alarmStop,
      snoozeLabel: l10n.alarmSnooze(s.snoozeMinutes),
      channelPushName: l10n.channelPush,
      channelPushDescription: l10n.channelPushDescription,
      channelFullScreenName: l10n.channelFullScreen,
      channelFullScreenDescription: l10n.channelFullScreenDescription,
      channelAlarmName: l10n.channelAlarm,
      channelAlarmDescription: l10n.channelAlarmDescription,
      channelMissedName: l10n.channelMissed,
      channelMissedDescription: l10n.channelMissedDescription,
      missedLabel: l10n.alarmMissed,
      missedManyLabel: l10n.alarmsMissed,
      showDetails: s.lockScreenDetails,
      hiddenLabel: l10n.reminderDetailsHidden,
    );
  }

  static AppLocalizations localizations([Locale? locale]) {
    final l = locale ?? PlatformDispatcher.instance.locale;
    return lookupAppLocalizations(Locale(l.languageCode == 'fr' ? 'fr' : 'en'));
  }

  static ReminderTexts texts([Locale? locale]) {
    final l = localizations(locale);
    return ReminderTexts(stop: l.alarmStop, snooze: l.alarmSnoozeShort);
  }

  /// Text of an alert: time of the event and location.
  static ReminderAlert alertFor(PlannedReminder p, {Locale? locale}) {
    final l10n = localizations(locale);
    final lang = l10n.localeName;
    final o = p.occurrence;
    final time = o.allDay
        ? l10n.allDay
        : '${DateFormat.jm(lang).format(o.start)} – ${DateFormat.jm(lang).format(o.end)}';
    final parts = [
      if (p.reminder.minutesBefore == 0 && !o.allDay) l10n.notificationStartsNow,
      if (!isSameDay(o.start, p.fireAt)) DateFormat.MMMEd(lang).format(o.start),
      time,
      if (o.event.location?.isNotEmpty ?? false) o.event.location!,
    ];
    return ReminderAlert(
      id: p.notificationId,
      type: p.type,
      fireAt: p.fireAt,
      title: o.event.title.trim().isEmpty ? l10n.noTitle : o.event.title,
      body: parts.join(' · '),
      eventId: o.event.id,
      start: o.start,
      end: o.end,
      allDay: o.allDay,
      location: o.event.location,
    );
  }

  /// Recomputes and schedules the upcoming alerts. Calls are serialized:
  /// a call during a run makes the run start over once it is done.
  Future<void> reschedule() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    final run = () async {
      try {
        do {
          _again = false;
          await _reschedule();
        } while (_again);
      } finally {
        _running = null;
      }
    }();
    _running = run;
    return run;
  }

  /// Schedules every alert again (after a permission change, for instance).
  Future<void> rescheduleAll() {
    _fullNext = true;
    return reschedule();
  }

  Future<void> _reschedule() async {
    final full = _fullNext;
    _fullNext = false;
    // The background refresh runs in another isolate, with its own cache.
    await prefs.reload();
    final l10n = localizations();
    // Alert texts are formatted outside of the widget tree.
    await initializeDateFormatting(l10n.localeName);
    final now = _clock();
    final nowMs = now.millisecondsSinceEpoch;

    // Permission changes (also made in the system settings) may move alerts
    // between delivery mechanisms (AlarmKit / notification): redo everything.
    final perms = await platform.permissions();
    final fingerprint = ReminderPermission.values.map((p) => '${p.name}=${perms[p]?.name}').join(',');
    var forceAll = prefs.getString(_permissionsKey) != fingerprint;

    final until = now.add(planningHorizon);
    final calendars = {
      for (final c in await repository.getCalendars())
        if (c.visible) c.id: c
    };
    // An alert fires at most this long before its event, or after its start
    // (all-day "the same day at 9:00", an iCalendar alarm after the start).
    const furthest = Duration(minutes: maxReminderMinutes + 24 * 60);
    final range = DateRange(dateOnly(now.subtract(furthest)), until.add(furthest));
    final local = await repository.localReminders();
    final events = (await repository.eventsForRange(range, calendars.keys.toSet()))
        .where((e) => alertingReminders(e, local).isNotEmpty);
    final occurrences = expandEvents(events, calendars, range);
    final snoozes = await _activeSnoozes(now);
    final previous = _loadState();
    if (full && !forceAll) {
      // New process: the alarms are gone if the app was force-stopped or
      // restored from a backup. Checking the next few is enough.
      final pending = [
        ...previous.entries.where((e) => e.value.fireAt > nowMs).map((e) => (id: e.key, at: e.value.fireAt)),
        ...snoozes.map((a) => (id: a.id, at: a.fireAt.millisecondsSinceEpoch)),
      ]..sort((a, b) => a.at.compareTo(b.at));
      final probe = [for (final p in pending.take(10)) p.id];
      forceAll = probe.isNotEmpty && await platform.areScheduled(probe) != true;
    }
    // One slot for the sentinel, and the pending snoozes.
    final cap = (platform.maxPending - 1 - snoozes.length).clamp(0, platform.maxPending);
    final planned = planReminders(
      occurrences: occurrences,
      localReminders: local,
      now: now,
      until: until,
      maxCount: cap,
    );
    final later = planReminders(
      occurrences: occurrences,
      localReminders: local,
      now: now,
      until: until.add(const Duration(days: 7 * 4)),
    );
    final types = {for (final p in later) p.type, for (final s in snoozes) s.type};
    if (!setEquals(types, _plannedTypes.value)) _plannedTypes.value = types;

    final options = alarmOptions;
    final ringSig = '${options.sound}|${options.vibrate}|${options.autoStop.inMinutes}|'
        '${options.snoozeLabel}|${options.showDetails}';
    final alerts = <ReminderAlert>[for (final p in planned) alertFor(p)];
    final signatures = <int, String>{
      // The body also changes with the time zone of the phone.
      for (var i = 0; i < planned.length; i++)
        planned[i].notificationId: '${planned[i].signature}|${alerts[i].body}|${l10n.localeName}|'
            '${planned[i].type == ReminderType.push ? '' : ringSig}',
    };

    // Some reminders are left for later (cap or horizon): remind the user to
    // open the app before the last scheduled alert is over.
    if (later.length > planned.length) {
      final at = planned.length >= cap && planned.isNotEmpty
          ? planned.last.fireAt.add(const Duration(minutes: 1))
          : until;
      alerts.add(ReminderAlert(
        id: sentinelAlertId,
        type: ReminderType.push,
        fireAt: at,
        title: l10n.appTitle,
        body: l10n.remindersSentinel,
        eventId: 'sentinel',
        start: at,
        end: at,
      ));
      signatures[sentinelAlertId] = 'sentinel|${at.millisecondsSinceEpoch}|${l10n.localeName}';
    }

    final next = <int, ({String sig, int fireAt})>{
      for (final a in alerts) a.id: (sig: signatures[a.id]!, fireAt: a.fireAt.millisecondsSinceEpoch),
    };
    // Cancel only alerts that are still pending; fired ones are left alone.
    final toCancel = [
      for (final e in previous.entries)
        if (e.value.fireAt > nowMs && next[e.key]?.sig != e.value.sig) e.key
    ];
    await _addDelivered({
      for (final e in previous.entries)
        if (e.value.fireAt <= nowMs) e.key: e.value.fireAt,
    }, nowMs);
    // Lost while notifications are not allowed: the user is about to be asked.
    final late = perms[ReminderPermission.notifications] == PermissionState.denied
        ? const <PlannedReminder>[]
        : _lateReminders(occurrences, local, now,
            unsure: {for (final e in previous.entries) if (e.value.sig.isEmpty) e.key});
    final toSchedule = [
      for (final a in alerts)
        if (forceAll || previous[a.id]?.sig != next[a.id]!.sig) a,
      for (final p in late)
        // In a moment and as a plain notification: an alarm ringing right
        // after "Save" would be unwanted.
        alertFor(p).copyWith(type: ReminderType.push, fireAt: now.add(const Duration(seconds: 3))),
      if (forceAll) ...snoozes,
    ];
    await prefs.setStringList(_calendarsKey, calendars.keys.toList());
    if (toCancel.isNotEmpty || toSchedule.isNotEmpty) {
      // Remember the ids before touching them: if this run is interrupted,
      // the next one cancels or schedules them again.
      await _saveState({
        for (final id in toCancel) id: (sig: '', fireAt: previous[id]!.fireAt),
        for (final e in next.entries)
          e.key: previous[e.key]?.sig == e.value.sig && !forceAll ? e.value : (sig: '', fireAt: e.value.fireAt),
      });
      if (toCancel.isNotEmpty) await platform.cancel(toCancel);
      if (toSchedule.isNotEmpty) await platform.scheduleAll(toSchedule, options);
      await _addDelivered(
          {for (final p in late) p.notificationId: p.fireAt.millisecondsSinceEpoch}, nowMs);
    }
    await _saveState(next);
    await prefs.setString(_permissionsKey, fingerprint);

    // Test alerts are not planned: keep those still to come.
    _setUpcomingRinging([
      ...alerts,
      ...snoozes,
      ...upcomingRinging.where((a) => testAlertIds.containsValue(a.id) && a.fireAt.isAfter(now)),
    ]);
  }

  /// Reminders whose time passed before they could be scheduled. Those of
  /// calendars that were not there at the previous run are skipped (new
  /// account, calendar shown again). The alerts [unsure] were being scheduled
  /// when the last run was interrupted: twice is better than never.
  List<PlannedReminder> _lateReminders(
      List<EventOccurrence> occurrences, Map<String, List<Reminder>> local, DateTime now,
      {required Set<int> unsure}) {
    final known = prefs.getStringList(_calendarsKey)?.toSet();
    if (known == null) return const [];
    final delivered = _loadDelivered()..removeWhere((id, _) => unsure.contains(id));
    final late = {
      for (final p in overdueReminders(
          occurrences: occurrences, localReminders: local, now: now, within: lateFor))
        if (known.contains(p.occurrence.event.calendarId) && !delivered.containsKey(p.notificationId))
          p.notificationId: p,
    };
    if (late.isEmpty || delivered.isEmpty) return [...late.values];
    // An occurrence edited alone, or an event moved to another calendar, has a
    // new id: its reminder replaces one delivered at the same time, which
    // belongs to no event any more.
    final current = {
      for (final o in occurrences)
        for (final r in alertingReminders(o.event, local))
          PlannedReminder(occurrence: o, reminder: r).notificationId,
    };
    final replaced = [
      for (final e in delivered.entries)
        if (!current.contains(e.key)) e.value,
    ];
    return [
      for (final p in late.values)
        if (!replaced.remove(p.fireAt.millisecondsSinceEpoch)) p,
    ];
  }

  Map<int, ({String sig, int fireAt})> _loadState() {
    try {
      final raw = jsonDecode(prefs.getString(_stateKey) ?? '{}') as Map<String, dynamic>;
      return {
        for (final e in raw.entries)
          int.parse(e.key): (
            sig: (e.value as Map<String, dynamic>)['s'] as String,
            fireAt: (e.value['f'] as num).toInt(),
          ),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveState(Map<int, ({String sig, int fireAt})> state) => prefs.setString(
      _stateKey,
      jsonEncode({
        for (final e in state.entries) '${e.key}': {'s': e.value.sig, 'f': e.value.fireAt},
      }));

  /// Alerts that fired in the last [deliveredFor]: id -> fire time (ms).
  Map<int, int> _loadDelivered() {
    try {
      final raw = jsonDecode(prefs.getString(_deliveredKey) ?? '{}') as Map<String, dynamic>;
      return {for (final e in raw.entries) int.parse(e.key): (e.value as num).toInt()};
    } catch (_) {
      return {};
    }
  }

  Future<void> _addDelivered(Map<int, int> fired, int nowMs) async {
    final delivered = _loadDelivered();
    final before = delivered.length;
    final oldest = nowMs - deliveredFor.inMilliseconds;
    delivered
      ..addAll(fired)
      ..removeWhere((_, at) => at <= oldest);
    if (fired.isEmpty && delivered.length == before) return;
    await prefs.setString(_deliveredKey, jsonEncode({for (final e in delivered.entries) '${e.key}': e.value}));
  }

  // ---------------------------------------------------------------------------
  // Snooze
  // ---------------------------------------------------------------------------

  Map<int, ReminderAlert> _loadAlerts(String key) {
    try {
      final raw = jsonDecode(prefs.getString(key) ?? '{}') as Map<String, dynamic>;
      return {
        for (final e in raw.entries) int.parse(e.key): ?ReminderAlert.fromPayload(e.value as String?),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveAlerts(String key, Map<int, ReminderAlert> alerts) =>
      prefs.setString(key, jsonEncode({for (final e in alerts.entries) '${e.key}': e.value.toPayload()}));

  /// Snoozes, including those made from a notification while the app was
  /// not running (recorded by the platform).
  Future<Map<int, ReminderAlert>> _allSnoozes() async {
    final snoozes = _loadAlerts(_snoozesKey);
    final background = await platform.takeBackgroundSnoozes();
    if (background.isEmpty) return snoozes;
    snoozes.addAll({for (final a in background) a.id: a});
    await _saveAlerts(_snoozesKey, snoozes);
    return snoozes;
  }

  /// Whether an event still starts when the one of [alert] did. It can have
  /// another id and title by now: one occurrence edited alone, another
  /// calendar… Any event at that time will do: an alarm too many is better than
  /// one missing.
  Future<bool> _stillStarts(ReminderAlert alert) async {
    final calendars = {for (final c in await repository.getCalendars()) c.id: c};
    final range = DateRange(alert.start, alert.start.add(const Duration(minutes: 1)));
    final events = await repository.eventsForRange(range, calendars.keys.toSet());
    return expandEvents(events, calendars, range).any((o) => o.start.isAtSameMomentAs(alert.start));
  }

  /// Pending snoozes; those whose event was deleted or postponed are cancelled.
  Future<List<ReminderAlert>> _activeSnoozes(DateTime now) async {
    final snoozes = await _allSnoozes();
    final keep = <int, ReminderAlert>{};
    final gone = <int>[];
    final fired = <int, int>{};
    for (final e in snoozes.entries) {
      if (!e.value.fireAt.isAfter(now)) {
        fired[e.key] = e.value.fireAt.millisecondsSinceEpoch;
        if (e.value.eventId == 'test') await _saveTest(e.value);
        continue;
      }
      if (e.value.eventId == 'test' || await _stillStarts(e.value)) {
        keep[e.key] = e.value;
      } else {
        gone.add(e.key);
      }
    }
    if (gone.isNotEmpty) await platform.cancel(gone);
    await _addDelivered(fired, now.millisecondsSinceEpoch);
    if (keep.length != snoozes.length) await _saveAlerts(_snoozesKey, keep);
    return keep.values.toList();
  }

  /// Stops [alert] and delivers it again after the snooze delay.
  Future<DateTime> snooze(ReminderAlert alert) async {
    await platform.stop(alert.id);
    final at = _clock().add(alarmOptions.snooze);
    // Distinct id, tracked separately from planned alerts.
    final snoozed = alert.copyWith(id: snoozedAlertId(alert.id), fireAt: at);
    await platform.schedule(snoozed, alarmOptions);
    final snoozes = await _allSnoozes()
      ..[snoozed.id] = snoozed;
    await _saveAlerts(_snoozesKey, snoozes);
    _setUpcomingRinging([...upcomingRinging.where((a) => a.id != snoozed.id), snoozed]);
    return at;
  }

  Future<void> stop(ReminderAlert alert) => platform.stop(alert.id);

  /// Ends [alert] when nobody answered.
  Future<void> expire(ReminderAlert alert) => platform.expire(alert, alarmOptions);

  /// Whether [alert] fired so recently that it should still ring.
  bool isRecent(ReminderAlert alert) => !_clock().isAfter(alert.fireAt.add(alarmOptions.autoStop));

  /// Whether [id] is an alert this app scheduled, still to come or delivered
  /// in the last [deliveredFor].
  Future<bool> isKnownAlert(int id) async =>
      _loadState().containsKey(id) ||
      _loadDelivered().containsKey(id) ||
      _recentTests().containsKey(id) ||
      (await _allSnoozes()).containsKey(id);

  /// The alert behind [claimed], as received from the system. On Android any
  /// app can send the launch intent with a made-up payload: null unless this
  /// app scheduled the alert or it is really displayed, and the texts come
  /// from the event rather than from the intent.
  Future<ReminderAlert?> verify(ReminderAlert claimed) async {
    final own = (await _allSnoozes())[claimed.id] ?? _recentTests()[claimed.id];
    if (own != null) return own;
    final known = await isKnownAlert(claimed.id);
    if (known) {
      final event = await repository.getEvent(claimed.eventId);
      if (event != null) return claimed.describedBy(event, untitled: localizations().noTitle);
    }
    return await platform.isRinging(claimed.id) == true ? claimed : null;
  }

  /// Test alerts sent a moment ago, by id.
  Map<int, ReminderAlert> _recentTests() =>
      _loadAlerts(_testsKey)..removeWhere((_, a) => !isRecent(a));

  Future<void> _saveTest(ReminderAlert alert) =>
      _saveAlerts(_testsKey, _recentTests()..[alert.id] = alert);

  /// Delivers a sample alert of [type] in 5 seconds.
  Future<void> scheduleTest(ReminderType type, {Locale? locale}) async {
    final l10n = localizations(locale);
    await initializeDateFormatting(l10n.localeName);
    final now = _clock();
    final start = DateTime(now.year, now.month, now.day, now.hour + 1);
    final event = CalendarEvent(
      id: 'test',
      calendarId: 'test',
      title: l10n.testEventTitle,
      start: start,
      end: start.add(const Duration(hours: 1)),
    );
    final occurrence = EventOccurrence(
        event: event, start: event.start, end: event.end, color: const Color(0x00000000));
    final alert = alertFor(PlannedReminder(occurrence: occurrence, reminder: Reminder(0, type)), locale: locale)
        .copyWith(id: testAlertIds[type], fireAt: now.add(const Duration(seconds: 5)));
    await _saveTest(alert);
    await platform.cancel([alert.id]);
    await platform.schedule(alert, alarmOptions);
    _setUpcomingRinging([...upcomingRinging.where((a) => a.id != alert.id), alert]);
  }
}
