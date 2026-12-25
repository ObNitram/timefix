import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/event/scope_dialog.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/reminders/reminder_picker.dart';
import 'package:timefix/ui/widgets/common.dart';
import 'package:timefix/ui/widgets/form_dialogs.dart';

import '../helpers.dart';
import 'views_support.dart';

/// Dialogs on small screens, with large fonts or behind the keyboard: all their
/// content can be reached. An overflow is an error in these tests.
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
}
