import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/navigation.dart';

import '../fakes/fake_caldav_server.dart';
import 'harness.dart';

String ics(String title, {String day = '20260721', String extra = ''}) => [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Test//EN',
      'BEGIN:VEVENT',
      'UID:meeting',
      'DTSTAMP:20260701T000000Z',
      'DTSTART:${day}T120000Z',
      'DTEND:${day}T130000Z',
      'SUMMARY:$title',
      if (extra.isNotEmpty) extra,
      'END:VEVENT',
      'END:VCALENDAR',
      '',
    ].join('\r\n');

void main() {
  late FakeCalDavServer server;
  late InMemoryCalendarRepository repo;
  late CredentialStore credentials;

  Future<void> start(WidgetTester tester, {String extra = ''}) async {
    server = FakeCalDavServer()..addCalendar('work', 'Travail');
    server.putObject('work', 'meeting.ics', ics('Réunion', extra: extra));
    repo = InMemoryCalendarRepository();
    credentials = InMemoryCredentialStore();
    await pumpApp(tester,
        repository: repo, caldav: server, credentials: credentials, prefs: {'onboardingDone': true});
    await withServer(
        tester,
        () => appContainer
            .read(syncServiceProvider)
            .addCalDavAccount(serverUrl: 'https://cal.test', username: 'bob', password: 'pw'));
    appContainer.read(dataRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
  }

  Future<EventOccurrence> stored() async {
    final event =
        (await repo.searchEvents('Réunion', {for (final c in await repo.getCalendars()) c.id})).first;
    return occurrenceOf(repo, event.id);
  }

  Finder field(String text) => find.widgetWithText(TextField, text);
  Finder save() => find.widgetWithText(FilledButton, 'Enregistrer');

  testWidgets("a conflict shows the server's version and keeps the user's text", (tester) async {
    await start(tester);
    openEventEditor(appContext, occurrence: await stored());
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Réunion à préparer');
    await tester.pump();
    server.putObject('work', 'meeting.ics', ics('Réunion reportée', extra: 'LOCATION:Salle B'));
    await tapAndSend(tester, save());

    expect(find.textContaining("Voici sa nouvelle version"), findsOneWidget);
    expect(field('Réunion reportée'), findsOneWidget);
    expect(field('Salle B'), findsOneWidget);

    // Only what the user changed replaces the server's version.
    await tap(tester, find.text('Reprendre mes modifications'));
    expect(field('Réunion à préparer'), findsOneWidget);
    expect(field('Salle B'), findsOneWidget);
    expect(find.text('Reprendre mes modifications'), findsNothing);
    await tapAndSend(tester, save());
    expect(save(), findsNothing);
    expect(server.contents('work').single, contains('SUMMARY:Réunion à préparer'));
    expect(server.contents('work').single, contains('LOCATION:Salle B'));
  });

  testWidgets('an event deleted elsewhere can be created again with the changes', (tester) async {
    await start(tester);
    openEventEditor(appContext, occurrence: await stored());
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Autre titre');
    await tester.pump();
    server.removeObject('work', 'meeting.ics');
    await tapAndSend(tester, save());
    expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
    // Not without asking, and nothing the user typed is lost.
    expect(server.contents('work'), isEmpty);
    expect(field('Autre titre'), findsOneWidget);
    await tapAndSend(tester, save());
    expect(save(), findsNothing);
    expect(server.contents('work').single, contains('SUMMARY:Autre titre'));
  });

  testWidgets('without any change to keep, the editor of a deleted event closes', (tester) async {
    await start(tester);
    final occurrence = await stored();
    openEventEditor(appContext, occurrence: occurrence);
    await tester.pumpAndSettle();
    await repo.deleteEvent(occurrence.event.id);
    await tapAndSend(tester, save());
    expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
    expect(save(), findsNothing);
  });

  testWidgets('one occurrence of a deleted series becomes a single event', (tester) async {
    await start(tester, extra: 'RRULE:FREQ=WEEKLY');
    openEventEditor(appContext, occurrence: await stored());
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Autre titre');
    await tester.pump();
    server.removeObject('work', 'meeting.ics');
    await tap(tester, save());
    await tapAndSend(tester, find.text('OK'));
    expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
    await tapAndSend(tester, save());
    expect(server.contents('work').single, contains('SUMMARY:Autre titre'));
    expect(server.contents('work').single, isNot(contains('RRULE')));
  });

  testWidgets('an event deleted by a synchronisation is not created again', (tester) async {
    await start(tester);
    final occurrence = await stored();
    openEventEditor(appContext, occurrence: occurrence);
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Autre titre');
    await tester.pump();
    await repo.deleteEvent(occurrence.event.id);
    await tapAndSend(tester, save());
    expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
    expect(await repo.getEvent(occurrence.event.id), isNull);
    expect(server.log.where((l) => l.startsWith('PUT')), isEmpty);
  });

  testWidgets('details: a conflict while deleting shows the new version', (tester) async {
    await start(tester);
    await openScreen(tester, EventDetailsScreen(occurrence: await stored()));
    server.putObject('work', 'meeting.ics', ics('Réunion reportée'));
    await tap(tester, find.byTooltip('Supprimer'));
    await tapAndSend(tester, find.widgetWithText(TextButton, 'Supprimer'));
    expect(find.textContaining('a été modifié ailleurs'), findsOneWidget);
    expect(find.byType(EventDetailsScreen), findsOneWidget);
    expect(find.text('Réunion reportée'), findsOneWidget);
    // The second time, on the version shown, it works.
    await tap(tester, find.byTooltip('Supprimer'));
    await tapAndSend(tester, find.widgetWithText(TextButton, 'Supprimer'));
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(server.contents('work'), isEmpty);
  });

  testWidgets('an error of the server is explained in plain words', (tester) async {
    await start(tester);
    openEventEditor(appContext, occurrence: await stored());
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Autre titre');
    await tester.pump();
    server.intercept = (r) => r.method == 'PUT' ? http.Response('entity too large', 413) : null;
    await tapAndSend(tester, save());
    expect(find.text('Cet événement est trop volumineux pour le serveur.'), findsOneWidget);
    // The editor stays open with the text.
    expect(field('Autre titre'), findsOneWidget);
  });

  testWidgets('a save that fails after a press on back loses no text', (tester) async {
    await start(tester);
    openEventEditor(appContext, occurrence: await stored());
    await tester.pumpAndSettle();
    await tester.enterText(field('Réunion'), 'Autre titre');
    await tester.pump();
    final answer = Completer<http.Response?>();
    server.intercept = (r) => r.method == 'PUT' ? answer.future : null;
    await tester.tap(save());
    await tester.pump();
    await tester.binding.handlePopRoute();
    // Less than the time after which the change waits on the phone.
    await tester.pump(const Duration(seconds: 1));
    // It is too late to discard the change: no such question.
    expect(find.text('Abandonner les modifications ?'), findsNothing);
    answer.complete(http.Response('entity too large', 413));
    await withServer(tester, () async {});
    expect(find.text('Cet événement est trop volumineux pour le serveur.'), findsOneWidget);
    expect(field('Autre titre'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Abandonner les modifications ?'), findsOneWidget);
  });

  testWidgets('details: the wait for the server is shown while deleting', (tester) async {
    await start(tester);
    await openScreen(tester, EventDetailsScreen(occurrence: await stored()));
    final answer = Completer<http.Response?>();
    server.intercept = (r) => r.method == 'DELETE' ? answer.future : null;
    await tap(tester, find.byTooltip('Supprimer'));
    await tester.tap(find.widgetWithText(TextButton, 'Supprimer'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    for (final name in ['Supprimer', 'Modifier']) {
      final button = find.ancestor(of: find.byTooltip(name), matching: find.byType(IconButton));
      expect(tester.widget<IconButton>(button).onPressed, isNull, reason: name);
    }
    answer.complete(null);
    await withServer(tester, () async {});
    expect(find.byType(EventDetailsScreen), findsNothing);
    expect(server.contents('work'), isEmpty);
  });
}
