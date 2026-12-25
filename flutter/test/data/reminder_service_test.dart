import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/reminders/notifications_reminder_platform.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/data/reminders/reminder_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminder_planner.dart';
import 'package:timefix/domain/reminder_settings.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// Records schedule / cancel calls.
class RecordingPlatform extends FakeReminderPlatform {
  final List<int> scheduleCalls = [];
  final List<int> cancelCalls = [];
  Duration delay = Duration.zero;

  /// Number of alerts accepted before the process "dies".
  int? failAfter;

  @override
  Future<void> schedule(ReminderAlert alert, AlarmOptions options) async {
    if (failAfter case final left?) {
      if (left == 0) throw StateError('killed');
      failAfter = left - 1;
    }
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    scheduleCalls.add(alert.id);
    await super.schedule(alert, options);
  }

  @override
  Future<void> cancel(Iterable<int> ids) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    cancelCalls.addAll(ids);
    await super.cancel(ids);
  }
}

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  var now = DateTime(2026, 11, 10, 8);
  late InMemoryCalendarRepository repo;
  late RecordingPlatform platform;
  late ReminderService service;
  var settings = ReminderSettings.defaults;

  ReminderService newService() => ReminderService(
        platform: platform,
        repository: repo,
        prefs: service.prefs,
        settings: () => settings,
        horizon: const Duration(days: 7),
        clock: () => now,
      );

  setUp(() async {
    now = DateTime(2026, 11, 10, 8);
    SharedPreferences.setMockInitialValues({});
    repo = InMemoryCalendarRepository();
    await repo.upsertSource(const CalendarSource(id: 's', type: SourceType.local, name: 'L'));
    await repo.upsertCalendar(const CalendarInfo(id: 'c', sourceId: 's', name: 'C', color: Colors.blue));
    platform = RecordingPlatform();
    settings = ReminderSettings.defaults;
    service = ReminderService(
      platform: platform,
      repository: repo,
      prefs: await SharedPreferences.getInstance(),
      settings: () => settings,
      horizon: const Duration(days: 7),
      clock: () => now,
    );
  });

  CalendarEvent event(String id, DateTime start, List<Reminder> reminders, {String? rrule}) => CalendarEvent(
        id: id,
        calendarId: 'c',
        title: 'Event $id',
        location: 'Salle B',
        start: start,
        end: start.add(const Duration(hours: 1)),
        reminders: reminders,
        rrule: rrule,
      );

  test('schedules alerts in the horizon with text, only once', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [
      Reminder(30, ReminderType.alarm),
      Reminder(10, ReminderType.push),
    ]));
    await repo.upsertEvent(event('far', DateTime(2026, 12, 25, 9), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    expect(platform.scheduled, hasLength(2));
    final alarm = platform.scheduled.values.firstWhere((a) => a.type == ReminderType.alarm);
    expect(alarm.fireAt, DateTime(2026, 11, 10, 13, 30));
    expect(alarm.title, 'Event a');
    expect(alarm.body, contains('Salle B'));
    expect(service.upcomingRinging.single.id, alarm.id);

    // Nothing changed: nothing is scheduled again.
    platform.scheduleCalls.clear();
    await service.reschedule();
    expect(platform.scheduleCalls, isEmpty);
    expect(platform.cancelCalls, isEmpty);
  });

  test('changes cancel only the affected alerts', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await repo.upsertEvent(event('b', DateTime(2026, 11, 11, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    final idA = platform.scheduled.values.firstWhere((x) => x.eventId == 'a').id;
    final idB = platform.scheduled.values.firstWhere((x) => x.eventId == 'b').id;
    platform.scheduleCalls.clear();
    platform.cancelCalls.clear();

    // Rename a, delete b.
    await repo.upsertEvent((await repo.getEvent('a'))!.copyWith(title: 'Renamed'));
    await repo.deleteEvent('b');
    await service.reschedule();
    expect(platform.cancelCalls.toSet(), {idA, idB});
    expect(platform.scheduleCalls, [idA]);
    expect(platform.scheduled[idA]!.title, 'Renamed');
    expect(platform.scheduled.containsKey(idB), isFalse);
  });

  test('alarm settings changes reschedule alarms only', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [
      Reminder(30, ReminderType.alarm),
      Reminder(10, ReminderType.push),
    ]));
    await service.reschedule();
    platform.scheduleCalls.clear();
    settings = settings.copyWith(alarmSound: 'digital');
    await service.reschedule();
    expect(platform.scheduleCalls, hasLength(1));
    expect(platform.scheduled[platform.scheduleCalls.single]!.type, ReminderType.alarm);
  });

  test('recurring events, hidden calendars and the platform cap', () async {
    await repo.upsertEvent(event('daily', DateTime(2026, 11, 1, 9), const [Reminder(15, ReminderType.push)],
        rrule: 'FREQ=DAILY'));
    await service.reschedule();
    // 10 Nov 8:45 … 16 Nov 8:45 → 7 within 7 days, plus the "open the app"
    // sentinel because later occurrences are not scheduled yet.
    final daily = platform.scheduled.values.where((a) => a.eventId == 'daily').toList();
    expect(daily, hasLength(7));
    final sentinel = platform.scheduled[sentinelAlertId]!;
    expect(sentinel.fireAt, now.add(const Duration(days: 7)));

    platform.maxPending = 3;
    await service.reschedule();
    // 2 alerts + the sentinel right after the last one.
    expect(platform.scheduled.values.where((a) => a.eventId == 'daily'), hasLength(2));
    expect(platform.scheduled[sentinelAlertId]!.fireAt, DateTime(2026, 11, 11, 8, 46));

    await repo.upsertCalendar((await repo.getCalendar('c'))!.copyWith(visible: false));
    await service.reschedule();
    expect(platform.scheduled, isEmpty);
  });

  test('snooze and test alerts use their own ids and survive rescheduling', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(30, ReminderType.alarm)]));
    await service.reschedule();
    final alert = platform.scheduled.values.single;
    final at = await service.snooze(alert);
    expect(at, now.add(const Duration(minutes: 10)));
    expect(platform.stopped, [alert.id]);
    expect(platform.scheduled, hasLength(2));
    await service.scheduleTest(ReminderType.fullScreen, locale: const Locale('fr'));
    expect(platform.scheduled[testAlertIds[ReminderType.fullScreen]]!.title, 'Test TimeFix');
    await service.reschedule();
    expect(platform.scheduled, hasLength(3));
    final snoozeId = platform.scheduled.keys.firstWhere((id) => id != alert.id && id != 102);
    expect(await service.isKnownAlert(snoozeId), isTrue);
    expect(service.upcomingRinging.map((a) => a.id), contains(snoozeId));

    // The event is deleted: its snooze is cancelled too.
    await repo.deleteEvent('a');
    await service.reschedule();
    expect(platform.scheduled.containsKey(snoozeId), isFalse);
  });

  test('a snooze follows the occurrence, not the id of its event', () async {
    final start = DateTime(2026, 11, 10, 9);
    const before = [Reminder(30, ReminderType.alarm)];
    final series = event('series', start, before, rrule: 'FREQ=DAILY');
    await repo.upsertEvent(series);
    await service.reschedule();
    final alarm = platform.scheduled.values.firstWhere((a) => a.start == start);
    now = DateTime(2026, 11, 10, 8, 31);
    final id = snoozedAlertId(alarm.id);
    await service.snooze(alarm);
    // The occurrence was edited alone: it is another event, at the same time.
    await repo.upsertEvent(series.copyWith(exdates: [start]));
    await repo.upsertEvent(event('alone', start, before));
    await service.reschedule();
    expect(platform.scheduled, contains(id));
    // It is postponed: nothing starts at 9:00 any more.
    await repo.upsertEvent(event('alone', DateTime(2026, 11, 10, 18), before));
    await service.reschedule();
    expect(platform.scheduled, isNot(contains(id)));
    expect(service.upcomingRinging.map((a) => a.id), isNot(contains(id)));
  });

  test('alerts that already fired are never cancelled', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [
      Reminder(30, ReminderType.alarm),
      Reminder(0, ReminderType.push),
    ]));
    await service.reschedule();
    final alarmId = platform.scheduled.values.firstWhere((a) => a.type == ReminderType.alarm).id;
    platform.cancelCalls.clear();

    // 13:30:03: the alarm is ringing; the app opens and reschedules.
    now = DateTime(2026, 11, 10, 13, 30, 3);
    await service.reschedule();
    expect(platform.cancelCalls, isNot(contains(alarmId)));

    // Even when the event is then deleted, the ringing alarm is left alone
    // (only the still-pending push alert is cancelled).
    await repo.deleteEvent('a');
    await service.reschedule();
    expect(platform.cancelCalls, isNot(contains(alarmId)));
    expect(platform.cancelCalls, hasLength(1));
  });

  test('a new process schedules everything again (force-stop, restored backup)', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    final scheduled = platform.scheduled.length;
    // The OS lost the alarms but the saved state says they exist.
    platform.scheduled.clear();
    platform.scheduleCalls.clear();
    await newService().reschedule();
    expect(platform.scheduled, hasLength(scheduled));
  });

  test('a new process leaves alerts alone when they are still scheduled', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    platform.scheduleCalls.clear();
    await newService().reschedule();
    expect(platform.scheduleCalls, isEmpty);
  });

  test('a permission change schedules everything again', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(30, ReminderType.alarm)]));
    await service.reschedule();
    platform.scheduleCalls.clear();
    await service.reschedule();
    expect(platform.scheduleCalls, isEmpty);
    platform.granted[ReminderPermission.alarmKit] = PermissionState.denied;
    await service.reschedule();
    expect(platform.scheduleCalls, hasLength(1));
  });

  test('rescheduleAll during a running reschedule loses nothing', () async {
    final slow = RecordingPlatform()..delay = const Duration(milliseconds: 5);
    final svc = ReminderService(
      platform: slow,
      repository: repo,
      prefs: service.prefs,
      settings: () => settings,
      horizon: const Duration(days: 7),
      clock: () => now,
    );
    for (var i = 0; i < 5; i++) {
      await repo.upsertEvent(event('e$i', DateTime(2026, 11, 11 + i, 9), const [
        Reminder(10, ReminderType.push),
        Reminder(30, ReminderType.alarm),
      ]));
    }
    await svc.reschedule();
    settings = settings.copyWith(alarmSound: 'gentle');
    final a = svc.reschedule();
    final b = svc.rescheduleAll();
    await Future.wait([a, b]);
    expect(slow.scheduled.values.where((x) => x.eventId.startsWith('e')), hasLength(10));
  });

  test('unknown ids are not trusted', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    final id = platform.scheduled.values.first.id;
    expect(await service.isKnownAlert(id), isTrue);
    expect(await service.isKnownAlert(99999), isFalse);
    // The ids of the test alerts are in the source code: known only once sent.
    for (final id in testAlertIds.values) {
      expect(await service.isKnownAlert(id), isFalse);
    }
    expect(await service.isKnownAlert(sentinelAlertId), isFalse);
  });

  test('a test alert is known until it stops ringing', () async {
    final id = testAlertIds[ReminderType.alarm]!;
    await service.scheduleTest(ReminderType.alarm, locale: const Locale('en'));
    expect(await service.isKnownAlert(id), isTrue);
    now = now.add(Duration(minutes: settings.autoStopMinutes));
    expect(await newService().isKnownAlert(id), isTrue);
    now = now.add(const Duration(seconds: 6));
    expect(await service.isKnownAlert(id), isFalse);
  });

  test('the texts of a response come from the event, not from the intent', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(30, ReminderType.alarm)]));
    await service.reschedule();
    final alert = platform.scheduled.values.single;
    final claimed = ReminderAlert(id: alert.id, type: alert.type, fireAt: alert.fireAt, title: 'Appelez le 0899…',
        body: '', location: 'https://example.com', eventId: 'a', start: alert.start, end: alert.end);
    final verified = await service.verify(claimed);
    expect((verified!.title, verified.location), ('Event a', 'Salle B'));

    // Unknown id, or known id with another event: nothing to show, unless
    // the system really displays the alert (its event was just deleted).
    platform.displayed = {};
    expect(await service.verify(claimed.copyWith(id: 99999)), isNull);
    await repo.deleteEvent('a');
    expect(await service.verify(alert), isNull);
    platform.displayed = {alert.id};
    expect((await service.verify(alert))!.title, 'Event a');

    // A snoozed alert is remembered as it was.
    final snoozed = alert.copyWith(id: 4242, fireAt: now.add(const Duration(minutes: 5)));
    platform.backgroundSnoozes.add(snoozed);
    expect((await service.verify(claimed.copyWith(id: 4242)))!.title, 'Event a');
  });

  test('events that already started are planned until their last alert', () async {
    // 10 Nov, 8:00. All-day event of today: "the same day at 9:00".
    await repo.upsertEvent(CalendarEvent(id: 'day', calendarId: 'c', title: 'Day', start: DateTime(2026, 11, 10),
        end: DateTime(2026, 11, 11), allDay: true, reminders: const [Reminder(-9 * 60, ReminderType.push)]));
    // Alarms after the start, as written by other calendar applications.
    await repo.upsertEvent(event('5days', DateTime(2026, 11, 5, 10), const [Reminder(-5 * 24 * 60, ReminderType.push)]));
    await repo.upsertEvent(
        event('4weeks', DateTime(2026, 10, 13, 12), const [Reminder(-maxReminderMinutes, ReminderType.alarm)]));
    await service.reschedule();
    expect({for (final a in platform.scheduled.values) a.eventId: a.fireAt}, {
      'day': DateTime(2026, 11, 10, 9),
      '5days': DateTime(2026, 11, 10, 10),
      '4weeks': DateTime(2026, 11, 10, 12),
    });
  });

  test('a declined invitation does not alert, except as chosen on this device', () async {
    CalendarEvent invitation(String id, AttendeeStatus answer) => CalendarEvent(
        id: id,
        calendarId: 'c',
        title: id,
        start: DateTime(2026, 11, 10, 14),
        end: DateTime(2026, 11, 10, 15),
        selfResponse: answer,
        reminders: const [Reminder(10, ReminderType.push)]);
    await repo.upsertEvent(invitation('yes', AttendeeStatus.accepted));
    await repo.upsertEvent(invitation('no', AttendeeStatus.declined));
    await service.reschedule();
    expect(platform.scheduled.values.map((a) => a.eventId), ['yes']);
    await repo.setLocalReminders('no', const [Reminder(60, ReminderType.alarm)]);
    await service.reschedule();
    expect({for (final a in platform.scheduled.values) (a.eventId, a.type)},
        {('yes', ReminderType.push), ('no', ReminderType.alarm)});
    // Accepted in the end: the reminder comes back.
    await repo.upsertEvent(invitation('no', AttendeeStatus.accepted));
    await service.reschedule();
    expect(platform.scheduled, hasLength(3));
  });

  test('a reminder already due is delivered at once, once', () async {
    await service.reschedule(); // the calendar is known from now on
    platform.scheduleCalls.clear();
    // Created at 8:00 for 8:20 with "30 minutes before", "1 day before".
    await repo.upsertEvent(event('soon', DateTime(2026, 11, 10, 8, 20), const [
      Reminder(30, ReminderType.alarm),
      Reminder(24 * 60, ReminderType.push),
    ]));
    await service.reschedule();
    final late = platform.scheduled.values.single;
    expect((late.type, late.title), (ReminderType.push, 'Event soon'), reason: 'not an alarm');
    expect(late.fireAt.difference(now), lessThan(const Duration(seconds: 10)));
    expect(late.fireAt.isAfter(now), isTrue);

    platform.scheduleCalls.clear();
    now = now.add(const Duration(seconds: 1));
    await service.reschedule();
    now = now.add(const Duration(minutes: 5));
    await newService().reschedule();
    expect(platform.scheduleCalls, isEmpty);
    expect(await service.isKnownAlert(late.id), isTrue);
  });

  test('a late reminder is not lost while notifications are not allowed', () async {
    await service.reschedule();
    platform.granted[ReminderPermission.notifications] = PermissionState.denied;
    await repo.upsertEvent(event('soon', DateTime(2026, 11, 10, 8, 20), const [Reminder(30, ReminderType.push)]));
    await service.reschedule();
    expect(platform.scheduled, isEmpty);
    // The user answers the question that follows "Save".
    platform.granted[ReminderPermission.notifications] = PermissionState.granted;
    now = now.add(const Duration(seconds: 20));
    await service.reschedule();
    expect(platform.scheduled.values.map((a) => a.title), ['Event soon']);
  });

  test('a late reminder that could not be scheduled is tried again', () async {
    await service.reschedule();
    await repo.upsertEvent(event('soon', DateTime(2026, 11, 10, 8, 20), const [Reminder(30, ReminderType.push)]));
    platform.failAfter = 0;
    await expectLater(service.reschedule(), throwsStateError);
    platform.failAfter = null;
    await newService().reschedule();
    expect(platform.scheduled.values.map((a) => a.title), ['Event soon']);
  });

  test('a reminder due before the next run after an interrupted one is not lost', () async {
    await service.reschedule();
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 9), const [Reminder(30, ReminderType.push)]));
    platform.failAfter = 0;
    await expectLater(service.reschedule(), throwsStateError);
    platform.failAfter = null;
    now = DateTime(2026, 11, 10, 8, 40);
    await newService().reschedule();
    expect(platform.scheduled.values.map((a) => a.title), ['Event a']);
    platform.scheduleCalls.clear();
    await newService().reschedule();
    expect(platform.scheduleCalls, isEmpty);
  });

  test('a reminder that fired is not delivered again when its event gets another id', () async {
    await repo.upsertCalendar(const CalendarInfo(id: 'd', sourceId: 's', name: 'D', color: Colors.red));
    const before = [Reminder(30, ReminderType.push)];
    final start = DateTime(2026, 11, 10, 9);
    await repo.upsertEvent(event('moved', start, before));
    await repo.upsertEvent(event('begins', DateTime(2026, 11, 10, 8, 30), const [Reminder(0, ReminderType.push)]));
    await service.reschedule();
    now = DateTime(2026, 11, 10, 8, 35); // both fired at 8:30
    platform.scheduled.clear();
    await service.reschedule();
    // Moved to another calendar.
    await repo.deleteEvent('moved');
    await repo.upsertEvent(event('moved again', start, before).copyWith(calendarId: 'd'));
    await service.reschedule();
    expect(platform.scheduled, isEmpty);
    // Another event with a reminder at the same time still gets it.
    await repo.upsertEvent(event('other', start, before));
    await service.reschedule();
    expect(platform.scheduled.values.map((a) => a.title), ['Event other']);
  });

  test('no late notification for started events, new accounts or alerts that fired', () async {
    // First run of the app: the calendar and its events arrive together.
    await repo.upsertEvent(event('first', DateTime(2026, 11, 10, 8, 20), const [Reminder(30, ReminderType.push)]));
    await service.reschedule();
    expect(platform.scheduled, isEmpty);
    // Already started.
    await repo.upsertEvent(event('begun', DateTime(2026, 11, 10, 7, 55), const [Reminder(10, ReminderType.push)]));
    // Fires while the app is closed.
    await repo.upsertEvent(event('fired', DateTime(2026, 11, 10, 9), const [Reminder(30, ReminderType.push)]));
    await repo.deleteEvent('first');
    await service.reschedule();
    platform.scheduleCalls.clear();
    now = DateTime(2026, 11, 10, 8, 31);
    await newService().reschedule();
    expect(platform.scheduleCalls, isEmpty);
  });

  test('alerts are rescheduled when their text changes with the time zone', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    final id = platform.scheduled.keys.single;
    platform.scheduleCalls.clear();
    // The state as saved when the phone was one time zone away: same instant,
    // another hour in the text.
    const key = 'scheduledReminders.v2';
    final body = platform.scheduled[id]!.body;
    final elsewhere = service.prefs.getString(key)!.replaceAll(body, body.replaceAll('2:00', '3:00'));
    expect(elsewhere, isNot(service.prefs.getString(key)));
    await service.prefs.setString(key, elsewhere);
    await service.reschedule();
    expect(platform.scheduleCalls, [id]);
  });

  test('an interrupted run loses no alert', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await repo.upsertEvent(event('b', DateTime(2026, 11, 11, 14), const [Reminder(10, ReminderType.push)]));
    platform.failAfter = 1;
    await expectLater(service.reschedule(), throwsStateError);
    final scheduled = platform.scheduled.keys.single;
    platform.failAfter = null;
    // The event of the alert that was scheduled is deleted before the next run.
    final eventId = platform.scheduled[scheduled]!.eventId;
    await repo.deleteEvent(eventId);
    await newService().reschedule();
    expect(platform.scheduled.values.map((a) => a.eventId), [eventId == 'a' ? 'b' : 'a']);
  });

  test('alerts scheduled by the background refresh are known to the open app', () async {
    await service.reschedule();
    // Another isolate has its own cache of the preferences: this replaces
    // what is stored, not what the service has read.
    final orphan = ReminderAlert(id: 5555, type: ReminderType.alarm, fireAt: DateTime(2026, 11, 10, 20),
        title: 'Deleted since', body: '', eventId: 'gone', start: now, end: now);
    platform.scheduled[5555] = orphan;
    SharedPreferences.setMockInitialValues({
      'scheduledReminders.v2': jsonEncode({'5555': {'s': 'x', 'f': orphan.fireAt.millisecondsSinceEpoch}}),
    });
    await service.reschedule();
    expect(platform.scheduled, isEmpty);
  });

  test('kinds of planned reminders are published', () async {
    expect(service.plannedTypesListenable.value, isEmpty);
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [
      Reminder(10, ReminderType.push),
      Reminder(30, ReminderType.alarm),
    ]));
    await service.reschedule();
    expect(service.plannedTypesListenable.value, {ReminderType.push, ReminderType.alarm});
    await repo.deleteEvent('a');
    await service.reschedule();
    expect(service.plannedTypesListenable.value, isEmpty);
  });

  test('Android alarms carry all that is needed to ring without the app', () async {
    settings = settings.copyWith(alarmSound: 'digital', autoStopMinutes: 2, snoozeMinutes: 15, lockScreenDetails: false);
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [
      Reminder(30, ReminderType.alarm),
      Reminder(10, ReminderType.push),
    ]));
    await service.reschedule();
    final batch = androidAlarmBatch(platform.scheduled.values, service.alarmOptions);
    final options = batch['options']! as Map<String, Object?>;
    expect((options['sound'], options['autoStopMs'], options['snoozeMs'], options['showDetails']),
        ('digital', 120000, 900000, false));
    expect(options.values.whereType<String>().where((s) => s.isEmpty), isEmpty, reason: 'every text is given');
    final alarm = (batch['alarms']! as List).single as Map<String, Object?>;
    final alert = platform.scheduled.values.firstWhere((a) => a.type == ReminderType.alarm);
    expect((alarm['id'], alarm['at'], alarm['title'], alarm['snoozeId']),
        (alert.id, DateTime(2026, 11, 10, 13, 30).millisecondsSinceEpoch, 'Event a', snoozedAlertId(alert.id)));
    expect(decodeReminderPayload(alarm['payload'] as String?)!.alert.fireAt, alert.fireAt);
  });

  test('delivered alerts stay known for a week after they fired', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(10, ReminderType.push)]));
    await service.reschedule();
    final id = platform.scheduled.values.single.id;
    // Fired at 13:50; the app reschedules (resume, sync) before the tap.
    now = DateTime(2026, 11, 10, 13, 55);
    await service.reschedule();
    await newService().reschedule();
    expect(await service.isKnownAlert(id), isTrue);
    expect(platform.cancelCalls, isNot(contains(id)));
    // A week later it is forgotten.
    now = DateTime(2026, 11, 17, 14);
    await service.reschedule();
    expect(await service.isKnownAlert(id), isFalse);
  });

  test('snoozes made from a notification are tracked', () async {
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(30, ReminderType.alarm)]));
    await service.reschedule();
    final alert = platform.scheduled.values.single;
    // "Snooze" tapped on the notification while the app was not running.
    final snoozed = alert.copyWith(id: 4242, fireAt: DateTime(2026, 11, 10, 13, 40));
    platform.scheduled[snoozed.id] = snoozed;
    platform.backgroundSnoozes.add(snoozed);
    expect(await service.isKnownAlert(4242), isTrue);
    await service.reschedule();
    expect(service.upcomingRinging.map((a) => a.id), contains(4242));
    // Its event is deleted: the snooze is cancelled with it.
    await repo.deleteEvent('a');
    await service.reschedule();
    expect(platform.scheduled.containsKey(4242), isFalse);
  });

  test('changes of the upcoming ringing alerts are notified', () async {
    var changes = 0;
    service.upcomingRingingListenable.addListener(() => changes++);
    await repo.upsertEvent(event('a', DateTime(2026, 11, 10, 14), const [Reminder(30, ReminderType.alarm)]));
    await service.reschedule();
    expect(changes, 1);
    await service.snooze(platform.scheduled.values.single);
    expect(changes, 2);
    await service.scheduleTest(ReminderType.alarm, locale: const Locale('en'));
    expect(changes, 3);
    expect(service.upcomingRinging.first.id, testAlertIds[ReminderType.alarm]);
    // A reschedule keeps the test alert that is still to come.
    await service.reschedule();
    expect(service.upcomingRinging.map((a) => a.id), contains(testAlertIds[ReminderType.alarm]));
  });

  test('device-only reminders are scheduled', () async {
    await repo.upsertEvent(event('ro', DateTime(2026, 11, 12, 9), const []));
    await repo.setLocalReminders('ro', const [Reminder(60, ReminderType.fullScreen)]);
    await service.reschedule();
    expect(platform.scheduled.values.single.fireAt, DateTime(2026, 11, 12, 8));
  });

  test('notification payload round trip keeps alert and options', () {
    final alert = ReminderAlert(
      id: 1234,
      type: ReminderType.alarm,
      fireAt: now,
      title: 'Vol',
      body: '10:00 – 11:00',
      eventId: 'ev',
      start: DateTime(2026, 11, 10, 10),
      end: DateTime(2026, 11, 10, 11),
      location: 'CDG',
    );
    const options = AlarmOptions(
      sound: 'gentle',
      vibrate: false,
      autoStop: Duration(minutes: 2),
      snooze: Duration(minutes: 15),
      snoozeLabel: 'Répéter (15 min)',
    );
    final payload = encodeReminderPayload(alert, options, ios: true);
    expect(payload, startsWith('ring:'));
    final back = decodeReminderPayload(payload)!;
    expect((back.alert.id, back.alert.type, back.alert.title, back.alert.location, back.alert.start, back.alert.fireAt),
        (1234, ReminderType.alarm, 'Vol', 'CDG', DateTime(2026, 11, 10, 10), now));
    expect((back.options!.sound, back.options!.vibrate, back.options!.snooze, back.options!.snoozeLabel),
        ('gentle', false, const Duration(minutes: 15), 'Répéter (15 min)'));
    expect(decodeReminderPayload('garbage'), isNull);
    // Only iOS alarms need the options: their notification schedules itself
    // again without the app.
    expect(decodeReminderPayload(encodeReminderPayload(alert, options, ios: false))!.options, isNull);
    final push = encodeReminderPayload(alert.copyWith(type: ReminderType.push), options, ios: true);
    expect(push, startsWith('rem:'));
    expect(decodeReminderPayload(push)!.options, isNull);
  });
}
