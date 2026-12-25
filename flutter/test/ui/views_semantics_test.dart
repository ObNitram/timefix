import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/caldav/pending_changes.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';

import '../helpers.dart';
import 'views_support.dart';

void main() {
  setUpAll(loadAppFonts);

  /// Double tap of TalkBack on the only element with this label.
  Future<void> activate(WidgetTester tester, Pattern label) async {
    final finder = find.bySemanticsLabel(label);
    expect(finder, findsOneWidget);
    tester.semantics.tap(find.semantics.byLabel(label));
    await tester.pumpAndSettle();
  }

  testWidgets('month: each day says its date and its events', (tester) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester, view: CalendarViewMode.month);
    expect(
        find.bySemanticsLabel('mardi 10 novembre, aujourd\'hui, 2 événements: '
            'Réunion d\'équipe 09:00, Déjeuner avec Paul 12:30'),
        findsOneWidget);
    expect(find.bySemanticsLabel('mercredi 4 novembre, aucun événement'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^samedi 14 novembre, 1 événement: Vacances$')),
        findsOneWidget);
    // The bars are not read on their own, without their day.
    expect(find.bySemanticsLabel('Vacances'), findsNothing);
    await activate(tester, RegExp(r'^jeudi 12 novembre, 2 événements'));
    expect(gridOf(tester).days, [DateTime(2026, 11, 12)]);
    semantics.dispose();
  });

  testWidgets('grid: the events say their day, their time and their calendar', (tester) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester, view: CalendarViewMode.week);
    expect(
        find.bySemanticsLabel(
            'Déjeuner avec Paul, mardi 10 novembre, 12:30 – 13:30, Mon calendrier'),
        findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^Vacances.*vendredi 13 novembre.*Mon calendrier')),
        findsOneWidget);
    expect(find.bySemanticsLabel('mardi 10 novembre, aujourd\'hui'), findsOneWidget);
    expect(find.bySemanticsLabel('mercredi 11 novembre'), findsOneWidget);
    // The hours are said with the events, not 23 times on their own.
    expect(find.bySemanticsLabel('12:00'), findsNothing);
    semantics.dispose();
  });

  testWidgets('grid: a day creates an event, an event opens', (tester) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester, view: CalendarViewMode.week);
    await activate(tester, 'Créer un événement le jeudi 12 novembre');
    expect(find.byType(EventEditorScreen), findsOneWidget);
    expect(find.text('Jeu. 12 nov.'), findsNWidgets(2));
    await pressBack(tester);
    await activate(tester, 'Créer un événement sur toute la journée le jeudi 12 novembre');
    expect(find.byType(EventEditorScreen), findsOneWidget);
    await pressBack(tester);
    await activate(tester, RegExp('^Déjeuner avec Paul'));
    expect(find.byType(EventDetailsScreen), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('declined and waiting events say it', (tester) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester,
        repository: await repositoryWith([
          testEvent('Invitation', DateTime(2026, 11, 10, 15), DateTime(2026, 11, 10, 16),
              answer: AttendeeStatus.declined),
        ]),
        overrides: [
          pendingChangesProvider.overrideWith(
              (ref) async => const PendingChanges(waiting: 1, eventIds: {'Invitation'})),
        ]);
    expect(
        find.bySemanticsLabel('Invitation, mardi 10 novembre, 15:00 – 16:00, Mon calendrier, '
            'Refusé, Pas encore synchronisé'),
        findsOneWidget);
    semantics.dispose();
  });

  testWidgets('the title says what it opens', (tester) async {
    final semantics = tester.ensureSemantics();
    await openApp(tester);
    final title = find.semantics.byLabel('Novembre');
    expect(title, isSemantics(isButton: true, hasExpandedState: true, isExpanded: false));
    await activate(tester, 'Novembre');
    expect(title, isSemantics(isButton: true, hasExpandedState: true, isExpanded: true));
    expect(find.bySemanticsLabel('mardi 10 novembre, aujourd\'hui'), findsNWidgets(2));
    semantics.dispose();
  });

  for (final view in CalendarViewMode.values) {
    testWidgets('${view.name}: the buttons are large enough and have a name', (tester) async {
      final semantics = tester.ensureSemantics();
      await openApp(tester, view: view, repository: await repositoryWith(const []));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      // The all-day area of the grids is lower on purpose; the day below it
      // creates events too.
      if (view == CalendarViewMode.schedule || view == CalendarViewMode.month) {
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      }
      await tester.tap(find.byTooltip('Ouvrir le menu'));
      await tester.pumpAndSettle();
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      semantics.dispose();
    });
  }
}
