import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/calendars/add_calendar_screen.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/onboarding/start_screen.dart';

import '../fakes/fake_caldav_server.dart';
import 'harness.dart';

void main() {
  testWidgets('first launch: connect to a server', (tester) async {
    final server = FakeCalDavServer()..addCalendar('work', 'Travail');
    final repo = InMemoryCalendarRepository();
    await pumpApp(tester, repository: repo, caldav: server);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);
    // Nothing is created before the answer.
    expect(await repo.getSources(), isEmpty);

    // Going back from the form comes back to the question.
    await tap(tester, find.text('Me connecter à mon serveur TimeFix'));
    await tap(tester, find.byType(BackButton));
    expect(find.byType(OnboardingScreen), findsOneWidget);

    await tap(tester, find.text('Me connecter à mon serveur TimeFix'));
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'cal.test');
    await tester.enterText(fields.at(1), 'bob');
    await tester.enterText(fields.at(2), 'pw');
    await tapAndSend(tester, find.widgetWithText(FilledButton, 'Se connecter'));
    expect(find.byType(CalDavAccountScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect((await repo.getSources()).single.type, SourceType.caldav);
    expect(appContainer.read(settingsProvider).onboardingDone, isTrue);
  });

  testWidgets('first launch: use without an account', (tester) async {
    final repo = InMemoryCalendarRepository();
    await pumpApp(tester, repository: repo);
    await tap(tester, find.text('Utiliser sans compte'));
    expect(find.byType(HomeScreen), findsOneWidget);
    expect((await repo.getCalendars()).single.name, 'Mon calendrier');
    expect(appContainer.read(settingsProvider).onboardingDone, isTrue);
  });

  testWidgets('an app that already has calendars does not ask', (tester) async {
    await pumpApp(tester, repository: await phoneRepository());
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.byType(OnboardingScreen), findsNothing);
  });

  testWidgets('once answered, the app without any calendar gets one', (tester) async {
    final repo = InMemoryCalendarRepository();
    await pumpApp(tester, repository: repo, prefs: {'onboardingDone': true});
    expect(find.byType(HomeScreen), findsOneWidget);
    expect((await repo.getCalendars()).single.name, 'Mon calendrier');
  });

  testWidgets('a server alone is enough: no calendar is added on the phone', (tester) async {
    final repo = InMemoryCalendarRepository();
    await repo.upsertSource(const CalendarSource(id: 's', type: SourceType.caldav, name: 'bob'));
    await pumpApp(tester, repository: repo, prefs: {'onboardingDone': true});
    expect(await repo.getCalendars(), isEmpty);
  });
}
