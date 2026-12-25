import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/occurrences.dart';
import 'package:timefix/ui/home_widget/week_snapshot.dart';

const _work = CalendarInfo(id: 'work', sourceId: 's', name: 'Travail', color: Color(0xFF039BE5));
const _home = CalendarInfo(id: 'home', sourceId: 's', name: 'Perso', color: Color(0xFFF6BF26));

/// Wednesday.
final _today = DateTime(2026, 11, 11);

CalendarEvent _event(String id, String title, DateTime start, DateTime end,
        {String calendar = 'work',
        bool allDay = false,
        String? rrule,
        Color? color,
        AttendeeStatus? response}) =>
    CalendarEvent(
        id: id,
        calendarId: calendar,
        title: title,
        start: start,
        end: end,
        allDay: allDay,
        rrule: rrule,
        color: color,
        selfResponse: response);

DateTime _at(int day, int hour, [int minute = 0]) => DateTime(2026, 11, day, hour, minute);

Map<String, Object?> _snapshot(List<CalendarEvent> events,
        {DateTime? today, int firstWeekday = DateTime.monday}) =>
    jsonDecode(jsonEncode(weekWidgetSnapshot(
      today: today ?? _today,
      firstWeekday: firstWeekday,
      occurrences: expandEvents(events, {'work': _work, 'home': _home},
          weekWidgetRange(today ?? _today, firstWeekday)),
      noTitle: '(Sans titre)',
    ))) as Map<String, Object?>;

List<Map<String, Object?>> _weeks(Map<String, Object?> snapshot) =>
    (snapshot['weeks']! as List).cast<Map<String, Object?>>();

Map<String, Object?> _weekOf(Map<String, Object?> snapshot, String start) =>
    _weeks(snapshot).singleWhere((w) => w['start'] == start);

List<Map<String, Object?>> _items(Map<String, Object?> week, String kind) =>
    (week[kind]! as List).cast<Map<String, Object?>>();

/// A week with everything the widget has to draw.
final _example = [
  _event('standup', 'Point du matin', _at(2, 9), _at(2, 9, 15), rrule: 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'),
  _event('review', 'Revue de code', _at(9, 14), _at(9, 15, 30)),
  _event('dentist', 'Dentiste', _at(10, 11), _at(10, 12), calendar: 'home'),
  _event('project', 'Atelier produit', _at(11, 10), _at(11, 12)),
  _event('call', 'Appel client', _at(11, 11), _at(11, 12, 30), color: const Color(0xFFD50000)),
  _event('lunch', 'Déjeuner avec Paul', _at(11, 12, 30), _at(11, 13, 30), calendar: 'home'),
  _event('training', 'Formation sécurité', _at(12, 14), _at(12, 17),
      color: const Color(0xFF8E24AA), response: AttendeeStatus.declined),
  _event('party', 'Fête chez Léa', _at(13, 20), _at(14, 1), calendar: 'home', color: const Color(0xFF33B679)),
  _event('blank', '', _at(12, 9, 30), _at(12, 10, 30)),
  _event('run', 'Course à pied', _at(8, 8), _at(8, 9), calendar: 'home', rrule: 'FREQ=WEEKLY', color: const Color(0xFF0B8043)),
  _event('holiday', 'Armistice', DateTime(2026, 11, 11), DateTime(2026, 11, 12), calendar: 'home', allDay: true),
  _event('fair', 'Salon à Lyon', DateTime(2026, 11, 12), DateTime(2026, 11, 14), allDay: true),
  _event('trip', 'Voyage à Rome', DateTime(2026, 11, 14), DateTime(2026, 11, 18),
      calendar: 'home', allDay: true, color: const Color(0xFFF4511E)),
  _event('birthday', 'Anniversaire de Zoé', DateTime(2026, 11, 13), DateTime(2026, 11, 14),
      calendar: 'home', allDay: true, rrule: 'FREQ=YEARLY'),
];

void main() {
  test('covers the weeks before and after the current one, without a gap', () {
    for (final first in [DateTime.monday, DateTime.saturday, DateTime.sunday]) {
      final weeks = _weeks(_snapshot(const [], firstWeekday: first));
      expect(weeks, hasLength(17));
      final starts = [for (final w in weeks) DateTime.parse(w['start']! as String)];
      expect(starts[4], startOfWeek(_today, first));
      for (var i = 1; i < starts.length; i++) {
        expect(daysBetween(starts[i - 1], starts[i]), 7);
      }
    }
  });

  test('an event is placed by the clock, at the same hour after a change of time', () {
    // Clocks change on October 25th in Europe, on November 1st in America.
    final snapshot = _snapshot([
      _event('a', 'Réunion', DateTime(2026, 10, 12, 14), DateTime(2026, 10, 12, 15, 30), rrule: 'FREQ=WEEKLY'),
    ]);
    for (final week in _weeks(snapshot)) {
      final item = _items(week, 'timed').single;
      expect(item, containsPair('day', 0));
      expect(item, containsPair('from', 14 * 60));
      expect(item, containsPair('to', 15 * 60 + 30));
      final start = DateTime.fromMillisecondsSinceEpoch(item['start']! as int);
      expect(start, DateTime.parse(week['start']! as String).copyWith(hour: 14));
    }
  });

  // In Chile, in Lebanon or in the Azores, clocks go from midnight to 1:00.
  final lateDays = [
    for (var day = DateTime(2026); day.year < 2028; day = dayFrom(day, 1))
      if (day.hour != 0) day,
  ];

  test('a day that starts at 1:00 is like the others', () {
    for (final late in lateDays) {
      final before = dayFrom(late, -60);
      final events = [
        _event('night', 'Nuit', before, before.add(const Duration(minutes: 45)), rrule: 'FREQ=DAILY'),
        _event('whole', 'Journée', before, dayFrom(before, 1), allDay: true, rrule: 'FREQ=DAILY'),
      ];
      for (final first in [DateTime.monday, DateTime.saturday, DateTime.sunday]) {
        for (final days in [-20, -7, -1, 0, 1, 6, 7, 20]) {
          final weeks = _weeks(_snapshot(events, today: dayFrom(late, days), firstWeekday: first));
          expect(weeks, hasLength(17));
          for (final week in weeks) {
            final reason = '$late $days $first ${week['start']}';
            expect([for (final e in _items(week, 'timed')) e['day']], [0, 1, 2, 3, 4, 5, 6], reason: reason);
            expect([for (final e in _items(week, 'allDay')) (e['first'], e['last'])],
                [for (var day = 0; day < 7; day++) (day, day)], reason: reason);
          }
        }
      }
    }
  }, skip: lateDays.isEmpty ? 'Clocks do not change at midnight in this time zone' : false);

  test('overlapping events share the width of the day', () {
    final week = _weekOf(_snapshot(_example), '2026-11-09');
    final wednesday = {
      for (final i in _items(week, 'timed')) if (i['day'] == 2) i['id']: (i['left'], i['width']),
    };
    expect(wednesday, {
      'standup': (0, 1),
      'project': (0, 0.5),
      'call': (0.5, 0.5),
      'lunch': (0, 1),
    });
  });

  test('an event of the night is drawn on both days', () {
    final party = _items(_weekOf(_snapshot(_example), '2026-11-09'), 'timed').where((i) => i['id'] == 'party');
    expect([for (final i in party) (i['day'], i['from'], i['to'])], [(4, 20 * 60, 24 * 60), (5, 0, 60)]);
  });

  test('the hours of a week go as far as its events', () {
    expect(_weekOf(_snapshot(const []), '2026-11-09')['hours'], [8, 19]);
    final snapshot = _snapshot([
      _event('early', 'Avion', _at(10, 6, 40), _at(10, 7, 40)),
      _event('late', 'Concert', _at(18, 20), _at(18, 22, 10)),
      _event('allday', 'Congé', DateTime(2026, 11, 25), DateTime(2026, 11, 26), allDay: true),
    ]);
    expect(_weekOf(snapshot, '2026-11-09')['hours'], [6, 19]);
    expect(_weekOf(snapshot, '2026-11-16')['hours'], [8, 23]);
    expect(_weekOf(snapshot, '2026-11-23')['hours'], [8, 19]);
  });

  test('a bar that goes on in the next week says so in both', () {
    final snapshot = _snapshot(_example);
    final before = _items(_weekOf(snapshot, '2026-11-09'), 'allDay').singleWhere((i) => i['id'] == 'trip');
    expect((before['first'], before['last'], before['before'], before['after']), (5, 6, null, true));
    final after = _items(_weekOf(snapshot, '2026-11-16'), 'allDay').singleWhere((i) => i['id'] == 'trip');
    expect((after['first'], after['last'], after['before'], after['after']), (0, 1, true, null));
  });

  test('an event without a title has one, a declined one is marked', () {
    final week = _weekOf(_snapshot(_example), '2026-11-09');
    final timed = {for (final i in _items(week, 'timed')) i['id']: i};
    expect(timed['blank'], containsPair('title', '(Sans titre)'));
    expect(timed['training'], containsPair('declined', true));
    expect(timed['review'], isNot(contains('declined')));
  });

  test('a long title is cut between two characters', () {
    final item = _items(_weekOf(_snapshot([_event('a', '👩‍👩‍👧' * 200, _at(11, 9), _at(11, 10))]), '2026-11-09'), 'timed').single;
    expect(item['title'], '👩‍👩‍👧' * 120);
  });

  test('colors are listed once, readable, and paler once the event is over', () {
    final colors = (_snapshot(_example)['colors']! as List).cast<Map<String, Object?>>();
    expect({for (final c in colors) c['fill']}, hasLength(colors.length));
    final blue = colors.singleWhere((c) => c['fill'] == '#039BE5');
    expect(blue['text'], '#1F1F1F');
    expect(colors.singleWhere((c) => c['fill'] == '#D50000')['text'], '#FFFFFF');
    expect((blue['pastLight']! as Map)['fill'], isNot(blue['fill']));
    expect((blue['pastLight']! as Map)['fill'], isNot((blue['pastDark']! as Map)['fill']));
  });

  test('the example read by the tests of the Android and iOS widgets is up to date', () {
    final json = '${const JsonEncoder.withIndent(' ').convert(_snapshot(_example))}\n';
    final file = File('test/fixtures/week_widget.json');
    if (autoUpdateGoldenFiles) file.writeAsStringSync(json);
    expect(file.readAsStringSync(), json);
    // It holds instants of that time zone.
  }, skip: _at(11, 0).timeZoneOffset != const Duration(hours: 1) || DateTime(2026, 9).timeZoneOffset != const Duration(hours: 2)
          ? 'Needs TZ=Europe/Paris' : false);
}
