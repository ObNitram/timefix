// Shared by the tests of the main screens. They all run on the same frozen
// day: Tuesday 10 November 2026.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/clock.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/views/week/time_grid.dart';

import '../helpers.dart';

final testToday = DateTime(2026, 11, 10);
const phoneSize = Size(411, 891);

/// A clock the test can move.
class TestClock {
  TestClock(this.now);
  DateTime now;
}

CalendarEvent testEvent(
  String id,
  DateTime start,
  DateTime end, {
  String? title,
  bool allDay = false,
  String calendarId = 'local:default',
  String? rrule,
  AttendeeStatus? answer,
  Color? color,
}) =>
    CalendarEvent(
      id: id,
      calendarId: calendarId,
      title: title ?? id,
      start: start,
      end: end,
      allDay: allDay,
      rrule: rrule,
      selfResponse: answer,
      color: color,
    );

/// The two calendars of the tests, with only these events.
Future<InMemoryCalendarRepository> repositoryWith(List<CalendarEvent> events,
    {InMemoryCalendarRepository? into}) async {
  final repo = into ?? InMemoryCalendarRepository();
  final seed = await seededRepository(today: testToday);
  for (final source in await seed.getSources()) {
    await repo.upsertSource(source);
  }
  for (final calendar in await seed.getCalendars()) {
    await repo.upsertCalendar(calendar);
  }
  for (final event in events) {
    await repo.upsertEvent(event);
  }
  return repo;
}

/// Starts the app on [view]. The usual test data without a [repository].
Future<ProviderContainer> openApp(
  WidgetTester tester, {
  CalendarViewMode view = CalendarViewMode.schedule,
  CalendarRepository? repository,
  FakeGoogleGateway? google,
  TestClock? clock,
  Size size = phoneSize,
  double textScale = 1,
  EdgeInsets insets = EdgeInsets.zero,
  Locale locale = const Locale('fr', 'FR'),
  Map<String, Object> prefs = const {},
  List<Override> overrides = const [],
}) async {
  tester.platformDispatcher.localesTestValue = [locale];
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  final padding = FakeViewPadding(
      left: insets.left, top: insets.top, right: insets.right, bottom: insets.bottom);
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  final time = clock ?? TestClock(DateTime(2026, 11, 10, 11, 20));
  await tester.pumpWidget(await buildTestApp(
    repository: repository ?? await seededRepository(today: testToday),
    google: google,
    prefs: {'viewMode': view.name, ...prefs},
    overrides: [clockProvider.overrideWithValue(() => time.now), ...overrides],
  ));
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(HomeScreen)));
}

/// The hourly grid on screen, and its days.
TimeGrid gridOf(WidgetTester tester) => tester.widget<TimeGrid>(find.byType(TimeGrid));

/// Where a time is on the screen, in the middle of its column.
Offset pointAt(WidgetTester tester, DateTime time) {
  final grid = gridOf(tester);
  final columns = tester.getRect(find.byKey(grid.columnsKey));
  final width = columns.width / grid.days.length;
  final column = grid.days.indexOf(dateOnly(time));
  expect(column, isNonNegative, reason: '$time is not on screen (${grid.days})');
  return Offset(columns.left + (column + 0.5) * width,
      columns.top + (time.hour + time.minute / 60) * grid.hourHeight);
}

/// Long presses at [from], then moves the finger to [to] in small steps.
Future<TestGesture> longPressDrag(WidgetTester tester, Offset from, Offset to) async {
  final finger = await tester.startGesture(from);
  await tester.pump(const Duration(milliseconds: 600));
  for (var i = 1; i <= 8; i++) {
    await finger.moveTo(Offset.lerp(from, to, i / 8)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  return finger;
}

/// The "back" button of the phone.
Future<void> pressBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}
