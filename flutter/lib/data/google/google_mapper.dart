import 'dart:convert';

import 'package:googleapis/calendar/v3.dart' as gcal;

import '../../core/colors.dart';
import '../../core/time_zone.dart';
import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import '../../domain/reminders.dart';
import 'google_patch.dart';

/// Conversions between Google Calendar API objects and app models.
class GoogleMapper {
  static String eventId(String calendarId, String remoteId) =>
      '$calendarId|$remoteId';

  /// Google only stores "popup" reminders in minutes before the start, at
  /// most 5 per event, up to 4 weeks.
  static bool isGoogleReminder(Reminder r) =>
      r.type == ReminderType.push && r.minutesBefore >= 0 && r.minutesBefore <= maxReminderMinutes;

  static List<Reminder> remindersFrom(List<gcal.EventReminder>? reminders) => Reminder.normalize([
        for (final r in reminders ?? const <gcal.EventReminder>[])
          if (r.method == 'popup' && r.minutes != null) Reminder(r.minutes!, ReminderType.push),
      ]);

  /// Returns null for cancelled events or events without dates.
  /// [calendarDefaults] are the calendar's default reminders, used when the
  /// event says `useDefault`.
  static CalendarEvent? fromGoogle(gcal.Event e, String calendarId,
      {List<Reminder> calendarDefaults = const []}) {
    if (e.status == 'cancelled' || e.id == null) return null;
    final s = e.start, en = e.end;
    if (s == null) return null;
    final allDay = s.date != null;
    DateTime start, end;
    if (allDay) {
      start = _localDate(s.date!);
      final ed = en?.date;
      end = ed == null ? DateTime(start.year, start.month, start.day + 1) : _localDate(ed);
    } else {
      if (s.dateTime == null) return null;
      start = s.dateTime!.toLocal();
      end = (en?.dateTime ?? s.dateTime!).toLocal();
    }
    final original = e.originalStartTime;
    String? rrule;
    final exdates = <DateTime>[], rdates = <DateTime>[];
    for (final line in e.recurrence ?? const <String>[]) {
      switch (_recurrenceName(line)) {
        case 'RRULE':
          rrule = line.substring(6);
        case 'EXDATE':
          exdates.addAll(_dates(line, allDay: allDay, timeZone: s.timeZone));
        case 'RDATE':
          rdates.addAll(_dates(line, allDay: allDay, timeZone: s.timeZone));
      }
    }
    // Meeting rooms are guests too.
    final guests = (e.attendees ?? const <gcal.EventAttendee>[]).where((a) => a.resource != true);
    return CalendarEvent(
      id: eventId(calendarId, e.id!),
      calendarId: calendarId,
      remoteId: e.id,
      recurringRemoteId: e.recurringEventId,
      title: e.summary ?? '',
      description: e.description,
      location: e.location,
      start: start,
      end: end,
      allDay: allDay,
      timeZone: s.timeZone,
      // The calendar is downloaded instance by instance: only a series asked
      // for by its id has a rule.
      rrule: rrule,
      exdates: exdates,
      rdates: rdates,
      recurrenceId: original?.date != null ? _localDate(original!.date!) : original?.dateTime?.toLocal(),
      recurrenceIdIsDate: original == null ? null : original.date != null,
      attendees: [
        for (final a in guests)
          EventAttendee(
            email: a.email ?? '',
            name: a.displayName,
            status: AttendeeStatus.fromName(a.responseStatus) ?? AttendeeStatus.needsAction,
            isOrganizer: a.organizer ?? false,
            isSelf: a.self ?? false,
          ),
      ],
      selfResponse: AttendeeStatus.fromName(guests.where((a) => a.self ?? false).firstOrNull?.responseStatus),
      color: colorForGoogleEventColorId(e.colorId),
      // The calendar defaults returned by the API are those of timed events;
      // all-day defaults are not exposed.
      reminders: (e.reminders?.useDefault ?? false)
          ? (allDay ? const <Reminder>[] : calendarDefaults)
          : remindersFrom(e.reminders?.overrides),
      updatedAt: e.updated?.toLocal(),
    );
  }

  static DateTime _localDate(DateTime d) => DateTime(d.year, d.month, d.day);

  /// "EXDATE" for "EXDATE;TZID=Europe/Paris:20261104T090000".
  static String _recurrenceName(String line) => line.split(RegExp('[:;]')).first.toUpperCase();

  /// Dates of an EXDATE or RDATE line, for an event of the given type.
  static List<DateTime> _dates(String line, {required bool allDay, String? timeZone}) {
    final colon = line.indexOf(':');
    final tzid = RegExp('TZID=([^;:]+)', caseSensitive: false).firstMatch(line)?.group(1);
    final clock = EventClock(allDay: allDay, timeZone: tzid ?? timeZone);
    return [
      for (final item in line.substring(colon + 1).split(','))
        // A period ("start/end") counts for its start.
        if (parseICalendarDate(item.split('/').first) case final d?)
          if (d.isUtc && !allDay) d.value.toLocal() else clock.start(d.value),
    ];
  }

  /// Lines of the `recurrence` field for a series.
  static List<String> recurrenceOf(CalendarEvent e) {
    final clock = EventClock.of(e);
    String dates(String name, List<DateTime> dates) => [
          name,
          if (e.allDay) ';VALUE=DATE',
          ':',
          [for (final d in dates) formatICalendarDate(clock.wall(d), clock)].join(','),
        ].join();
    return [
      if (e.rrule?.isNotEmpty ?? false) 'RRULE:${e.rrule}',
      if (e.exdates.isNotEmpty) dates('EXDATE', e.exdates),
      if (e.rdates.isNotEmpty) dates('RDATE', e.rdates),
    ];
  }

  /// The part of [reminders] Google stores (popups, at most 5).
  static List<Reminder> googlePart(List<Reminder> reminders) =>
      Reminder.normalize(reminders.where(isGoogleReminder)).take(5).toList();

  static bool sameGoogleReminders(List<Reminder> a, List<Reminder> b) {
    final x = googlePart(a), y = googlePart(b);
    return x.length == y.length && [for (var i = 0; i < x.length; i++) x[i] == y[i]].every((v) => v);
  }

  /// A new event. [calendarDefaults] lets an event that uses exactly the
  /// calendar defaults keep `useDefault`.
  static gcal.Event toGoogle(CalendarEvent e, {List<Reminder>? calendarDefaults}) {
    final event = gcal.Event()
      ..summary = e.title
      ..description = e.description ?? ''
      ..location = e.location ?? ''
      ..colorId = e.color == null ? null : googleEventColorIdFor(e.color!)
      ..start = _dateTime(e, e.start)
      ..end = _dateTime(e, e.end)
      ..reminders = _reminders(e, calendarDefaults);
    if (e.isRecurring) event.recurrence = recurrenceOf(e);
    return event;
  }

  /// What changed from [before] to [after]. The other fields are left alone on
  /// the server: some hold more than the app knows (formatted descriptions,
  /// e-mail reminders). [recurrence] is the field as stored there: its lines
  /// the app does not know are kept.
  static GooglePatch patch(CalendarEvent before, CalendarEvent after,
      {List<Reminder>? calendarDefaults, List<String> recurrence = const []}) {
    final patch = GooglePatch();
    if (after.title != before.title) patch.summary = after.title;
    if ((after.description ?? '') != (before.description ?? '')) {
      patch.description = after.description ?? '';
    }
    if ((after.location ?? '') != (before.location ?? '')) patch.location = after.location ?? '';
    if (after.color != before.color) {
      if (after.color == null) {
        patch.cleared.add('colorId');
      } else {
        patch.colorId = googleEventColorIdFor(after.color!);
      }
    }
    if (after.allDay != before.allDay ||
        !after.start.isAtSameMomentAs(before.start) ||
        !after.end.isAtSameMomentAs(before.end) ||
        (!after.allDay && after.timeZone != before.timeZone)) {
      patch
        ..start = _dateTime(after, after.start)
        ..end = _dateTime(after, after.end);
    }
    final lines = recurrenceOf(after);
    if (lines.join('\n') != recurrenceOf(before).join('\n')) {
      if (lines.isEmpty) {
        patch.cleared.add('recurrence');
      } else {
        patch.recurrence = [
          ...lines,
          for (final line in recurrence)
            if (!const {'RRULE', 'EXDATE', 'RDATE'}.contains(_recurrenceName(line))) line,
        ];
      }
    }
    if (!sameGoogleReminders(after.reminders, before.reminders)) {
      patch.reminders = _reminders(after, calendarDefaults);
    }
    return patch;
  }

  /// A new event made from [event], as received from Google, with [changes].
  static gcal.Event copyWithChanges(gcal.Event event, GooglePatch changes) {
    // Through JSON, as the server would do.
    Object? plain(gcal.Event e) => jsonDecode(jsonEncode(e));
    final json = {
      ...plain(event)! as Map<String, dynamic>,
      ...plain(changes)! as Map<String, dynamic>,
    }..removeWhere((key, value) => value == null || _ownFields.contains(key));
    for (final key in ['start', 'end']) {
      (json[key] as Map<String, dynamic>).removeWhere((_, value) => value == null);
    }
    return gcal.Event.fromJson(json);
  }

  /// What belongs to one event and is given by the server.
  static const _ownFields = {
    'id', 'iCalUID', 'etag', 'kind', 'htmlLink', 'created', 'updated', 'sequence', 'status', //
    'creator', 'organizer', 'hangoutLink', 'conferenceData', 'recurringEventId', 'originalStartTime',
  };

  static gcal.EventDateTime _dateTime(CalendarEvent e, DateTime d) => e.allDay
      ? gcal.EventDateTime(date: DateTime.utc(d.year, d.month, d.day))
      : gcal.EventDateTime(
          dateTime: d.toUtc(), timeZone: e.timeZone ?? deviceTimeZoneName ?? 'UTC');

  static gcal.EventReminders _reminders(CalendarEvent e, List<Reminder>? calendarDefaults) {
    final popups = googlePart(e.reminders);
    final useDefault = !e.allDay &&
        calendarDefaults != null &&
        calendarDefaults.isNotEmpty &&
        sameGoogleReminders(popups, calendarDefaults);
    return useDefault
        ? gcal.EventReminders(useDefault: true)
        : gcal.EventReminders(useDefault: false, overrides: [
            for (final r in popups) gcal.EventReminder(method: 'popup', minutes: r.minutesBefore),
          ]);
  }
}
