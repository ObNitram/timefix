import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/search/search_screen.dart';

import 'harness.dart';

void main() {
  CalendarEvent event(String id, String title, DateTime start, {String? rrule, AttendeeStatus? answer}) =>
      CalendarEvent(
          id: id,
          calendarId: 'phone',
          title: title,
          start: start,
          end: start.add(const Duration(hours: 1)),
          rrule: rrule,
          selfResponse: answer);

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
  }

  testWidgets('today and the next events come first, then the past ones', (tester) async {
    final repo = await phoneRepository([
      event('1', 'Rendez-vous ancien', DateTime(2025, 3, 2, 9)),
      event('2', 'Rendez-vous hier', DateTime(2026, 7, 20, 9)),
      event('3', 'Rendez-vous ce matin', DateTime(2026, 7, 21, 8)),
      event('4', 'Rendez-vous lointain', DateTime(2031, 1, 5, 9)),
      // Its first occurrence was long ago, the next one is on Thursday.
      event('5', 'Rendez-vous du jeudi', DateTime(2024, 1, 4, 9), rrule: 'FREQ=WEEKLY'),
      // Every four years: next time in 2028.
      event('6', 'Rendez-vous bissextile', DateTime(2020, 2, 29, 9), rrule: 'FREQ=YEARLY;INTERVAL=4'),
      // Over: its last occurrence is shown, not the first one.
      event('7', 'Rendez-vous terminé', DateTime(2026, 5, 4, 9), rrule: 'FREQ=WEEKLY;COUNT=5'),
    ]);
    await pumpApp(tester, repository: repo);
    await openScreen(tester, const SearchScreen());
    await search(tester, 'rendez-vous');

    final found = [
      for (final t in tester.widgetList<Text>(find.descendant(
          of: find.byType(SearchScreen), matching: find.byType(Text))))
        t.data!,
    ].where((t) => t.startsWith('Rendez-vous') || t == 'Passés');
    expect(found, [
      'Rendez-vous ce matin',
      'Rendez-vous du jeudi',
      'Rendez-vous bissextile',
      'Rendez-vous lointain',
      'Passés',
      'Rendez-vous hier',
      'Rendez-vous terminé',
      'Rendez-vous ancien',
    ]);
    expect(find.text('Jeudi 23 juillet'), findsOneWidget);
    expect(find.text('Lundi 1 juin'), findsOneWidget);
  });

  testWidgets('a long series shows the last of its many occurrences', (tester) async {
    final repo = await phoneRepository([
      event('1', 'Cachet à durée fixe', DateTime(2010, 1, 1, 9), rrule: 'FREQ=DAILY;UNTIL=20191231T235959'),
      event('2', 'Cachet compté', DateTime(2010, 1, 1, 10), rrule: 'FREQ=DAILY;COUNT=5000'),
      event('3', 'Cachet unique', DateTime(1998, 3, 4, 11)),
    ]);
    await pumpApp(tester, repository: repo);
    await openScreen(tester, const SearchScreen());
    await search(tester, 'cachet');
    expect(find.text('Mardi 31 décembre 2019'), findsOneWidget);
    expect(find.text('Samedi 9 septembre 2023'), findsOneWidget);
    expect(find.text('Mercredi 4 mars 1998'), findsOneWidget);
  });

  testWidgets('results follow the changes made to the events', (tester) async {
    final repo = await phoneRepository([event('1', 'Dentiste', DateTime(2026, 7, 21, 14))]);
    await pumpApp(tester, repository: repo);
    await openScreen(tester, const SearchScreen());
    await search(tester, 'dentiste');

    Future<void> edit(String from, String to) async {
      await tap(tester, find.text(from));
      await tap(tester, find.byTooltip('Modifier'));
      await tester.enterText(find.byType(TextField).first, to);
      await tester.pump();
      await tap(tester, find.widgetWithText(FilledButton, 'Enregistrer'));
    }

    await edit('Dentiste', 'Dentiste Martin');
    expect(find.text('Dentiste Martin'), findsOneWidget);
    // The second change starts from the first one.
    await tap(tester, find.text('Dentiste Martin'));
    await tap(tester, find.byTooltip('Modifier'));
    expect(find.widgetWithText(TextField, 'Dentiste Martin'), findsOneWidget);
    await tap(tester, find.byTooltip('Fermer'));
    await tap(tester, find.byTooltip('Supprimer'));
    await tap(tester, find.widgetWithText(TextButton, 'Supprimer'));
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(find.text('Dentiste Martin'), findsNothing);
    expect(find.text('Aucun résultat'), findsOneWidget);
    expect(await repo.getEvent('1'), isNull);
  });

  testWidgets('declined events are hidden when the settings say so', (tester) async {
    final repo = await phoneRepository([
      event('1', 'Fête refusée', DateTime(2026, 7, 21, 14), answer: AttendeeStatus.declined),
      event('2', 'Fête acceptée', DateTime(2026, 7, 21, 14), answer: AttendeeStatus.accepted),
    ]);
    await pumpApp(tester, repository: repo, prefs: {'showDeclined': false});
    await openScreen(tester, const SearchScreen());
    await search(tester, 'Fête');
    expect(find.text('Fête acceptée'), findsOneWidget);
    expect(find.text('Fête refusée'), findsNothing);
  });

  testWidgets('a deletion made elsewhere updates the results', (tester) async {
    final repo = await phoneRepository([event('1', 'Dentiste', DateTime(2026, 7, 21, 14))]);
    await pumpApp(tester, repository: repo);
    await openScreen(tester, const SearchScreen());
    await search(tester, 'dentiste');
    expect(find.text('Dentiste'), findsOneWidget);
    await repo.deleteEvent('1');
    appContainer.read(dataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(find.text('Dentiste'), findsNothing);
  });
}
