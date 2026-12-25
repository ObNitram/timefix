import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/home/home_screen.dart';

import '../helpers.dart';

/// The series cannot be asked for: no network.
class _OfflineGoogle extends FakeGoogleGateway {
  bool offline = false;

  @override
  Future<gcal.Event> getEvent(String calendarId, String eventId, {bool interactive = false}) =>
      offline ? throw Exception('offline') : super.getEvent(calendarId, eventId);
}

void main() {
  const primary = 'me@example.com';
  late _OfflineGoogle google;

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
    google = _OfflineGoogle();
    google.calendars.add(gcal.CalendarListEntry()
      ..id = primary
      ..summary = 'Perso'
      ..accessRole = 'owner');
    google.events[primary] = [
      gcal.Event()
        ..id = 'S'
        ..summary = 'Réunion'
        ..start = gcal.EventDateTime(date: DateTime(2026, 11, 2))
        ..end = gcal.EventDateTime(date: DateTime(2026, 11, 3))
        ..recurrence = ['RRULE:FREQ=WEEKLY;COUNT=4;BYDAY=MO'],
    ];
  });

  /// Opens the second occurrence, on Monday 9 November, with [screen].
  Future<InMemoryCalendarRepository> openSecond(
      WidgetTester tester, Widget Function(EventOccurrence) screen) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    final repo = InMemoryCalendarRepository();
    await tester.pumpWidget(
        await buildTestApp(repository: repo, google: google, now: DateTime(2026, 11, 9, 8), prefs: {'onboardingDone': true}));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(HomeScreen)));
    await container.read(syncServiceProvider).addGoogleAccount();
    container.read(dataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    final event = (await repo.eventsForRange(
            DateRange(DateTime(2026, 11, 9), DateTime(2026, 11, 10)),
            {for (final c in await repo.getCalendars()) c.id}))
        .single;
    final occurrence = EventOccurrence(
        event: event, start: event.start, end: event.end, color: Colors.blue);
    Navigator.of(tester.element(find.byType(HomeScreen)))
        .push(MaterialPageRoute<void>(builder: (_) => screen(occurrence)));
    await tester.pumpAndSettle();
    return repo;
  }

  Future<List<int>> days(InMemoryCalendarRepository repo) async => [
        for (final e in await repo.eventsForRange(
            DateRange(DateTime(2026, 11), DateTime(2027)),
            {for (final c in await repo.getCalendars()) c.id}))
          e.start.day,
      ]..sort();

  testWidgets('the rule of a Google series is shown and can be changed', (tester) async {
    final repo = await openSecond(tester, (o) => EventEditorScreen(occurrence: o));
    expect(find.textContaining('Toutes les semaines'), findsOneWidget);
    expect(await days(repo), [2, 9, 16, 23]);

    await tester.tap(find.textContaining('Toutes les semaines'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ne se répète pas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    // A rule cannot be changed for one occurrence.
    expect(find.text('Cet événement'), findsNothing);
    await tester.tap(find.text('Cet événement et les suivants'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(await days(repo), [2, 9]);
  });

  testWidgets('one occurrence of a Google series is edited alone', (tester) async {
    google.offline = true;
    await openSecond(tester, (o) => EventEditorScreen(occurrence: o));
    expect(find.text("Fait partie d'une série"), findsOneWidget);
    google.offline = false;
    await tester.enterText(find.byType(TextField).first, 'Réunion courte');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enregistrer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect([for (final e in google.events[primary]!) e.summary], ['Réunion', 'Réunion courte']);
  });

  testWidgets('an occurrence of a Google series is deleted with the following ones', (tester) async {
    final repo = await openSecond(tester, (o) => EventDetailsScreen(occurrence: o));
    await tester.tap(find.byTooltip('Supprimer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cet événement et les suivants'));
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    expect(await days(repo), [2]);
  });
}
