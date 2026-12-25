import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence_form.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/ui/navigation.dart';

import 'harness.dart';

/// Pretends that the server cannot be reached.
class _OfflineEventService extends EventService {
  _OfflineEventService(CalendarRepository repository, {required super.google, required super.sync})
      : super(repository: repository);

  @override
  Future<SaveOutcome> create(CalendarEvent event) async {
    await repository.upsertEvent(event);
    return SaveOutcome.savedOffline;
  }
}

/// Adds an account with one calendar.
Future<void> addAccount(CalendarRepository repo, SourceType type,
    {bool visible = true, bool readOnly = false}) async {
  final id = type.name;
  await repo.upsertSource(CalendarSource(id: id, type: type, name: 'Compte $id'));
  await repo.upsertCalendar(CalendarInfo(
    id: '$id:1',
    sourceId: id,
    name: 'Agenda $id',
    color: calendarPalette[2].color,
    visible: visible,
    readOnly: readOnly,
    sortOrder: 100,
  ));
}

Finder get saveButton => find.widgetWithText(FilledButton, 'Enregistrer');

Future<void> openNew(WidgetTester tester, {DateTime? start}) async {
  openEventEditor(appContext, start: start ?? DateTime(2026, 7, 21, 14));
  await tester.pumpAndSettle();
}

Future<void> openExisting(WidgetTester tester, CalendarRepository repo, String id) async {
  openEventEditor(appContext, occurrence: await occurrenceOf(repo, id));
  await tester.pumpAndSettle();
}

/// Chooses a time in the time picker, typed on the keyboard.
Future<void> enterTime(WidgetTester tester, int hour, int minute) async {
  await tap(tester, find.byIcon(Icons.keyboard_outlined));
  final fields = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
  await tester.enterText(fields.at(0), '$hour');
  await tester.enterText(fields.at(1), '$minute');
  await tap(tester, find.text('OK'));
}

void main() {
  Future<CalendarEvent> saveNew(WidgetTester tester, CalendarRepository repo) async {
    await tester.enterText(find.byType(TextField).first, 'Nouveau');
    await tester.pump();
    await tap(tester, saveButton);
    return (await repo.searchEvents('Nouveau', {'phone', 'work'})).single;
  }

  group('calendar of a new event', () {
    testWidgets('the account comes before the calendar of the phone', (tester) async {
      final repo = await phoneRepository();
      await addAccount(repo, SourceType.google);
      await addAccount(repo, SourceType.ical, readOnly: true);
      await pumpApp(tester, repository: repo);
      await openNew(tester);
      expect(find.text('Agenda google'), findsOneWidget);

      // A server connected while the editor is open is not ignored.
      await addAccount(repo, SourceType.caldav);
      appContainer.read(dataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(find.text('Agenda caldav'), findsOneWidget);
      expect(find.text('Compte caldav'), findsOneWidget);
    });

    testWidgets('the default calendar of the settings is used', (tester) async {
      final repo = await phoneRepository();
      await addAccount(repo, SourceType.google);
      await pumpApp(tester, repository: repo, prefs: {'defaultCalendarId': 'phone'});
      await openNew(tester);
      expect((await saveNew(tester, repo)).calendarId, 'phone');
    });

    testWidgets('a hidden calendar is shown again when an event is saved in it', (tester) async {
      final repo = await phoneRepository();
      await repo.upsertCalendar(CalendarInfo(
          id: 'work', sourceId: 'local', name: 'Travail', color: calendarPalette[1].color, visible: false));
      await pumpApp(tester, repository: repo);
      await openNew(tester);
      await tap(tester, find.text('Téléphone'));
      await tap(tester, find.text('Travail'));
      expect((await saveNew(tester, repo)).calendarId, 'work');
      expect((await repo.getCalendar('work'))!.visible, isTrue);
    });

    testWidgets('without any editable calendar, the editor says what to do', (tester) async {
      final repo = InMemoryCalendarRepository();
      await addAccount(repo, SourceType.ical, readOnly: true);
      await pumpApp(tester, repository: repo);
      await openNew(tester);
      expect(find.textContaining('Aucun calendrier modifiable'), findsOneWidget);
      expect(tester.widget<FilledButton>(saveButton).onPressed, isNull);
      await tap(tester, find.text('Ajouter un calendrier'));
      expect(find.text('Serveur TimeFix ou CalDAV'), findsOneWidget);
    });
  });

  testWidgets('moved to a day its rule cannot follow, a series cannot be changed as a whole', (tester) async {
    final repo = await phoneRepository([
      CalendarEvent(
          id: 'e',
          calendarId: 'phone',
          title: 'Point du jour',
          start: DateTime(2026, 7, 20, 9),
          end: DateTime(2026, 7, 20, 10),
          rrule: 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'),
    ]);
    await pumpApp(tester, repository: repo);
    await openExisting(tester, repo, 'e');
    await tap(tester, find.textContaining('21 juil').first);
    await tap(tester, find.descendant(of: find.byType(DatePickerDialog), matching: find.text('22')));
    await tap(tester, find.text('OK'));
    await tap(tester, saveButton);
    expect(find.text('Cet événement et les suivants'), findsOneWidget);
    expect(find.text('Tous les événements'), findsNothing);
    await tap(tester, find.text('OK'));
    expect(find.byType(Dialog), findsNothing);
    expect(await repo.searchEvents('Point du jour', {'phone'}), hasLength(2));
  });

  testWidgets('a time range chosen in the calendar is kept', (tester) async {
    final repo = await phoneRepository();
    await pumpApp(tester, repository: repo);
    openEventEditor(appContext, start: DateTime(2026, 7, 21, 14), end: DateTime(2026, 7, 21, 16, 45));
    await tester.pumpAndSettle();
    final saved = await saveNew(tester, repo);
    expect((saved.start, saved.end), (DateTime(2026, 7, 21, 14), DateTime(2026, 7, 21, 16, 45)));
  });

  testWidgets('a change saved offline is announced', (tester) async {
    final repo = await phoneRepository();
    await pumpApp(tester, repository: repo, overrides: [
      eventServiceProvider.overrideWith((ref) => _OfflineEventService(repo,
          google: ref.watch(googleGatewayProvider), sync: ref.watch(syncServiceProvider))),
    ]);
    await openNew(tester);
    await saveNew(tester, repo);
    expect(find.textContaining('Enregistré sur cet appareil'), findsOneWidget);
    expect(saveButton, findsNothing);
  });

  testWidgets('a date before 1970 can be changed', (tester) async {
    for (final year in [1965, 1880]) {
      final repo = await phoneRepository([
        CalendarEvent(
            id: 'old', calendarId: 'phone', title: 'Naissance', allDay: true,
            start: DateTime(year, 7, 21), end: DateTime(year, 7, 22)),
      ]);
      await pumpApp(tester, repository: repo);
      final event = (await repo.getEvent('old'))!;
      openEventEditor(appContext,
          occurrence: EventOccurrence(event: event, start: event.start, end: event.end, color: Colors.blue));
      await tester.pumpAndSettle();
      await tap(tester, find.textContaining('juil. $year').first);
      await tap(tester, find.text('25'));
      await tap(tester, find.text('OK'));
      await tap(tester, saveButton);
      expect((await repo.getEvent('old'))!.start, DateTime(year, 7, 25));
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('an end before the start is shown and cannot be saved', (tester) async {
    final repo = await phoneRepository();
    await pumpApp(tester, repository: repo);
    await openNew(tester);
    await tap(tester, find.text('15:00'));
    await enterTime(tester, 13, 15);
    // The time chosen by the user is still there.
    expect(find.text('14:00'), findsOneWidget);
    expect(find.text('13:15'), findsOneWidget);
    expect(find.text('La fin est avant le début.'), findsOneWidget);
    expect(tester.widget<FilledButton>(saveButton).onPressed, isNull);

    await tap(tester, find.text('13:15'));
    await enterTime(tester, 14, 45);
    expect(find.text('La fin est avant le début.'), findsNothing);
    final saved = await saveNew(tester, repo);
    expect((saved.start, saved.end), (DateTime(2026, 7, 21, 14), DateTime(2026, 7, 21, 14, 45)));
  });

  testWidgets('"all day" switched on and off keeps the times', (tester) async {
    final repo = await phoneRepository([
      CalendarEvent(
          id: 'e',
          calendarId: 'phone',
          title: 'Soirée',
          start: DateTime(2026, 7, 21, 20, 15),
          end: DateTime(2026, 7, 22)),
    ]);
    await pumpApp(tester, repository: repo);
    await openExisting(tester, repo, 'e');
    await tap(tester, find.byType(Switch).first);
    // Ending at midnight, it takes one day only.
    expect(find.text('Mar. 21 juil.'), findsNWidgets(2));
    await tap(tester, find.byType(Switch).first);
    expect(find.text('20:15'), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    // Back to the event as it was: nothing to discard.
    await tap(tester, find.byIcon(Icons.close));
    expect(find.text('Abandonner les modifications ?'), findsNothing);
    expect(saveButton, findsNothing);
  });

  testWidgets('the time zone can be chosen, the clock stays the same', (tester) async {
    final repo = await phoneRepository();
    await pumpApp(tester, repository: repo);
    await openNew(tester);
    await tap(tester, find.byIcon(Icons.public));
    await tester.enterText(find.byType(TextField).first, 'new york');
    await tester.pumpAndSettle();
    await tap(tester, find.text('New York'));
    expect(find.text('New York'), findsOneWidget);
    expect(find.text('14:00'), findsOneWidget);
    final saved = await saveNew(tester, repo);
    expect(saved.timeZone, 'America/New_York');
    expect(saved.start.toUtc(), DateTime.utc(2026, 7, 21, 18));
  });

  testWidgets('a color of another app is called custom and stays selected', (tester) async {
    final repo = await phoneRepository([
      CalendarEvent(
          id: 'e',
          calendarId: 'phone',
          title: 'Couleur',
          start: DateTime(2026, 7, 21, 14),
          end: DateTime(2026, 7, 21, 15),
          color: const Color(0xFF123456)),
    ]);
    await pumpApp(tester, repository: repo);
    await openExisting(tester, repo, 'e');
    await tap(tester, find.text('Personnalisée'));
    final sheet = find.byType(BottomSheet);
    final custom = find.descendant(of: sheet, matching: find.widgetWithText(ListTile, 'Personnalisée'));
    expect(find.descendant(of: custom, matching: find.byIcon(Icons.check)), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Glycine'), 200,
        scrollable: find.descendant(of: sheet, matching: find.byType(Scrollable)).first);
    await tap(tester, find.text('Glycine'));
    expect(find.text('Glycine'), findsOneWidget);
  });

  group('recurrence', () {
    testWidgets('every two weeks on two days until a date', (tester) async {
      final repo = await phoneRepository();
      await pumpApp(tester, repository: repo);
      await openNew(tester);
      await tap(tester, find.text('Ne se répète pas'));
      await tap(tester, find.text('Personnalisé…'));
      await tester.enterText(find.byType(TextField).first, '2');
      await tester.pump();
      expect(find.text('semaines'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('TH')));
      await tap(tester, find.text('Le'));
      // Proposed: three months later.
      expect(find.text('21 oct. 2026'), findsOneWidget);
      await tap(tester, find.text('Terminé'));
      expect(find.text("Toutes les 2 semaines le mardi et le jeudi, jusqu'au 21 oct. 2026"), findsOneWidget);
      final saved = await saveNew(tester, repo);
      final until = untilValue(DateTime.utc(2026, 10, 21), allDay: false);
      expect(saved.rrule, 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;UNTIL=$until');
      expect(saved.start, DateTime(2026, 7, 21, 14));
    });

    testWidgets('the third Tuesday of every month, six times', (tester) async {
      final repo = await phoneRepository();
      await pumpApp(tester, repository: repo);
      await openNew(tester);
      await tap(tester, find.text('Ne se répète pas'));
      await tap(tester, find.text('Personnalisé…'));
      await tap(tester, find.text('semaine'));
      await tap(tester, find.text('mois').last);
      await tap(tester, find.text('Tous les mois le 21'));
      await tap(tester, find.text('Tous les mois le troisième mardi').last);
      await tap(tester, find.text('Après'));
      await tester.enterText(find.byType(TextField).last, '6');
      await tester.pumpAndSettle();
      await tap(tester, find.text('Terminé'));
      expect(find.text('Tous les mois le troisième mardi, 6 fois'), findsOneWidget);
      expect((await saveNew(tester, repo)).rrule, 'FREQ=MONTHLY;BYDAY=3TU;COUNT=6');
    });

    testWidgets('the screen refuses what makes no sense', (tester) async {
      await pumpApp(tester, repository: await phoneRepository());
      await openNew(tester);
      await tap(tester, find.text('Ne se répète pas'));
      await tap(tester, find.text('Personnalisé…'));
      final done = find.widgetWithText(TextButton, 'Terminé');
      await tester.enterText(find.byType(TextField).first, '0');
      await tester.pump();
      expect(tester.widget<TextButton>(done).onPressed, isNull);
      await tester.enterText(find.byType(TextField).first, '1');
      await tester.pump();
      expect(tester.widget<TextButton>(done).onPressed, isNotNull);
      await tap(tester, find.byKey(const ValueKey('TU')));
      expect(tester.widget<TextButton>(done).onPressed, isNull);
    });

    testWidgets('a rule the app cannot edit is described and kept', (tester) async {
      const rule = 'FREQ=MONTHLY;BYMONTHDAY=1,15';
      final repo = await phoneRepository([
        CalendarEvent(
            id: 'e',
            calendarId: 'phone',
            title: 'Loyer',
            start: DateTime(2026, 7, 1, 9),
            end: DateTime(2026, 7, 1, 10),
            rrule: rule),
      ]);
      await pumpApp(tester, repository: repo);
      await openExisting(tester, repo, 'e');
      expect(find.text('Tous les mois le 1er et le 15'), findsOneWidget);
      // Opening the choices and going back changes nothing.
      await tap(tester, find.text('Tous les mois le 1er et le 15'));
      await tap(tester, find.text('Tous les mois le 1er et le 15').last);
      await tester.enterText(find.byType(TextField).first, 'Loyer et charges');
      await tester.pump();
      await tap(tester, saveButton);
      await tap(tester, find.text('Tous les événements'));
      await tap(tester, find.text('OK'));
      final saved = (await repo.getEvent('e'))!;
      expect((saved.title, saved.rrule), ('Loyer et charges', rule));
    });

    testWidgets('all the events are not offered when they cannot follow', (tester) async {
      final repo = await phoneRepository([
        CalendarEvent(
            id: 'e', calendarId: 'phone', title: 'Cours', rrule: 'FREQ=WEEKLY;BYDAY=TU,TH',
            start: DateTime(2026, 7, 21, 9), end: DateTime(2026, 7, 21, 10)),
      ]);
      await pumpApp(tester, repository: repo);
      await openExisting(tester, repo, 'e');
      await tap(tester, find.text('Mar. 21 juil.').first);
      await tap(tester, find.text('23').last);
      await tap(tester, find.text('OK'));
      await tap(tester, saveButton);
      expect(find.text('Cet événement'), findsOneWidget);
      expect(find.text('Tous les événements'), findsNothing);
      await tap(tester, find.widgetWithText(TextButton, 'Annuler'));
      // With another rule they can.
      await tap(tester, find.textContaining('Toutes les semaines'));
      await tap(tester, find.text('Tous les jours'));
      await tap(tester, saveButton);
      await tap(tester, find.text('Tous les événements'));
      await tap(tester, find.text('OK'));
      final saved = (await repo.getEvent('e'))!;
      expect((saved.start, saved.rrule), (DateTime(2026, 7, 23, 9), 'FREQ=DAILY'));
    });
  });
}
