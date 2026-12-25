import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/data/caldav/pending_changes.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/navigation.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'harness.dart';

/// Answers when [answer] and [scopes] are completed.
class _SlowService implements EventService {
  final answer = Completer<SaveOutcome>();
  final scopes = Completer<List<RecurrenceScope>>();
  var deletions = 0;

  @override
  String newEventId() => 'new';

  @override
  Future<SaveOutcome> create(CalendarEvent event) => answer.future;

  @override
  Future<List<RecurrenceScope>> scopesFor(EventOccurrence original, CalendarEvent edited) => scopes.future;

  @override
  Future<SaveOutcome> delete(EventOccurrence occurrence, {RecurrenceScope? scope}) {
    deletions++;
    return answer.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  final day = DateTime(2026, 7, 21);

  CalendarEvent event({
    String id = 'e',
    String title = 'Réunion',
    DateTime? start,
    String? rrule,
    List<DateTime> exdates = const [],
    List<EventAttendee> attendees = const [],
    AttendeeStatus? selfResponse,
    String? timeZone,
  }) {
    final at = start ?? day.add(const Duration(hours: 14));
    return CalendarEvent(
      id: id,
      calendarId: 'phone',
      title: title,
      start: at,
      end: at.add(const Duration(hours: 1)),
      rrule: rrule,
      exdates: exdates,
      attendees: attendees,
      selfResponse: selfResponse,
      timeZone: timeZone,
    );
  }

  Future<InMemoryCalendarRepository> open(WidgetTester tester, CalendarEvent e, {PendingChanges? pending}) async {
    final repo = await phoneRepository([e]);
    await pumpApp(tester, repository: repo, overrides: [
      if (pending != null) pendingChangesProvider.overrideWith((ref) => pending),
    ]);
    await openScreen(tester, EventDetailsScreen(occurrence: await occurrenceOf(repo, e.id)));
    return repo;
  }

  Future<void> changed(WidgetTester tester) async {
    appContainer.read(dataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
  }

  testWidgets('closing the editor without saving keeps the details open', (tester) async {
    await open(tester, event());
    await tap(tester, find.byTooltip('Modifier'));
    await tap(tester, find.byTooltip('Fermer'));
    expect(find.byType(EventDetailsScreen), findsOneWidget);

    await tap(tester, find.byTooltip('Modifier'));
    await tester.enterText(find.byType(TextField).first, 'Autre');
    await tester.pump();
    await tap(tester, find.widgetWithText(FilledButton, 'Enregistrer'));
    expect(find.byType(EventDetailsScreen), findsNothing);
    // Saved by the user: nothing to warn about.
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('nothing else can be done while the event is being deleted', (tester) async {
    final service = _SlowService();
    final repo = await phoneRepository([event()]);
    await pumpApp(tester, repository: repo, overrides: [eventServiceProvider.overrideWithValue(service)]);
    await openScreen(tester, EventDetailsScreen(occurrence: await occurrenceOf(repo, 'e')));
    await tap(tester, find.byTooltip('Supprimer'));
    await tester.tap(find.widgetWithText(TextButton, 'Supprimer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    for (final icon in [Icons.edit_outlined, Icons.delete_outline]) {
      expect(tester.widget<IconButton>(find.widgetWithIcon(IconButton, icon)).onPressed, isNull);
    }
    service.answer.complete(SaveOutcome.saved);
    await tester.pumpAndSettle();
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(service.deletions, 1);
  });

  // The answer arrives while the screen is leaving, or after.
  for (final delay in [50, 300, 600]) {
    testWidgets('back while deleting closes only the details ($delay ms)', (tester) async {
      final service = _SlowService();
      final repo = await phoneRepository([event()]);
      await pumpApp(tester, repository: repo, overrides: [eventServiceProvider.overrideWithValue(service)]);
      await openScreen(tester, EventDetailsScreen(occurrence: await occurrenceOf(repo, 'e')));
      await tap(tester, find.byTooltip('Supprimer'));
      await tester.tap(find.widgetWithText(TextButton, 'Supprimer'));
      await tester.pump(const Duration(seconds: 1));
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(Duration(milliseconds: delay));
      service.answer.complete(SaveOutcome.saved);
      await tester.pumpAndSettle();
      expect(find.byType(EventDetailsScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
    });
  }

  testWidgets('an alarm that rings stays above an editor that closes', (tester) async {
    final service = _SlowService();
    await pumpApp(tester, repository: await phoneRepository(), overrides: [eventServiceProvider.overrideWithValue(service)]);
    openEventEditor(appContext, start: testNow);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Dentiste');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Enregistrer'));
    await tester.pump(const Duration(seconds: 1));
    // Too late to leave.
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(EventEditorScreen), findsOneWidget);
    Navigator.of(appContext).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Alarme'))));
    await tester.pump(const Duration(seconds: 1));
    service.answer.complete(SaveOutcome.saved);
    await tester.pumpAndSettle();
    expect(find.text('Alarme'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(EventEditorScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('nothing can be typed that would not be saved', (tester) async {
    final service = _SlowService();
    final repo = await phoneRepository([event(rrule: 'FREQ=WEEKLY')]);
    await pumpApp(tester, repository: repo, overrides: [eventServiceProvider.overrideWithValue(service)]);
    openEventEditor(appContext, occurrence: await occurrenceOf(repo, 'e'));
    await tester.pumpAndSettle();
    final title = find.byType(TextField).first;
    await tester.tap(title);
    await tester.enterText(title, 'Autre titre');
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.widgetWithText(FilledButton, 'Enregistrer'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.testTextInput.isVisible, isFalse);
    expect(title.hitTestable(), findsNothing);
    // The user can still change their mind.
    service.scopes.complete(RecurrenceScope.values);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Annuler'));
    await tester.pumpAndSettle();
    expect(title.hitTestable(), findsOneWidget);
  });

  testWidgets('the details follow the changes made by a synchronisation', (tester) async {
    final repo = await open(tester, event());
    await repo.upsertEvent(event(title: 'Réunion reportée', start: day.add(const Duration(hours: 16))));
    await changed(tester);
    expect(find.text('Réunion reportée'), findsOneWidget);
    expect(find.textContaining('16:00 – 17:00'), findsOneWidget);
    // The editor starts from the new version too.
    await tap(tester, find.byTooltip('Modifier'));
    expect(find.widgetWithText(TextField, 'Réunion reportée'), findsOneWidget);
    expect(find.text('16:00'), findsOneWidget);
  });

  testWidgets('the details close when the event is deleted elsewhere', (tester) async {
    final repo = await open(tester, event());
    await repo.deleteEvent('e');
    await changed(tester);
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
  });

  testWidgets('also while a dialog is open above them', (tester) async {
    final repo = await open(tester, event(rrule: 'FREQ=DAILY'));
    await tap(tester, find.byTooltip('Supprimer'));
    await repo.deleteEvent('e');
    await changed(tester);
    await tap(tester, find.text('Annuler'));
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an occurrence modified alone is found again', (tester) async {
    final start = day.add(const Duration(hours: 14));
    final repo = await open(tester, event(rrule: 'FREQ=DAILY'));
    await repo.upsertEvent(event(rrule: 'FREQ=DAILY', exdates: [start]));
    await repo.upsertEvent(event(id: 'o', title: 'Cette fois seulement')
        .copyWith(remoteId: 'e', recurrenceId: start, start: start.add(const Duration(hours: 3))));
    await changed(tester);
    expect(find.text('Cette fois seulement'), findsOneWidget);

    // Removed from the series: there is nothing left to show.
    await repo.deleteEvent('o');
    await changed(tester);
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(find.text('Cet événement a été déplacé ailleurs.'), findsOneWidget);
  });

  testWidgets('guests are listed with their answers', (tester) async {
    await open(
      tester,
      event(selfResponse: AttendeeStatus.tentative, attendees: const [
        EventAttendee(email: 'me@example.com', status: AttendeeStatus.tentative, isSelf: true),
        EventAttendee(email: 'anna@example.com', name: 'Anna', status: AttendeeStatus.accepted, isOrganizer: true),
        EventAttendee(email: 'ben@example.com', status: AttendeeStatus.declined),
        EventAttendee(email: 'c@example.com'),
        EventAttendee(email: 'd@example.com'),
        EventAttendee(email: 'e@example.com'),
        EventAttendee(email: 'f@example.com', status: AttendeeStatus.accepted),
      ]),
    );
    expect(find.text('7 invités'), findsOneWidget);
    expect(find.text('2 oui, 1 non, 1 peut-être, 3 en attente'), findsOneWidget);
    expect(find.text('Votre réponse : Peut-être'), findsOneWidget);
    expect(find.text('Organisateur'), findsOneWidget);
    expect(find.text('Vous'), findsOneWidget);
    // The organizer comes first, long lists are folded.
    expect(tester.getTopLeft(find.text('Anna')).dy, lessThan(tester.getTopLeft(find.text('me@example.com')).dy));
    expect(find.text('f@example.com'), findsNothing);
    await tap(tester, find.text('Voir les 7 invités'));
    expect(find.text('f@example.com'), findsOneWidget);
  });

  testWidgets('a declined event is crossed out', (tester) async {
    await open(tester, event(selfResponse: AttendeeStatus.declined));
    expect(tester.widget<Text>(find.text('Réunion')).style!.decoration, TextDecoration.lineThrough);
  });

  testWidgets('the times in the zone of the event are shown too', (tester) async {
    final tokyo = tz.TZDateTime(tz.getLocation('Asia/Tokyo'), 2026, 7, 22, 9);
    await open(tester, event(start: tokyo.toLocal(), timeZone: 'Asia/Tokyo'));
    expect(find.textContaining('09:00 – 10:00 (Tokyo)'), findsOneWidget);
  });

  testWidgets('a change not sent yet is marked', (tester) async {
    await open(tester, event(), pending: const PendingChanges(waiting: 1, eventIds: {'e'}));
    expect(find.text('Modification pas encore envoyée au serveur'), findsOneWidget);
  });

  test('every color of the palette has its place in the picker', () {
    expect(calendarPalette, hasLength(24));
    expect(pickerPalette.toSet(), calendarPalette.toSet());
    // Only the first eleven exist for Google events.
    for (final p in calendarPalette) {
      expect(googleEventColorIdFor(p.color), p.googleEventColorId ?? isNotEmpty);
    }
  });
}
