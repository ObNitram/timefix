import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timefix/domain/series_edit.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(tzdata.initializeTimeZones);

  // 2 November 2026 is a Monday.
  final monday = DateTime(2026, 11, 2, 9);
  final tuesday = DateTime(2026, 11, 3, 9);

  CalendarEvent series(String rule, {DateTime? start, List<DateTime> exdates = const []}) {
    final s = start ?? monday;
    return CalendarEvent(
        id: 's', calendarId: 'c', title: 'Gym', start: s, end: s.add(const Duration(hours: 1)),
        rrule: rule, exdates: exdates);
  }

  List<DateTime> starts(CalendarEvent e, DateTime from, DateTime to) =>
      [for (final o in const RecurrenceExpander().occurrences(e, DateRange(from, to))) o.$1];

  /// The same instant as [d] (year to minute) shown by the clocks of [zone].
  DateTime at(String zone, DateTime d) => DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(tz.getLocation(zone), d.year, d.month, d.day, d.hour, d.minute)
          .millisecondsSinceEpoch);

  /// [master] starting at [to], as the editor gives it.
  CalendarEvent movedTo(CalendarEvent master, DateTime to) =>
      master.copyWith(start: to, end: to.add(master.end.difference(master.start)));

  /// The occurrence of [master] at [slot], modified for it alone.
  CalendarEvent override(CalendarEvent master, DateTime slot, {String? title, DateTime? start}) =>
      movedTo(master, start ?? slot).copyWith(
          id: 'o${slot.month}-${slot.day}',
          title: title,
          remoteId: master.id,
          clearRrule: true,
          exdates: const [],
          rdates: const [],
          recurrenceId: slot,
          recurrenceIdIsDate: master.allDay);

  CalendarEvent followingSeries(CalendarEvent master, DateTime occurrenceStart, CalendarEvent edited) =>
      splitSeries(master: master, overrides: const [], occurrenceStart: occurrenceStart, edited: edited)
          .following
          .master;

  group('rruleMovedBy', () {
    test('weekly day follows the move', () {
      expect(rruleMovedBy('FREQ=WEEKLY;BYDAY=MO', monday, tuesday), 'FREQ=WEEKLY;BYDAY=TU');
      expect(rruleMovedBy('FREQ=WEEKLY;BYDAY=MO,WE', monday, tuesday), 'FREQ=WEEKLY;BYDAY=TU,WE');
      // The new day is already in the rule: left as it is.
      expect(rruleMovedBy('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR', monday, tuesday),
          'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR');
      // Same day, other time: nothing to change.
      expect(rruleMovedBy('FREQ=WEEKLY;BYDAY=MO', monday, DateTime(2026, 11, 2, 18)), 'FREQ=WEEKLY;BYDAY=MO');
    });

    test('monthly day of month and position follow the move', () {
      expect(rruleMovedBy('FREQ=MONTHLY;BYMONTHDAY=15', DateTime(2026, 11, 15), DateTime(2026, 11, 16)),
          'FREQ=MONTHLY;BYMONTHDAY=16');
      // 2nd Tuesday (10 Nov) moved to Wednesday 18 Nov: 3rd Wednesday.
      expect(rruleMovedBy('FREQ=MONTHLY;BYDAY=2TU', DateTime(2026, 11, 10), DateTime(2026, 11, 18)),
          'FREQ=MONTHLY;BYDAY=3WE');
      // Last Friday (27 Nov) moved to Thursday 26: last Thursday.
      expect(rruleMovedBy('FREQ=MONTHLY;BYDAY=-1FR', DateTime(2026, 11, 27), DateTime(2026, 11, 26)),
          'FREQ=MONTHLY;BYDAY=-1TH');
      expect(rruleMovedBy('FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=2;COUNT=3', monday, DateTime(2026, 12, 5)),
          'FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=5;COUNT=3');
    });

    test('other ways to write the same days follow too', () {
      // 2nd Tuesday written with BYSETPOS, moved to the 3rd Wednesday.
      expect(rruleMovedBy('FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2', DateTime(2026, 11, 10), DateTime(2026, 11, 18)),
          'FREQ=MONTHLY;BYDAY=WE;BYSETPOS=3');
      // Last day of the month moved to the day before.
      expect(rruleMovedBy('FREQ=MONTHLY;BYMONTHDAY=-1', DateTime(2026, 11, 30), DateTime(2026, 11, 29)),
          'FREQ=MONTHLY;BYMONTHDAY=-2');
      expect(rruleMovedBy('FREQ=YEARLY;BYMONTH=5;BYDAY=-1SU', DateTime(2026, 5, 31), DateTime(2026, 6, 1)),
          'FREQ=YEARLY;BYMONTH=6;BYDAY=1MO');
    });

    test('moved to a fifth weekday, that most months do not have: it is the last one', () {
      for (final (rule, from, to, moved) in [
        ('FREQ=MONTHLY;BYDAY=1SU', DateTime(2026, 11, 1), DateTime(2026, 10, 31), 'FREQ=MONTHLY;BYDAY=-1SA'),
        ('FREQ=MONTHLY;BYDAY=4TH', DateTime(2026, 5, 28), DateTime(2026, 5, 30), 'FREQ=MONTHLY;BYDAY=-1SA'),
        ('FREQ=MONTHLY;BYDAY=1MO', DateTime(2026, 9, 7), DateTime(2026, 8, 31), 'FREQ=MONTHLY;BYDAY=-1MO'),
        ('FREQ=MONTHLY;BYDAY=TH;BYSETPOS=4', DateTime(2026, 5, 28), DateTime(2026, 5, 30),
          'FREQ=MONTHLY;BYDAY=SA;BYSETPOS=-1'),
        // Counted from the end, it is the first one.
        ('FREQ=MONTHLY;BYDAY=-4SU', DateTime(2026, 11, 8), DateTime(2026, 11, 1), 'FREQ=MONTHLY;BYDAY=1SU'),
        // What the user wanted.
        ('FREQ=MONTHLY;BYDAY=5FR', DateTime(2026, 10, 30), DateTime(2026, 10, 29), 'FREQ=MONTHLY;BYDAY=5TH'),
      ]) {
        expect(rruleMovedBy(rule, from, to), moved, reason: '$rule moved to $to');
      }
    });

    test('a move the rule cannot express leaves it alone', () {
      for (final (rule, from, to) in [
        // The last working day of the month.
        ('FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1', DateTime(2026, 11, 30), DateTime(2026, 11, 27)),
        // Friday the 13th.
        ('FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13', DateTime(2026, 11, 13), DateTime(2026, 11, 14)),
        ('FREQ=YEARLY;BYWEEKNO=20;BYDAY=MO', DateTime(2026, 5, 11), DateTime(2026, 5, 12)),
        // One of several days, moved beyond the others.
        ('FREQ=WEEKLY;BYDAY=MO,WE', monday, DateTime(2026, 11, 24)),
      ]) {
        expect(rruleMovedBy(rule, from, to), rule);
      }
    });
  });

  test('"all": a weekly series moved from Monday to Tuesday repeats on Tuesdays', () {
    final master = series('FREQ=WEEKLY;BYDAY=MO', exdates: [DateTime(2026, 11, 16, 9)]);
    // The third occurrence (16 Nov is excluded, so 23 Nov) is moved to Tuesday 10:00.
    final edited = master.copyWith(start: DateTime(2026, 11, 24, 10), end: DateTime(2026, 11, 24, 11));
    final moved = wholeSeries(master, DateTime(2026, 11, 23, 9), edited);
    expect(moved.rrule, 'FREQ=WEEKLY;BYDAY=TU');
    expect(moved.start, DateTime(2026, 11, 3, 10));
    expect(moved.exdates, [DateTime(2026, 11, 17, 10)]);
    expect(starts(moved, DateTime(2026, 11, 1), DateTime(2026, 12, 1)), [
      DateTime(2026, 11, 3, 10),
      DateTime(2026, 11, 10, 10),
      DateTime(2026, 11, 24, 10),
    ]);
  });

  test('"this and following" keeps the remaining COUNT and later excluded dates', () {
    final master = series('FREQ=DAILY;COUNT=10', exdates: [DateTime(2026, 11, 4, 9), DateTime(2026, 11, 9, 9)]);
    final sixth = DateTime(2026, 11, 7, 9);
    final following = followingSeries(master, sixth, master.copyWith(title: 'Daily', start: sixth,
        end: sixth.add(const Duration(hours: 1))));
    expect(following.rrule, 'FREQ=DAILY;COUNT=5');
    expect(following.exdates, [DateTime(2026, 11, 9, 9)]);
    // A rule chosen by the user is kept as it is.
    final changed = followingSeries(master, sixth,
        master.copyWith(start: sixth, end: sixth.add(const Duration(hours: 1)), rrule: 'FREQ=WEEKLY'));
    expect(changed.rrule, 'FREQ=WEEKLY');
    expect(changed.exdates, isEmpty);
  });

  test('"this and following" to a date that the rule does not give adds no occurrence', () {
    // The last weekday of each month, six times.
    for (final allDay in [false, true]) {
      final master = series('FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=6',
              start: allDay ? DateTime(2026, 1, 30) : DateTime(2026, 1, 30, 9))
          .copyWith(allDay: allDay);
      final slot = allDay ? DateTime(2026, 3, 31) : DateTime(2026, 3, 31, 9);
      final split = splitSeries(
          master: master,
          overrides: const [],
          occurrenceStart: slot,
          edited: movedTo(master, DateTime(2026, 3, 27, slot.hour)));
      final range = (DateTime(2026), DateTime(2027));
      expect(
          [
            for (final s in [split.ended.master, split.following.master])
              for (final d in starts(s, range.$1, range.$2)) (d.month, d.day),
          ],
          [(1, 30), (2, 27), (3, 27), (4, 30), (5, 29), (6, 30)],
          reason: '${split.following.master.rrule}');
    }
  });

  test('moves keep the wall-clock time across DST', () {
    // Moved by one hour on the day of an occurrence after a DST change.
    final shifted = shiftLikeMove(DateTime(2026, 3, 2, 9), DateTime(2026, 4, 6, 9), DateTime(2026, 4, 6, 10));
    expect(shifted, DateTime(2026, 3, 2, 10));
    expect(shiftLikeMove(DateTime(2026, 3, 2), DateTime(2026, 4, 6), DateTime(2026, 4, 8), allDay: true),
        DateTime(2026, 3, 4));
  });

  test('copyWith(clearRemote) drops only the link to the remote copy', () {
    final e = series('FREQ=DAILY').copyWith(
        remoteId: 'uid', href: '/c/uid.ics', etag: '"1"', recurrenceId: monday, color: Colors.red);
    final copy = e.copyWith(clearRemote: true);
    expect((copy.remoteId, copy.href, copy.etag, copy.recurrenceId), (null, null, null, null));
    expect((copy.color, copy.rrule, copy.title), (Colors.red, 'FREQ=DAILY', 'Gym'));
  });

  group('the days of a series from another time zone are those of that zone', () {
    test('Monday 17:00 in New York, later by 90 minutes', () {
      const ny = 'America/New_York';
      final master = series('FREQ=WEEKLY;BYDAY=MO', start: at(ny, DateTime(2026, 11, 2, 17)))
          .copyWith(timeZone: ny);
      final moved = wholeSeries(master, master.start, movedTo(master, at(ny, DateTime(2026, 11, 2, 18, 30))));
      expect(moved.rrule, 'FREQ=WEEKLY;BYDAY=MO');
      expect(starts(moved, DateTime(2026, 11, 1), DateTime(2026, 11, 20)), [
        for (final day in [2, 9, 16]) at(ny, DateTime(2026, 11, day, 18, 30)),
      ]);
    });

    test('Tuesday 7:00 in Tokyo, one day later', () {
      const tokyo = 'Asia/Tokyo';
      final master = series('FREQ=WEEKLY;BYDAY=TU', start: at(tokyo, DateTime(2026, 11, 3, 7)))
          .copyWith(timeZone: tokyo);
      final second = at(tokyo, DateTime(2026, 11, 10, 7));
      final edited = movedTo(master, at(tokyo, DateTime(2026, 11, 11, 7)));
      expect(wholeSeries(master, second, edited).rrule, 'FREQ=WEEKLY;BYDAY=WE');
      expect(wholeSeries(master, second, edited).start, at(tokyo, DateTime(2026, 11, 4, 7)));
      final following = followingSeries(master, second, edited);
      expect((following.rrule, following.start),
          ('FREQ=WEEKLY;BYDAY=WE', at(tokyo, DateTime(2026, 11, 11, 7))));
    });

    test('a rule picked on the phone is written for the day of the event', () {
      // Tuesday 00:30 in Paris is Monday 18:30 in New York.
      const ny = 'America/New_York';
      final event = series('', start: at(ny, DateTime(2026, 11, 2, 18, 30))).copyWith(timeZone: ny);
      final phoneDay = weekdayCode(event.start);
      final written = withRuleInEventZone(event.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=$phoneDay'));
      expect(written.rrule, 'FREQ=WEEKLY;BYDAY=MO');
      // A rule that was already there is about the right day.
      final kept = event.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=WE');
      expect(withRuleInEventZone(kept, previousRule: kept.rrule).rrule, kept.rrule);
    });
  });

  group('a rule with several days: only the moved one changes', () {
    final november = (DateTime(2026, 11, 1), DateTime(2026, 11, 14));

    test('a deleted Wednesday stays deleted when Mondays become Tuesdays', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO,WE', exdates: [DateTime(2026, 11, 11, 9)]);
      final edited = movedTo(master, DateTime(2026, 11, 3, 10));
      final moved = wholeSeries(master, monday, edited);
      expect(moved.rrule, 'FREQ=WEEKLY;BYDAY=TU,WE');
      expect(starts(moved, november.$1, november.$2),
          [DateTime(2026, 11, 3, 10), DateTime(2026, 11, 4, 10), DateTime(2026, 11, 10, 10)]);
    });

    test('modified occurrences keep their own day', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO,WE');
      final parts = editWholeSeries(
        master: master,
        overrides: [
          override(master, DateTime(2026, 11, 9, 9), title: 'Swimming'),
          override(master, DateTime(2026, 11, 11, 9), start: DateTime(2026, 11, 11, 18)),
        ],
        occurrenceStart: monday,
        edited: movedTo(master, DateTime(2026, 11, 3, 9)),
      );
      expect([for (final o in parts.overrides) (o.recurrenceId, o.start, o.title)], [
        (DateTime(2026, 11, 10, 9), DateTime(2026, 11, 10, 9), 'Swimming'),
        (DateTime(2026, 11, 11, 9), DateTime(2026, 11, 11, 18), 'Gym'),
      ]);
    });

    test('a series that starts on a day that did not move keeps its first date', () {
      final wednesday = DateTime(2026, 11, 4, 9);
      final master = series('FREQ=WEEKLY;BYDAY=MO,WE', start: wednesday);
      final moved = wholeSeries(master, DateTime(2026, 11, 9, 9), movedTo(master, DateTime(2026, 11, 10, 9)));
      expect(moved.start, wednesday);
      expect(starts(moved, november.$1, november.$2),
          [wednesday, DateTime(2026, 11, 10, 9), DateTime(2026, 11, 11, 9)]);
    });

    test('a weekday moved to another weekday cannot apply to the whole series', () {
      final christmas = DateTime(2026, 12, 25, 9);
      final master = series('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR', exdates: [christmas]);
      final edited = movedTo(master, DateTime(2026, 11, 3, 10));
      expect(seriesCanFollow(master, monday, edited), isFalse);
      expect(seriesCanFollow(master, monday, movedTo(master, DateTime(2026, 11, 2, 10))), isTrue);
      // The days stay, the new time applies, Christmas stays off.
      final moved = wholeSeries(master, monday, edited);
      expect((moved.rrule, moved.start), (master.rrule, DateTime(2026, 11, 2, 10)));
      expect(moved.exdates, [DateTime(2026, 12, 25, 10)]);
    });

    test('"this and following" moved to an earlier weekday leaves its old day free', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;COUNT=10');
      final wednesday = DateTime(2026, 11, 4, 9);
      final parts = splitSeries(
          master: master, overrides: const [], occurrenceStart: wednesday,
          edited: movedTo(master, DateTime(2026, 11, 3, 14)));
      expect(starts(parts.ended.master, november.$1, november.$2), [monday, tuesday]);
      final following = starts(parts.following.master, november.$1, DateTime(2027));
      expect(following.take(3),
          [DateTime(2026, 11, 3, 14), DateTime(2026, 11, 5, 14), DateTime(2026, 11, 6, 14)]);
      // Ten occurrences in all, as before.
      expect(following, hasLength(8));
    });
  });

  group('the end of a series moves with it', () {
    List<int> days(CalendarEvent e) => [for (final d in starts(e, DateTime(2026, 11, 1), DateTime(2027))) d.day];

    test('an occurrence cut off does not come back when the series is earlier', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO');
      final cut = endSeriesBefore(master: master, overrides: const [], occurrenceStart: DateTime(2026, 11, 23, 9)).master;
      expect(days(cut), [2, 9, 16]);
      for (final hour in [0, 8, 10, 23]) {
        expect(days(wholeSeries(cut, monday, movedTo(cut, DateTime(2026, 11, 2, hour)))), [2, 9, 16],
            reason: '$hour:00');
      }
    });

    test('the last occurrence stays when the series is later', () {
      final last = at('Europe/Paris', DateTime(2026, 11, 30, 9)).toUtc();
      expect(last.hour, 8);
      final master = series('FREQ=WEEKLY;BYDAY=MO;UNTIL=20261130T080000Z',
          start: at('Europe/Paris', DateTime(2026, 11, 2, 9))).copyWith(timeZone: 'Europe/Paris');
      final moved = wholeSeries(master, master.start, movedTo(master, at('Europe/Paris', DateTime(2026, 11, 2, 10))));
      expect(moved.rrule, 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261130T090000Z');
      expect(starts(moved, DateTime(2026, 11, 1), DateTime(2027)), hasLength(5));
    });

    test('an all-day series moved to the next day', () {
      final master = CalendarEvent(id: 's', calendarId: 'c', title: 'Bins', allDay: true,
          start: DateTime(2026, 11, 2), end: DateTime(2026, 11, 3), rrule: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261130');
      final edited = master.copyWith(start: DateTime(2026, 11, 3), end: DateTime(2026, 11, 4));
      expect(wholeSeries(master, master.start, edited).rrule, 'FREQ=WEEKLY;BYDAY=TU;UNTIL=20261201');
      expect(followingSeries(master, master.start, edited).rrule, 'FREQ=WEEKLY;BYDAY=TU;UNTIL=20261201');
    });

    test('changing only the end keeps deleted and modified occurrences', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO', exdates: [DateTime(2026, 11, 9, 9)]);
      final parts = editWholeSeries(
          master: master,
          overrides: [override(master, DateTime(2026, 11, 16, 9), title: 'Swimming')],
          occurrenceStart: monday,
          edited: master.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO;COUNT=4'));
      expect(parts.master.rrule, 'FREQ=WEEKLY;BYDAY=MO;COUNT=4');
      expect(parts.master.exdates, [DateTime(2026, 11, 9, 9)]);
      expect(parts.overrides.single.title, 'Swimming');
    });
  });

  group('all-day and timed', () {
    final chores = CalendarEvent(id: 's', calendarId: 'c', title: 'Chores', allDay: true,
        start: DateTime(2026, 11, 2), end: DateTime(2026, 11, 3),
        rrule: 'FREQ=DAILY;UNTIL=20261107', exdates: [DateTime(2026, 11, 4)]);
    final timed = chores.copyWith(allDay: false, start: monday, end: DateTime(2026, 11, 2, 10));

    test('deleted and modified occurrences follow the new type', () {
      final parts = editWholeSeries(
          master: chores,
          overrides: [override(chores, DateTime(2026, 11, 6), title: 'Yellow bins')],
          occurrenceStart: chores.start,
          edited: timed);
      expect(starts(parts.master, DateTime(2026, 11, 1), DateTime(2027)),
          [for (final day in [2, 3, 5, 6, 7]) DateTime(2026, 11, day, 9)]);
      final o = parts.overrides.single;
      expect((o.recurrenceId, o.recurrenceIdIsDate, o.allDay), (DateTime(2026, 11, 6, 9), false, false));
      expect((o.start, o.end), (DateTime(2026, 11, 6, 9), DateTime(2026, 11, 6, 10)));

      final back = editWholeSeries(
          master: parts.master, overrides: parts.overrides, occurrenceStart: monday, edited: chores.copyWith(rrule: parts.master.rrule));
      expect([back.master.rrule, back.master.exdates], [chores.rrule, chores.exdates]);
      final all = back.overrides.single;
      expect((all.start, all.recurrenceId, all.recurrenceIdIsDate, all.allDay),
          (DateTime(2026, 11, 6), DateTime(2026, 11, 6), true, true));
    });

    test('an occurrence with its own type keeps it', () {
      final master = series('FREQ=DAILY');
      final o = override(master, DateTime(2026, 11, 5, 9)).copyWith(
          allDay: true, start: DateTime(2026, 11, 5), end: DateTime(2026, 11, 6), recurrenceIdIsDate: false);
      final parts = editWholeSeries(
          master: master, overrides: [o], occurrenceStart: monday, edited: movedTo(master, DateTime(2026, 11, 2, 11)));
      expect((parts.overrides.single.allDay, parts.overrides.single.start), (true, DateTime(2026, 11, 5)));
      expect(parts.overrides.single.recurrenceId, DateTime(2026, 11, 5, 11));
      expect(parts.overrides.single.recurrenceIdAllDay, isFalse);
    });
  });

  test('a monthly series moved over the end of the month', () {
    final master = series('FREQ=MONTHLY;BYMONTHDAY=30',
        start: DateTime(2026, 7, 30, 9), exdates: [DateTime(2026, 10, 30, 9)]);
    final moved =
        wholeSeries(master, DateTime(2026, 11, 30, 9), movedTo(master, DateTime(2026, 12, 1, 9)));
    expect(moved.rrule, 'FREQ=MONTHLY;BYMONTHDAY=1');
    expect(starts(moved, DateTime(2026, 7), DateTime(2027)),
        [for (final month in [8, 9, 10, 12]) DateTime(2026, month, 1, 9)]);
  });

  group('a new rule', () {
    test('starts on its first date, from the beginning of the series', () {
      // Opened on Monday 16 November, "every Tuesday" for all.
      final master = series('FREQ=WEEKLY;BYDAY=MO', exdates: [DateTime(2026, 11, 9, 9)]);
      final third = DateTime(2026, 11, 16, 9);
      final edited = movedTo(master, third).copyWith(rrule: 'FREQ=WEEKLY;BYDAY=TU');
      expect(wholeSeries(master, third, edited).start, tuesday);
      expect(followingSeries(master, third, edited).start, DateTime(2026, 11, 17, 9));
      expect(wholeSeries(master, third, edited).exdates, isEmpty);
    });

    test('includes the occurrence it was chosen on', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO');
      final second = DateTime(2026, 11, 9, 9);
      final edited = movedTo(master, second).copyWith(rrule: 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO');
      expect(starts(wholeSeries(master, second, edited), DateTime(2026, 11, 1), DateTime(2026, 12, 10)),
          [second, DateTime(2026, 11, 23, 9), DateTime(2026, 12, 7, 9)]);
    });

    test('keeps the deleted occurrences it still has', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO',
          exdates: [DateTime(2026, 11, 9, 9), DateTime(2026, 11, 16, 9)]);
      final edited = master.copyWith(rrule: 'FREQ=DAILY;INTERVAL=2');
      // Every other day from the 2nd: the 16th, not the 9th.
      expect(wholeSeries(master, monday, edited).exdates, [DateTime(2026, 11, 16, 9)]);
    });

    test('"does not repeat" leaves one event, on the edited date', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO', exdates: [DateTime(2026, 11, 9, 9)]);
      final third = DateTime(2026, 11, 16, 9);
      final parts = editWholeSeries(
          master: master,
          overrides: [override(master, DateTime(2026, 11, 23, 9))],
          occurrenceStart: third,
          edited: movedTo(master, third).copyWith(clearRrule: true));
      expect((parts.master.isRecurring, parts.master.start), (false, third));
      expect([parts.master.exdates, parts.overrides], [isEmpty, isEmpty]);
    });
  });

  group('a series made shorter forgets what was changed after its new end,', () {
    final range = (DateTime(2026, 11), DateTime(2027));
    final master = series('FREQ=WEEKLY;BYDAY=MO', exdates: [DateTime(2026, 11, 9, 9), DateTime(2026, 12, 7, 9)])
        .copyWith(rdates: [DateTime(2026, 11, 12, 9), DateTime(2026, 12, 10, 9)]);
    final overrides = [
      override(master, DateTime(2026, 11, 16, 9), title: 'Kept', start: DateTime(2026, 11, 17, 9)),
      override(master, DateTime(2026, 11, 30, 9), title: 'Gone', start: DateTime(2026, 11, 18, 9)),
    ];

    test('with an end date', () {
      final whole = editWholeSeries(
          master: master, overrides: overrides, occurrenceStart: monday,
          edited: master.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261124T000000Z'));
      expect([for (final o in whole.overrides) o.title], ['Kept']);
      expect(whole.master.exdates, [DateTime(2026, 11, 9, 9)]);
      expect(starts(whole.master, range.$1, range.$2),
          [monday, DateTime(2026, 11, 12, 9), DateTime(2026, 11, 16, 9), DateTime(2026, 11, 23, 9)]);

      final slot = DateTime(2026, 11, 16, 9);
      final parts = splitSeries(
          master: master, overrides: overrides, occurrenceStart: slot,
          edited: movedTo(master, slot).copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261124T000000Z'));
      expect([for (final o in parts.following.overrides) o.title], ['Kept']);
      expect(starts(parts.following.master, range.$1, range.$2), [slot, DateTime(2026, 11, 23, 9)]);
    });

    test('with a number of occurrences', () {
      final whole = editWholeSeries(
          master: master, overrides: overrides, occurrenceStart: monday,
          edited: master.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO;COUNT=4'));
      expect([for (final o in whole.overrides) o.title], ['Kept']);
      expect(whole.master.exdates, [DateTime(2026, 11, 9, 9)]);
    });

    test('but not one made longer', () {
      final short = master.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261124T000000Z', rdates: [
        DateTime(2026, 12, 10, 9),
      ]);
      final whole = editWholeSeries(
          master: short, overrides: overrides, occurrenceStart: monday,
          edited: short.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO'));
      expect([for (final o in whole.overrides) o.title], ['Kept', 'Gone']);
      expect(whole.master.rdates, short.rdates);
    });
  });

  group('"this and following" is only for a move that keeps the next occurrences:', () {
    bool keeps(CalendarEvent master, DateTime from, DateTime to) =>
        splitKeepsNext(master, from, movedTo(master, to));

    test('every other week', () {
      final master = series('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH');
      final thursday = DateTime(2026, 11, 19, 9);
      // To the week in between, whose Mondays and Thursdays are not dates of
      // the series.
      expect(keeps(master, thursday, DateTime(2026, 11, 23, 9)), isFalse);
      expect(keeps(master, monday, DateTime(2026, 11, 1, 9)), isFalse);
      expect(keeps(master, thursday, DateTime(2026, 11, 20, 9)), isTrue);
      expect(keeps(master, thursday, DateTime(2026, 11, 19, 14)), isTrue);
    });

    test('beyond the next occurrence', () {
      final master = series('FREQ=WEEKLY;BYDAY=MO,TH');
      expect(keeps(master, DateTime(2026, 11, 9, 9), DateTime(2026, 11, 16, 9)), isFalse);
      expect(keeps(master, DateTime(2026, 11, 9, 9), DateTime(2026, 11, 10, 9)), isTrue);
    });

    test('a date added to the series says nothing about the next ones', () {
      final added = DateTime(2026, 11, 20, 9);
      final master = series('FREQ=WEEKLY').copyWith(rdates: [added]);
      expect(keeps(master, added, added), isFalse);
      expect(keeps(master, DateTime(2026, 11, 16, 9), DateTime(2026, 11, 17, 9)), isTrue);
    });
  });

  test('a date added after the end of the rule is deleted with those that follow it, not the rule', () {
    final master = series('FREQ=WEEKLY;BYDAY=MO;COUNT=2')
        .copyWith(rdates: [DateTime(2026, 11, 20, 9), DateTime(2026, 11, 27, 9)]);
    final ended = endSeriesBefore(
        master: master, overrides: const [], occurrenceStart: DateTime(2026, 11, 20, 9));
    expect(starts(ended.master, DateTime(2026, 11), DateTime(2027)), [monday, DateTime(2026, 11, 9, 9)]);
    expect(ended.master.rrule, master.rrule);
  });

  test('dates added to a series follow it', () {
    final dates = [DateTime(2026, 11, 5, 9), DateTime(2026, 11, 20, 9)];
    final list = series('').copyWith(clearRrule: true, rdates: dates);
    final moved = editWholeSeries(
        master: list, overrides: const [], occurrenceStart: dates.first,
        edited: movedTo(list, DateTime(2026, 11, 6, 10)));
    expect(starts(moved.master, DateTime(2026, 11, 1), DateTime(2027)),
        [DateTime(2026, 11, 3, 10), DateTime(2026, 11, 6, 10), DateTime(2026, 11, 21, 10)]);

    final parts = splitSeries(
        master: list, overrides: const [], occurrenceStart: dates.first, edited: movedTo(list, dates.first));
    expect(starts(parts.ended.master, DateTime(2026, 11, 1), DateTime(2027)), [monday]);
    expect(starts(parts.following.master, DateTime(2026, 11, 1), DateTime(2027)), dates);
  });

  test('modified occurrences take the new title, color and reminders of their series', () {
    final master = series('FREQ=WEEKLY;BYDAY=MO').copyWith(location: 'Hall A', color: Colors.red);
    final own = override(master, DateTime(2026, 11, 9, 9), title: 'Swimming');
    final parts = editWholeSeries(
        master: master,
        overrides: [own.copyWith(color: Colors.blue), override(master, DateTime(2026, 11, 16, 9), start: DateTime(2026, 11, 16, 12))],
        occurrenceStart: monday,
        edited: master.copyWith(title: 'Sport', location: 'Hall B', clearColor: true));
    expect([for (final o in parts.overrides) (o.title, o.location, o.color)],
        [('Swimming', 'Hall B', Colors.blue), ('Sport', 'Hall B', null)]);
    expect(parts.overrides.last.start, DateTime(2026, 11, 16, 12));
  });

  test('any edit of any series keeps its other occurrences', () {
    final r = Random(5545);
    T pick<T>(List<T> values) => values[r.nextInt(values.length)];
    const codes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
    final range = DateRange(DateTime(2025), DateTime(2030));
    List<DateTime> all(CalendarEvent e) => starts(e, range.start, range.end);

    for (var i = 0; i < 800; i++) {
      final zone = pick(['Europe/Paris', 'America/New_York', 'Asia/Tokyo', 'Australia/Sydney', null]);
      final allDay = r.nextInt(5) == 0;
      final clock = EventClock(allDay: allDay, timeZone: zone);
      final length = Duration(hours: allDay ? 24 : 1);
      final days = ([...codes]..shuffle(r)).take(1 + r.nextInt(3)).join(',');
      final rule = [
        pick([
          'FREQ=DAILY', 'FREQ=DAILY;INTERVAL=3', 'FREQ=WEEKLY', 'FREQ=WEEKLY;BYDAY=$days',
          'FREQ=WEEKLY;INTERVAL=2;BYDAY=$days', 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR',
          'FREQ=MONTHLY;BYMONTHDAY=${pick(['15', '31', '-1', '1,15'])}',
          'FREQ=MONTHLY;BYDAY=${pick(['2TU', '-1FR', '1MO,3MO', 'FR'])}',
          'FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1',
          'FREQ=YEARLY', 'FREQ=YEARLY;BYMONTH=5;BYDAY=2SU',
          if (!allDay) 'FREQ=DAILY;BYHOUR=9,17',
        ]),
        ...pick([const [], ['COUNT=${3 + r.nextInt(20)}'], [allDay ? 'UNTIL=20280610' : 'UNTIL=20280610T120000Z']]),
      ].join(';');
      final wall = DateTime.utc(2025, 2 + r.nextInt(6), 1 + r.nextInt(28), allDay ? 0 : r.nextInt(24));
      final event = startingOnRule(CalendarEvent(id: 's', calendarId: 'c', title: 't', allDay: allDay, timeZone: zone,
          start: clock.start(wall), end: clock.start(wall.add(length)), rrule: rule));
      final master = event.copyWith(exdates: [for (final d in all(event)) if (r.nextInt(8) == 0) d]);
      final old = all(master);
      if (old.length < 3) continue;

      final occurrence = old[r.nextInt(min(old.length, 12))];
      final toWall = clock.wall(occurrence).add(
          Duration(days: pick([0, 0, 1, -1, 2, 7, 30]), hours: allDay ? 0 : pick([0, 0, 1, -2, 5])));
      final to = clock.start(toWall);
      final edited = master.copyWith(start: to, end: clock.start(toWall.add(length)));
      final reason = '#$i $rule from $wall ($zone), ${clock.wall(occurrence)} moved to $toWall';

      final whole = wholeSeries(master, occurrence, edited);
      final split = splitSeries(master: master, overrides: const [], occurrenceStart: occurrence, edited: edited);
      if (to == occurrence) {
        expect([whole.start, whole.rrule, whole.exdates], [master.start, rule, master.exdates], reason: reason);
      }
      if (seriesCanFollow(master, occurrence, edited)) expect(all(whole), contains(to), reason: reason);
      expect(all(split.following.master), contains(to), reason: reason);
      if (occurrence != master.start) {
        expect(all(split.ended.master), old.where((d) => d.isBefore(occurrence)), reason: reason);
      }
      for (final e in [whole, split.following.master]) {
        expect(e.exdates.where((d) => RecurrenceExpander.slotOf(e, d) == null), isEmpty, reason: reason);
      }
    }
  });
}
