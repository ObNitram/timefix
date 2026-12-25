import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/ui/event/event_draft.dart';
import 'package:timefix/ui/event/event_times.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

EventOccurrence occurrence(DateTime start, DateTime end,
        {bool allDay = false, String? zone, String? rrule, DateTime? masterStart}) =>
    EventOccurrence(
      event: CalendarEvent(
        id: 'e',
        calendarId: 'c',
        title: 'Title',
        start: masterStart ?? start,
        end: masterStart == null ? end : masterStart.add(end.difference(start)),
        allDay: allDay,
        timeZone: zone,
        rrule: rrule,
      ),
      start: start,
      end: end,
      color: const Color(0xFF000000),
    );

DateTime instant(String zone, int y, int m, int d, [int h = 0, int min = 0]) =>
    DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(tz.getLocation(zone), y, m, d, h, min).millisecondsSinceEpoch);

void main() {
  setUpAll(tzdata.initializeTimeZones);

  final now = DateTime(2026, 7, 21, 10, 20);
  EventTimes switchAllDay(EventTimes t, bool value) => t.withAllDay(value, now: now, defaultMinutes: 60);

  group('a new event', () {
    EventTimes starting(DateTime start, {DateTime? end, bool allDay = false}) =>
        EventTimes.starting(start, end: end, allDay: allDay, durationMinutes: 90);

    test('lasts the usual duration, or one day', () {
      final timed = starting(DateTime(2026, 7, 21, 23)).toEvent();
      expect((timed.start, timed.end), (DateTime(2026, 7, 21, 23), DateTime(2026, 7, 22, 0, 30)));
      final day = starting(DateTime(2026, 7, 21, 23), allDay: true).toEvent();
      expect((day.start, day.end), (DateTime(2026, 7, 21), DateTime(2026, 7, 22)));
    });

    test('or until the end it was given', () {
      final timed = starting(DateTime(2026, 7, 21, 9), end: DateTime(2026, 7, 21, 9, 15)).toEvent();
      expect(timed.end, DateTime(2026, 7, 21, 9, 15));
      final days = starting(DateTime(2026, 7, 21), end: DateTime(2026, 7, 23), allDay: true).toEvent();
      expect(days.end, DateTime(2026, 7, 24));
    });
  });

  group('moving', () {
    test('an all-day event keeps its number of days, whatever the clock changes', () {
      // Every month: some zone changes its clocks in between.
      for (var month = 1; month <= 12; month++) {
        final first = DateTime(2026, month, 10);
        final times = EventTimes.of(occurrence(first, DateTime(2026, month, 12), allDay: true));
        final moved = times.withStartDate(DateTime(2026, month + 1, 10)).toEvent();
        expect(moved.start, DateTime(2026, month + 1, 10));
        expect(moved.end, DateTime(2026, month + 1, 12));
      }
    });

    test('a timed event keeps its times of day', () {
      for (var month = 1; month <= 12; month++) {
        final times =
            EventTimes.of(occurrence(DateTime(2026, month, 10, 22), DateTime(2026, month, 11, 1, 30)));
        final moved = times.withStartDate(DateTime(2026, month + 1, 10)).toEvent();
        expect(moved.start, DateTime(2026, month + 1, 10, 22));
        expect(moved.end, DateTime(2026, month + 1, 11, 1, 30));
      }
    });

    test('the end follows the start, on the same clock', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 14), DateTime(2026, 7, 21, 15, 30)));
      final moved = times.withStartTime(23, 0).toEvent();
      expect(moved.start, DateTime(2026, 7, 21, 23));
      expect(moved.end, DateTime(2026, 7, 22, 0, 30));
    });

    test('an end before the start is kept and reported', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 14), DateTime(2026, 7, 21, 15)));
      final wrong = times.withEndTime(13, 0);
      expect(wrong.endsBeforeStart, isTrue);
      expect(wrong.end, DateTime.utc(2026, 7, 21, 13));
      expect(wrong.start, times.start);
      expect(times.withEndDate(DateTime(2026, 7, 20)).endsBeforeStart, isTrue);
      // Correcting the start must not push the end away.
      final corrected = wrong.withStartTime(12, 0);
      expect(corrected.endsBeforeStart, isFalse);
      expect(corrected.end, DateTime.utc(2026, 7, 21, 13));
    });
  });

  group('all day', () {
    test('switched on and off gives the times back', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 14), DateTime(2026, 7, 21, 15, 30)));
      final allDay = switchAllDay(times, true);
      expect(allDay.toEvent(), (start: DateTime(2026, 7, 21), end: DateTime(2026, 7, 22)));
      expect(switchAllDay(allDay, false), times);
    });

    test('the times come back on the dates chosen meanwhile', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 22), DateTime(2026, 7, 22, 1)));
      final moved = switchAllDay(times, true).withStartDate(DateTime(2026, 8, 3));
      expect(switchAllDay(moved, false).toEvent(),
          (start: DateTime(2026, 8, 3, 22), end: DateTime(2026, 8, 4, 1)));
    });

    test('an event ending at midnight does not take the next day', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 22), DateTime(2026, 7, 22)));
      final allDay = switchAllDay(times, true);
      expect(allDay.toEvent(), (start: DateTime(2026, 7, 21), end: DateTime(2026, 7, 22)));
      expect(switchAllDay(allDay, false), times);
    });

    test('an event that never had times gets the default ones', () {
      EventTimes on(DateTime day) =>
          EventTimes.of(occurrence(day, addDays(day, 1), allDay: true));
      expect(switchAllDay(on(DateTime(2026, 7, 25)), false).toEvent(),
          (start: DateTime(2026, 7, 25, 9), end: DateTime(2026, 7, 25, 10)));
      // Today: the next hour, even after 23:00.
      expect(switchAllDay(on(DateTime(2026, 7, 21)), false).toEvent(),
          (start: DateTime(2026, 7, 21, 11), end: DateTime(2026, 7, 21, 12)));
      final late = on(DateTime(2026, 7, 21))
          .withAllDay(false, now: DateTime(2026, 7, 21, 23, 40), defaultMinutes: 30);
      expect(late.toEvent(), (start: DateTime(2026, 7, 22), end: DateTime(2026, 7, 22, 0, 30)));
    });
  });

  group('time zones', () {
    test('the times are those of the zone of the event', () {
      final times = EventTimes.of(occurrence(instant('America/New_York', 2026, 7, 21, 18),
          instant('America/New_York', 2026, 7, 21, 20),
          zone: 'America/New_York'));
      expect(times.start, DateTime.utc(2026, 7, 21, 18));
      expect(times.end, DateTime.utc(2026, 7, 21, 20));
      final moved = times.withStartDate(DateTime(2026, 12, 1)).toEvent();
      expect(moved.start, instant('America/New_York', 2026, 12, 1, 18));
    });

    test('another zone keeps the clock and changes the moment', () {
      final times = EventTimes.of(occurrence(instant('America/New_York', 2026, 7, 21, 18),
              instant('America/New_York', 2026, 7, 21, 20),
              zone: 'America/New_York'))
          .withZone('Asia/Tokyo');
      expect(times.toEvent(),
          (start: instant('Asia/Tokyo', 2026, 7, 21, 18), end: instant('Asia/Tokyo', 2026, 7, 21, 20)));
    });

    test('an event stored in UTC is shown on the clock of the device', () {
      final start = DateTime(2026, 7, 21, 18), end = DateTime(2026, 7, 21, 19);
      expect(EventTimes.of(occurrence(start, end, zone: 'UTC')).start, DateTime.utc(2026, 7, 21, 18));
      // The days of a series are computed in UTC: it stays there.
      expect(EventTimes.of(occurrence(start, end, zone: 'UTC', rrule: 'FREQ=DAILY')).start,
          DateTime.utc(2026, 7, 21, 18).add(-start.timeZoneOffset));
    });

    test('untouched times are saved as they were in the hour that is repeated', () {
      // 02:30 for the second time, one hour after the first one.
      final second = instant('Europe/Paris', 2026, 10, 25, 1, 30).add(const Duration(hours: 2));
      final o = occurrence(second, second.add(const Duration(minutes: 15)), zone: 'Europe/Paris');
      expect(EventTimes.of(o).start, DateTime.utc(2026, 10, 25, 2, 30));
      expect(EventTimes.of(o).toEvent(), (start: o.start, end: o.end));
    });

    test('times that do not exist never put the end before the start', () {
      // 02:00 becomes 03:00 that night.
      final times = EventTimes.of(occurrence(
              instant('Europe/Paris', 2026, 3, 20, 2, 45), instant('Europe/Paris', 2026, 3, 20, 3),
              zone: 'Europe/Paris'))
          .withStartDate(DateTime(2026, 3, 29));
      final (:start, :end) = times.toEvent();
      expect(end.difference(start), const Duration(minutes: 15));
    });
  });

  group('event', () {
    CalendarEvent save(EventDraft draft, [EventOccurrence? o]) =>
        draft.toEvent(calendarId: 'c', newId: 'new', occurrence: o);

    test('what the editor does not show is kept', () {
      final original = CalendarEvent(
        id: 'e',
        calendarId: 'c',
        title: 'Title',
        start: DateTime(2026, 7, 21, 9),
        end: DateTime(2026, 7, 21, 10),
        timeZone: 'UTC',
        rrule: 'FREQ=DAILY;UNTIL=20260801T060000Z',
        exdates: [DateTime(2026, 7, 23, 9)],
        rdates: [DateTime(2026, 9, 1, 9)],
        remoteId: 'uid',
        href: 'https://cal.test/e.ics',
        etag: '"1"',
        reminders: const [Reminder(10, ReminderType.push)],
        extraAlarms: const ['BEGIN:VALARM'],
        attendees: const [EventAttendee(email: 'a@example.com')],
        selfResponse: AttendeeStatus.accepted,
      );
      final o = EventOccurrence(
          event: original, start: original.start, end: original.end, color: const Color(0xFF000000));
      final saved = save(EventDraft.of(o).copyWith(title: 'Other'), o);
      expect(saved.title, 'Other');
      expect((saved.id, saved.remoteId, saved.href, saved.etag), ('e', 'uid', original.href, '"1"'));
      expect((saved.start, saved.end, saved.timeZone), (original.start, original.end, 'UTC'));
      expect(saved.rrule, original.rrule);
      expect(saved.exdates, original.exdates);
      expect(saved.rdates, original.rdates);
      expect(saved.extraAlarms, original.extraAlarms);
      expect(saved.attendees, original.attendees);
      expect(saved.selfResponse, AttendeeStatus.accepted);
    });

    test('the end of a series follows its type', () {
      final o = occurrence(instant('America/New_York', 2026, 7, 21, 18),
          instant('America/New_York', 2026, 7, 21, 20),
          zone: 'America/New_York', rrule: 'FREQ=DAILY;UNTIL=20260801T035959Z');
      final draft = EventDraft.of(o);
      expect(draft.rrule, 'FREQ=DAILY;UNTIL=20260731');
      final allDay = draft.withTimes(switchAllDay(draft.times, true), stored: draft.rrule);
      expect(save(allDay, o).rrule, 'FREQ=DAILY;UNTIL=20260731');
      final paris = draft.withTimes(draft.times.withZone('Europe/Paris'), stored: draft.rrule);
      expect(save(paris, o).rrule, 'FREQ=DAILY;UNTIL=20260731T215959Z');
    });

    test('a rule chosen in the editor follows the date, its end does not', () {
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 9), DateTime(2026, 7, 21, 10)));
      for (final (rule, moved) in [
        ('FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20261231', 'FREQ=WEEKLY;BYDAY=WE,TH;UNTIL=20261231'),
        ('FREQ=MONTHLY;BYDAY=3TU', 'FREQ=MONTHLY;BYDAY=4WE'),
        ('FREQ=MONTHLY;BYMONTHDAY=21;COUNT=3', 'FREQ=MONTHLY;BYMONTHDAY=22;COUNT=3'),
      ]) {
        final draft = EventDraft(times: times).withRule(rule);
        expect(draft.withTimes(draft.times.withStartDate(DateTime(2026, 7, 22))).rrule, moved);
      }
    });

    test('a rule on other days moves the start to the first of them', () {
      // A Tuesday.
      final times = EventTimes.of(occurrence(DateTime(2026, 7, 21, 9), DateTime(2026, 7, 21, 10)));
      final saved = save(EventDraft(times: times).withRule('FREQ=WEEKLY;BYDAY=MO,TH;COUNT=3'));
      expect(saved.start, DateTime(2026, 7, 23, 9));
      expect(saved.end, DateTime(2026, 7, 23, 10));
      expect(parseRrule(saved.rrule!).count, 3);
    });

    test('changes are put back on another version of the event', () {
      final base = EventDraft(
          title: 'Old', location: 'Here', times: EventTimes.of(occurrence(now, now)), calendarId: 'c');
      final mine = base.copyWith(title: 'Mine');
      final theirs = base.copyWith(title: 'Theirs', location: 'There');
      final merged = mine.rebase(base: base, onto: theirs);
      expect((merged.title, merged.location), ('Mine', 'There'));
      expect(base.rebase(base: base, onto: theirs), theirs);
    });
  });
}
