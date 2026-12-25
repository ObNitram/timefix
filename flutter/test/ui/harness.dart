import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/app.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/data/google/google_calendar_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/occurrences.dart';
import 'package:timefix/core/date_utils.dart';

import '../fakes/fake_caldav_server.dart';
import '../helpers.dart';

/// "Now" in these tests: a Tuesday, the third of its month.
final testNow = DateTime(2026, 7, 21, 10, 20);

/// The app in French on a tall phone, so that forms need no scrolling, with
/// the clock stopped at [testNow].
Future<void> pumpApp(
  WidgetTester tester, {
  required CalendarRepository repository,
  FakeCalDavServer? caldav,
  CredentialStore? credentials,
  GoogleCalendarGateway? google,
  Map<String, Object> prefs = const {},
  List<Override> overrides = const [],
}) async {
  tester.binding.platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
  tester.view.physicalSize = const Size(500, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(tester.binding.platformDispatcher.clearAllTestValues);
  await tester.pumpWidget(await buildTestApp(
    repository: repository,
    now: testNow,
    caldav: caldav,
    credentials: credentials,
    google: google,
    prefs: prefs,
    overrides: overrides,
  ));
  await tester.pumpAndSettle();
}

/// Context of the app's navigator, to open a screen directly.
BuildContext get appContext => appNavigatorKey.currentContext!;

ProviderContainer get appContainer => ProviderScope.containerOf(appContext, listen: false);

Future<void> openScreen(WidgetTester tester, Widget screen) async {
  appNavigatorKey.currentState!.push(MaterialPageRoute<void>(builder: (_) => screen));
  await tester.pumpAndSettle();
}

/// Runs [action], which talks to the fake server. Answers partly come through
/// the real event loop, which stands still in a widget test.
Future<T> withServer<T>(WidgetTester tester, Future<T> Function() action) async {
  final result = action();
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pumpAndSettle();
  return result;
}

/// Taps something that sends a request to the fake server.
Future<void> tapAndSend(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await withServer(tester, () async {});
}

/// Taps, then waits for the end of the animations.
Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// A repository with one calendar on the phone and [events] in it.
Future<InMemoryCalendarRepository> phoneRepository([List<CalendarEvent> events = const []]) async {
  final repo = InMemoryCalendarRepository();
  await repo.upsertSource(const CalendarSource(id: 'local', type: SourceType.local, name: 'Local'));
  await repo.upsertCalendar(CalendarInfo(
      id: 'phone', sourceId: 'local', name: 'Téléphone', color: calendarPalette[6].color));
  for (final e in events) {
    await repo.upsertEvent(e);
  }
  return repo;
}

/// First occurrence of a stored event from the day of [testNow] on.
Future<EventOccurrence> occurrenceOf(CalendarRepository repo, String id) async {
  final event = (await repo.getEvent(id))!;
  final calendar = (await repo.getCalendar(event.calendarId))!;
  return expandEvents([event], {calendar.id: calendar},
          DateRange(dateOnly(testNow), addDays(dateOnly(testNow), 400)))
      .first;
}
