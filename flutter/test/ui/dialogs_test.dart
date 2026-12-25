import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/calendars/add_calendar_screen.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/event/scope_dialog.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/reminders/reminder_picker.dart';
import 'package:timefix/ui/settings/reminder_settings_screen.dart';
import 'package:timefix/ui/settings/settings_screen.dart';
import 'package:timefix/ui/widgets/common.dart';
import 'package:timefix/ui/widgets/form_dialogs.dart';

import '../helpers.dart';
import 'views_support.dart';

/// Dialogs and screens on small phones, with large fonts or behind the keyboard:
/// all their content can be reached. An overflow is an error in these tests.
void main() {
  setUpAll(loadAppFonts);

  Future<BuildContext> open(WidgetTester tester, {required Size size, double textScale = 1, double keyboard = 0}) async {
    await openApp(tester, view: CalendarViewMode.schedule, size: size, textScale: textScale);
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    return tester.element(find.byType(HomeScreen));
  }

  for (final (size, textScale) in [(const Size(360, 640), 2.0), (const Size(640, 360), 1.3)]) {
    testWidgets('the question about a series, ${size.width.round()} x ${size.height.round()}', (tester) async {
      final context = await open(tester, size: size, textScale: textScale);
      final answer = askRecurrenceScope(context, title: 'Modifier un événement périodique', confirmLabel: 'OK');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final last = find.text('Tous les événements');
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.tap(find.text('OK'));
      expect(await answer, RecurrenceScope.all);
    });
  }

  final forms = <String, Future<Object?> Function(BuildContext context)>{
    'the name of a calendar': (c) => askName(c, title: 'Renommer le calendrier', initial: 'Perso'),
    'a new calendar': (c) => askNewCalendar(c, title: 'Nouveau calendrier', color: Colors.red),
    'the saved password': (c) => askSavedPassword(c, submit: (_) async {}),
    'a new password': (c) => askPasswordChange(c, submit: (_, _) async {}),
    'a custom reminder': (c) => showCustomDelayDialog(c, allDay: false, initialMinutes: 45),
    'a confirmation': (c) => confirmDialog(c,
        title: 'Supprimer le calendrier ?', message: 'Tous ses événements seront perdus. ' * 6, confirmLabel: 'Supprimer'),
  };
  for (final MapEntry(key: name, value: show) in forms.entries) {
    testWidgets('$name, behind the keyboard', (tester) async {
      final context = await open(tester, size: const Size(640, 360), textScale: 1.3, keyboard: 180);
      show(context);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  final screens = <String, Widget Function(EventOccurrence occurrence)>{
    'the editor': (_) => const EventEditorScreen(),
    'the editor of a series': (o) => EventEditorScreen(occurrence: o),
    'the details': (o) => EventDetailsScreen(occurrence: o),
    'the settings': (_) => const SettingsScreen(),
    'the settings of the reminders': (_) => const ReminderSettingsScreen(),
    'the choice of a source': (_) => const AddCalendarScreen(),
    'the form of a server': (_) => const CalDavAccountScreen(),
    'the form of a feed': (_) => const IcalSubscriptionScreen(),
  };
  for (final MapEntry(key: name, value: build) in screens.entries) {
    for (final locale in const [Locale('fr', 'FR'), Locale('en', 'US')]) {
      testWidgets('$name on a small screen with a large font (${locale.languageCode})', (tester) async {
        final event = CalendarEvent(
            id: 'series', calendarId: 'local:default', title: 'Réunion hebdomadaire de coordination',
            start: DateTime(2026, 11, 10, 14), end: DateTime(2026, 11, 10, 15), rrule: 'FREQ=WEEKLY;BYDAY=TU,TH',
            location: '12 rue de la République, 69001 Lyon', description: 'Ordre du jour ' * 10,
            reminders: const [Reminder(10, ReminderType.push), Reminder(0, ReminderType.alarm)]);
        final repository = await seededRepository(today: testToday);
        await repository.upsertEvent(event);
        await openApp(tester, repository: repository, size: const Size(360, 640), textScale: 2, locale: locale);
        // The screen behind has its own tests.
        while (tester.takeException() != null) {}
        final occurrence = EventOccurrence(event: event, start: event.start, end: event.end, color: Colors.blue);
        Navigator.of(tester.element(find.byType(HomeScreen)))
            .push(MaterialPageRoute<void>(builder: (_) => build(occurrence)));
        await tester.pumpAndSettle();
        for (var i = 0; i < 8; i++) {
          expect(tester.takeException(), isNull);
          await tester.drag(find.byType(Scrollable).hitTestable().first, const Offset(0, -300), warnIfMissed: false);
          await tester.pumpAndSettle();
        }
      });
    }
  }
}
