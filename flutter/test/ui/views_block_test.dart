import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/ui/navigation.dart';
import 'package:timefix/ui/views/week/grid_block.dart';

import '../helpers.dart';

void main() {
  DateTime at(int day, int hour, [int minute = 0]) => DateTime(2026, 11, day, hour, minute);

  group('moveSpan', () {
    ({DateTime start, DateTime end}) move(DateTime start, DateTime end, int days, int minutes) =>
        moveSpan(start, end, days: days, minutes: minutes);

    test('rounds the new start to a quarter of an hour', () {
      expect(move(at(10, 9), at(10, 10), 0, 50), (start: at(10, 9, 45), end: at(10, 10, 45)));
      expect(move(at(10, 9, 10), at(10, 9, 35), 0, 20),
          (start: at(10, 9, 30), end: at(10, 9, 55)));
    });

    test('keeps an odd time when only the day changes', () {
      expect(move(at(10, 9, 10), at(10, 9, 35), 2, 3), (start: at(12, 9, 10), end: at(12, 9, 35)));
      expect(move(at(10, 9, 10), at(10, 9, 35), 0, -7), (start: at(10, 9, 10), end: at(10, 9, 35)));
    });

    test('starts on the day under the finger', () {
      expect(move(at(10, 9), at(10, 10), 0, -900).start, at(10, 0));
      expect(move(at(10, 9), at(10, 10), 0, 1200), (start: at(10, 23, 45), end: at(11, 0, 45)));
    });

    test('keeps the time and the length across a change of the clocks', () {
      // Every day of a year: whatever the time zone, some change its clocks.
      final from = DateTime(2026, 1, 1, 9);
      for (var days = 0; days < 366; days++) {
        final moved = move(from, from.copyWith(hour: 10, minute: 30), days, 0);
        final day = addDays(DateTime(2026, 1, 1), days);
        expect(moved.start, DateTime(day.year, day.month, day.day, 9));
        expect(moved.end, DateTime(day.year, day.month, day.day, 10, 30));
        // An hour that does not exist everywhere still gives a real event.
        final night = move(DateTime(2026, 1, 1, 2), DateTime(2026, 1, 1, 2, 30), days, 0);
        expect(night.end.isAfter(night.start), isTrue, reason: '$night');
      }
    });
  });

  group('resizeSpan', () {
    ({DateTime start, DateTime end}) resize(DateTime day, int minute, {required bool atStart}) =>
        resizeSpan(at(10, 9), at(10, 10), day: day, minute: minute, atStart: atStart);

    test('moves one end, by quarters of an hour', () {
      expect(resize(at(10, 0), 11 * 60 + 8, atStart: false), (start: at(10, 9), end: at(10, 11, 15)));
      expect(resize(at(10, 0), 7 * 60 + 5, atStart: true), (start: at(10, 7), end: at(10, 10)));
    });

    test('keeps at least a quarter of an hour', () {
      expect(resize(at(10, 0), 60, atStart: false), (start: at(10, 9), end: at(10, 9, 15)));
      expect(resize(at(10, 0), 20 * 60, atStart: true), (start: at(10, 9, 45), end: at(10, 10)));
    });

    test('can end at midnight, and be shortened again', () {
      final full = resize(at(10, 0), 24 * 60 + 30, atStart: false);
      expect(full.end, at(11, 0));
      final block = GridBlock(start: full.start, end: full.end);
      expect(GridHandle.end.resize(block, -60).end, at(10, 23));
      expect(GridHandle.end.resize(block, 3).end, at(11, 0));
    });
  });

  test('an event that ends when a day starts at 1:00 ends at midnight', () {
    for (final late in lateDays) {
      DateTime eve(int hour, [int days = 0]) => DateTime(late.year, late.month, late.day - 1 + days, hour);
      final block = GridBlock(start: eve(22), end: late);
      expect(GridHandle.end.resize(block, -30).end, eve(23).add(const Duration(minutes: 30)));
      expect(GridHandle.end.resize(block, 3).end, late);
      expect(moveSpan(eve(22), late, days: 0, minutes: -60), (start: eve(21), end: eve(23)));
      expect(moveSpan(eve(22), late, days: 1, minutes: 0), (start: eve(22, 1), end: eve(24, 1)));
      expect(moveSpan(eve(22), late, days: -1, minutes: 0), (start: eve(22, -1), end: eve(0)));
      // Two hours, without the one that is skipped.
      expect(moveSpan(eve(22), late, days: 0, minutes: 60), (start: eve(23), end: eve(26)));
      // And the other way.
      expect(moveSpan(eve(22, -1), eve(0), days: 1, minutes: 0), (start: eve(22), end: late));
    }
  }, skip: noLateDays);

  test('a new event starts at the next full hour, or in the morning of another day', () {
    final now = at(10, 11, 20);
    expect(defaultEventStart(at(10, 0), now), at(10, 12));
    expect(defaultEventStart(at(12, 0), now), at(12, 9));
    expect(defaultEventStart(at(10, 0), at(10, 23, 30)), at(11, 0));
  });
}
