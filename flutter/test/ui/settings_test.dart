import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/caldav/pending_changes.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/calendars/add_calendar_screen.dart';
import 'package:timefix/ui/settings/conflicts_screen.dart';
import 'package:timefix/ui/settings/settings_screen.dart';
import 'package:timefix/ui/settings/source_screen.dart';
import 'package:timefix/ui/widgets/sync_banner.dart';

import '../helpers.dart';
import 'harness.dart';

/// Records what the screens ask, without any network.
class FakeSyncService extends SyncService {
  FakeSyncService(CalendarRepository repository, {required super.ical, required super.google})
      : super(repository: repository);

  final calls = <String>[];
  PendingChanges pending = const PendingChanges();
  bool timefixServer = true;

  /// Error of the next call.
  Object? failure;

  /// When set, [addCalDavAccount] ends with it.
  Completer<void>? connection;

  /// What each connection was given to know that the user gave up.
  final cancelled = <bool Function()>[];

  Future<void> _call(String call) async {
    calls.add(call);
    final f = failure;
    failure = null;
    if (f != null) throw f;
  }

  @override
  Future<void> updateCalendar(CalendarInfo cal, {String? name, Color? color}) async {
    await _call('update ${cal.id} ${name ?? ''}${color == null ? '' : 'color'}');
    await repository.upsertCalendar(cal.copyWith(name: name, color: color));
  }

  @override
  Future<void> deleteCalendar(CalendarInfo cal) async {
    await _call('delete ${cal.id}');
    await repository.deleteCalendar(cal.id);
  }

  @override
  Future<bool> supportsPasswordChange(CalendarSource source) async => timefixServer;

  @override
  Future<void> changeServerPassword(CalendarSource source, {required String current, required String next}) =>
      _call('change $current $next');

  @override
  Future<void> updateCalDavPassword(CalendarSource source, String password) => _call('saved $password');

  @override
  Future<PendingChanges> pendingChanges() async => pending;

  @override
  Future<void> resolveConflict(SyncConflict conflict, {required bool keepMine}) async {
    await _call('resolve ${conflict.id} ${keepMine ? 'mine' : 'theirs'}');
    pending = PendingChanges(conflicts: [
      for (final c in pending.conflicts)
        if (c.id != conflict.id) c,
    ]);
  }

  @override
  Future<CalendarSource> addCalDavAccount(
      {required String serverUrl,
      required String username,
      required String password,
      bool Function()? isCancelled}) async {
    if (isCancelled != null) cancelled.add(isCancelled);
    await _call('connect $serverUrl $username');
    await connection?.future;
    return addServer(repository, id: 'new', username: username);
  }

  @override
  Future<void> removeSource(CalendarSource source) async {
    await _call('remove ${source.id}');
    await super.removeSource(source);
  }
}

Future<CalendarSource> addServer(CalendarRepository repo,
    {String id = 'server', String username = 'bob', String? error}) async {
  final source = CalendarSource(
    id: id,
    type: SourceType.caldav,
    name: '$username@cal.test',
    url: 'https://cal.test/dav/calendars/$username/',
    username: username,
    lastError: error,
  );
  await repo.upsertSource(source);
  await repo.upsertCalendar(CalendarInfo(
      id: '$id:work', sourceId: id, name: 'Travail', color: calendarPalette[1].color, sortOrder: 10));
  await repo.upsertCalendar(CalendarInfo(
      id: '$id:team',
      sourceId: id,
      name: 'Équipe',
      color: calendarPalette[2].color,
      readOnly: true,
      sortOrder: 11));
  return source;
}

void main() {
  late FakeSyncService sync;

  Future<InMemoryCalendarRepository> start(WidgetTester tester,
      {InMemoryCalendarRepository? repository, Map<String, Object> prefs = const {}}) async {
    final repo = repository ?? await phoneRepository();
    await pumpApp(tester, repository: repo, prefs: prefs, overrides: [
      syncServiceProvider.overrideWith((ref) => sync = FakeSyncService(repo,
          ical: ref.watch(icalServiceProvider), google: ref.watch(googleGatewayProvider))),
    ]);
    appContainer.read(syncServiceProvider);
    return repo;
  }

  Future<InMemoryCalendarRepository> openServer(WidgetTester tester,
      {String? error, Map<String, Object> prefs = const {}, PendingChanges? pending}) async {
    final repo = await phoneRepository();
    await addServer(repo, error: error);
    await start(tester, repository: repo, prefs: prefs);
    if (pending != null) {
      sync.pending = pending;
      appContainer.read(dataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
    }
    await openScreen(tester, const SourceScreen(sourceId: 'server'));
    return repo;
  }

  Finder menuOf(String calendar) => find.descendant(
      of: find.widgetWithText(ListTile, calendar), matching: find.byType(PopupMenuButton<VoidCallback>));

  group('settings', () {
    testWidgets('the default calendar can be chosen, and left to the app', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo);
      await start(tester, repository: repo);
      await openScreen(tester, const SettingsScreen());
      expect(find.text('Automatique (Travail)'), findsOneWidget);
      await tap(tester, find.text('Calendrier par défaut'));
      // Read-only calendars are not proposed.
      expect(find.text('Équipe'), findsNothing);
      await tap(tester, find.text('Téléphone'));
      expect(appContainer.read(settingsProvider).defaultCalendarId, 'phone');
      expect(find.text('Téléphone'), findsOneWidget);
      await tap(tester, find.text('Calendrier par défaut'));
      await tap(tester, find.text('Automatique'));
      expect(appContainer.read(settingsProvider).defaultCalendarId, isNull);
    });

    testWidgets('declined events, wallpaper colors, version and licenses', (tester) async {
      PackageInfo.setMockInitialValues(
          appName: 'TimeFix', packageName: 'x', version: '2.3.4', buildNumber: '56', buildSignature: '');
      await start(tester);
      await openScreen(tester, const SettingsScreen());
      await tap(tester, find.text('Afficher les événements refusés'));
      expect(appContainer.read(settingsProvider).showDeclined, isFalse);
      await tap(tester, find.text("Couleurs du fond d'écran"));
      expect(appContainer.read(settingsProvider).dynamicColor, isFalse);
      expect(find.text('Version 2.3.4 (56)'), findsOneWidget);
      await tap(tester, find.text('Licences'));
      expect(find.byType(LicensePage), findsOneWidget);
    });

    testWidgets('errors of the accounts are written for humans', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo, error: 'PROPFIND 502 on https://cal.test/dav/');
      await start(tester, repository: repo);
      await openScreen(tester, const SettingsScreen());
      expect(find.textContaining('PROPFIND'), findsNothing);
      expect(find.text('Le serveur a rencontré un problème. Réessayez plus tard.'), findsOneWidget);
    });
  });

  group('calendars of a server', () {
    testWidgets('rename, with a dialog that closes cleanly', (tester) async {
      final repo = await openServer(tester);
      await tap(tester, menuOf('Travail'));
      await tap(tester, find.text('Renommer'));
      final field = find.byType(TextField);
      await tester.enterText(field, '  ');
      await tester.pump();
      expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'OK')).onPressed, isNull);
      await tester.enterText(field, 'Bureau');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(sync.calls, ['update server:work Bureau']);
      expect((await repo.getCalendar('server:work'))!.name, 'Bureau');
      expect(find.text('Bureau'), findsOneWidget);
    });

    testWidgets('change the color', (tester) async {
      await openServer(tester);
      await tap(tester, menuOf('Travail'));
      await tap(tester, find.text('Couleur'));
      await tap(tester, find.text('Tomate'));
      expect(sync.calls, ['update server:work color']);
    });

    testWidgets('delete, after a clear warning, and forget the default calendar', (tester) async {
      final repo = await openServer(tester, prefs: {'defaultCalendarId': 'server:work'});
      await tap(tester, menuOf('Travail'));
      await tap(tester, find.text('Supprimer le calendrier'));
      expect(find.textContaining('Ils disparaîtront de tous vos appareils'), findsOneWidget);
      expect(sync.calls, isEmpty);
      await tap(tester, find.widgetWithText(TextButton, 'Supprimer'));
      expect(sync.calls, ['delete server:work']);
      expect(await repo.getCalendar('server:work'), isNull);
      expect(appContainer.read(settingsProvider).defaultCalendarId, isNull);
    });

    testWidgets('a refusal of the server is explained and changes nothing', (tester) async {
      final repo = await openServer(tester);
      sync.failure = CalDavException('DELETE 403 on /x', statusCode: 403);
      await tap(tester, menuOf('Travail'));
      await tap(tester, find.text('Supprimer le calendrier'));
      await tap(tester, find.widgetWithText(TextButton, 'Supprimer'));
      expect(find.textContaining("vous n'avez pas les droits"), findsOneWidget);
      expect(await repo.getCalendar('server:work'), isNotNull);
    });

    testWidgets('a read-only calendar only has a color', (tester) async {
      await openServer(tester);
      await tap(tester, menuOf('Équipe'));
      expect(find.byType(PopupMenuItem<VoidCallback>), findsOneWidget);
      expect(find.text('Couleur'), findsOneWidget);
    });
  });

  group('calendars of the phone', () {
    testWidgets('the last one stays when there is nowhere else to write', (tester) async {
      await start(tester);
      await openScreen(tester, const SourceScreen(sourceId: 'local'));
      await tap(tester, menuOf('Téléphone'));
      expect(find.text('Renommer'), findsOneWidget);
      expect(find.text('Supprimer le calendrier'), findsNothing);
    });

    testWidgets('the last one can go once a server is connected', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo);
      await start(tester, repository: repo);
      await openScreen(tester, const SourceScreen(sourceId: 'local'));
      await tap(tester, menuOf('Téléphone'));
      await tap(tester, find.text('Supprimer le calendrier'));
      await tap(tester, find.widgetWithText(TextButton, 'Supprimer'));
      expect(find.byType(SourceScreen), findsNothing);
      expect((await repo.getSources()).map((s) => s.id), ['server']);
    });
  });

  group('password', () {
    testWidgets('refused: the message leads to the saved password', (tester) async {
      await openServer(tester, error: '${CalDavAuthException()}');
      expect(find.text('Mot de passe refusé par le serveur. Mettez à jour le mot de passe enregistré.'),
          findsOneWidget);
      // The technical text is one tap away.
      expect(find.textContaining('401'), findsNothing);
      await tap(tester, find.text('Détails'));
      expect(find.textContaining('401'), findsOneWidget);
      await tap(tester, find.text('Fermer'));

      await tap(tester, find.widgetWithText(TextButton, 'Mettre à jour le mot de passe enregistré'));
      await tester.enterText(find.byType(TextField), 'faux');
      sync.failure = CalDavAuthException();
      await tap(tester, find.text('OK'));
      expect(find.text('Identifiant ou mot de passe incorrect'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'bon');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(sync.calls, ['saved faux', 'saved bon']);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Mot de passe mis à jour'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('changed on a TimeFix server', (tester) async {
      await openServer(tester);
      await tap(tester, find.text('Changer mon mot de passe'));
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'ancien');
      await tester.enterText(fields.at(1), 'court');
      await tester.enterText(fields.at(2), 'autre');
      await tap(tester, find.text('OK'));
      expect(find.text('8 caractères au minimum'), findsOneWidget);
      expect(find.text('Les deux mots de passe sont différents'), findsOneWidget);
      expect(sync.calls, isEmpty);

      await tester.enterText(fields.at(1), 'nouveau-secret');
      await tester.enterText(fields.at(2), 'nouveau-secret');
      sync.failure = CalDavException('PUT 403', statusCode: 403);
      await tap(tester, find.text('OK'));
      expect(find.text('Le mot de passe actuel est incorrect'), findsOneWidget);
      await tap(tester, find.text('OK'));
      expect(sync.calls.last, 'change ancien nouveau-secret');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Mot de passe changé'), findsOneWidget);
    });

    testWidgets('other servers only have the saved password', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo);
      await start(tester, repository: repo);
      sync.timefixServer = false;
      await openScreen(tester, const SourceScreen(sourceId: 'server'));
      expect(find.text('Changer mon mot de passe'), findsNothing);
      expect(find.text('Mettre à jour le mot de passe enregistré'), findsOneWidget);
    });
  });

  group('changes to send', () {
    SyncConflict conflict(int id, String title, {bool mineDeleted = false, bool theirsDeleted = false}) =>
        SyncConflict(
          id: id,
          calendar: CalendarInfo(
              id: 'server:work', sourceId: 'server', name: 'Travail', color: calendarPalette[1].color),
          title: title,
          start: DateTime(2026, 7, 23, 9),
          mineDeleted: mineDeleted,
          theirsDeleted: theirsDeleted,
        );

    testWidgets('each conflict is decided by the user', (tester) async {
      await openServer(tester,
          pending: PendingChanges(conflicts: [
            conflict(1, 'Réunion'),
            conflict(2, 'Dentiste', mineDeleted: true),
            conflict(3, 'Sport', theirsDeleted: true),
            conflict(4, 'Cinéma', mineDeleted: true, theirsDeleted: true),
          ]));
      await tap(tester, find.text('4 modifications à vérifier'));
      expect(find.text('Modifié sur cet appareil et sur le serveur'), findsOneWidget);
      expect(find.text('Jeudi 23 juillet · Travail'), findsNWidgets(4));
      expect(find.text('Déplacé sur cet appareil, déplacé ou supprimé sur le serveur'), findsOneWidget);
      await tap(tester, find.text('Garder ma version').first);
      expect(find.text('Réunion'), findsNothing);
      await tap(tester, find.text('Supprimer quand même'));
      await tap(tester, find.text('Accepter la suppression'));
      await tap(tester, find.text('Garder celle du serveur'));
      expect(sync.calls, ['resolve 1 mine', 'resolve 2 mine', 'resolve 3 theirs', 'resolve 4 theirs']);
      expect(find.text('Rien à vérifier'), findsOneWidget);
    });

    testWidgets('removing an account warns about the changes that would be lost', (tester) async {
      // Three others belong to another account.
      final repo = await openServer(tester,
          pending: const PendingChanges(waiting: 5, waitingBySource: {'server': 2, 'other': 3}));
      expect(find.text("2 modifications en attente d'envoi"), findsOneWidget);
      await tap(tester, find.text('Supprimer la source'));
      expect(find.textContaining('2 modifications pas encore envoyées seront perdues.'), findsOneWidget);
      expect(find.textContaining('Rien ne sera supprimé du compte'), findsOneWidget);
      await tap(tester, find.widgetWithText(TextButton, 'Supprimer'));
      expect(find.byType(SourceScreen), findsNothing);
      expect(await repo.getSource('server'), isNull);
    });

    testWidgets('the banner tells what needs attention, the most urgent first', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo);
      await start(tester, repository: repo);
      Future<void> show(PendingChanges pending) async {
        sync.pending = pending;
        appContainer.read(dataRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
      }

      await openScreen(tester, const Scaffold(body: Column(children: [SyncBanner()])));
      expect(tester.getSize(find.byType(SyncBanner)).height, 0);
      await show(const PendingChanges(waiting: 1));
      expect(find.text("1 modification en attente d'envoi"), findsOneWidget);
      await addServer(repo, error: '${CalDavAuthException()}');
      await show(const PendingChanges(waiting: 1));
      expect(find.text('bob@cal.test : mot de passe refusé'), findsOneWidget);
      await show(PendingChanges(waiting: 1, conflicts: [conflict(1, 'Réunion')]));
      expect(find.text('1 modification à vérifier'), findsOneWidget);
      await tap(tester, find.text('Vérifier'));
      expect(find.byType(ConflictsScreen), findsOneWidget);
    });
  });

  group('adding a server', () {
    Future<void> fill(WidgetTester tester, {String url = 'cal.example.org', String username = 'anna'}) async {
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), url);
      await tester.enterText(fields.at(1), username);
      await tester.enterText(fields.at(2), 'secret');
      await tester.pump();
    }

    testWidgets('comes first, and goes back to the calendar once connected', (tester) async {
      final repo = await start(tester);
      await openScreen(tester, const AddCalendarScreen());
      final titles =
          tester.widgetList<ListTile>(find.byType(ListTile)).map((t) => (t.title! as Text).data).toList();
      expect(titles.first, 'Serveur TimeFix ou CalDAV');
      await tap(tester, find.text('Serveur TimeFix ou CalDAV'));
      await fill(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Se connecter'));
      expect(find.byType(AddCalendarScreen), findsNothing);
      expect(find.byType(CalDavAccountScreen), findsNothing);
      expect(find.text('Calendrier ajouté'), findsOneWidget);
      expect(await repo.getSource('new'), isNotNull);
    });

    testWidgets('an address without https is pointed out', (tester) async {
      await start(tester);
      await openScreen(tester, const CalDavAccountScreen());
      await fill(tester);
      expect(find.textContaining('« https:// »'), findsNothing);
      await fill(tester, url: 'http://cal.example.org');
      expect(find.textContaining('« https:// »'), findsOneWidget);
    });

    testWidgets('a failure is explained and can be tried again', (tester) async {
      await start(tester);
      await openScreen(tester, const CalDavAccountScreen());
      await fill(tester);
      for (final (error, message) in [
        (CalDavAuthException(), 'Identifiant ou mot de passe incorrect'),
        (CalDavException('PROPFIND 405 on /', statusCode: 405), 'Aucun calendrier trouvé à cette adresse.'),
        (CalDavException('HandshakeException: x'), 'certificat'),
      ]) {
        sync.failure = error;
        await tap(tester, find.widgetWithText(FilledButton, 'Se connecter'));
        expect(find.textContaining(message), findsOneWidget);
      }
    });

    testWidgets('an account already connected is refused', (tester) async {
      final repo = await phoneRepository();
      await addServer(repo);
      await start(tester, repository: repo);
      await openScreen(tester, const CalDavAccountScreen());
      await fill(tester, url: 'https://CAL.test/dav/', username: 'Bob');
      await tap(tester, find.widgetWithText(FilledButton, 'Se connecter'));
      expect(find.text('Ce compte est déjà connecté.'), findsOneWidget);
      expect(sync.calls, isEmpty);
    });

    testWidgets('giving up leaves no account behind', (tester) async {
      final repo = await start(tester);
      for (final leave in [false, true]) {
        await openScreen(tester, const CalDavAccountScreen());
        await fill(tester);
        final connection = sync.connection = Completer<void>();
        await tester.tap(find.widgetWithText(FilledButton, 'Se connecter'));
        await tester.pump();
        expect(find.text('Connexion et téléchargement des calendriers…'), findsOneWidget);
        if (leave) {
          await tester.tap(find.byType(BackButton));
        } else {
          await tester.tap(find.text('Annuler'));
          await tester.pump();
          expect(find.widgetWithText(FilledButton, 'Se connecter'), findsOneWidget);
        }
        // The server answers after all.
        connection.complete();
        await tester.pumpAndSettle();
        expect(await repo.getSource('new'), isNull);
        expect(sync.calls.last, 'remove new');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('each connection knows whether the user gave it up', (tester) async {
      await start(tester);
      await openScreen(tester, const CalDavAccountScreen());
      await fill(tester);
      sync.connection = Completer<void>();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.widgetWithText(FilledButton, 'Se connecter'));
        await tester.pump();
        if (i == 0) await tester.tap(find.text('Annuler'));
        await tester.pump();
      }
      expect([for (final c in sync.cancelled) c()], [true, false]);
      sync.connection!.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('the same iCal link is not added twice', (tester) async {
      final repo = await phoneRepository();
      await repo.upsertSource(const CalendarSource(
          id: 'ical:1', type: SourceType.ical, name: 'Vacances', url: 'https://example.org/a.ics'));
      await start(tester, repository: repo);
      await openScreen(tester, const IcalSubscriptionScreen());
      await tester.enterText(find.byType(TextFormField).first, 'webcal://example.org/a.ics');
      await tap(tester, find.widgetWithText(FilledButton, "S'abonner"));
      expect(find.text('Vous êtes déjà abonné à ce calendrier'), findsOneWidget);
    });
  });

  testWidgets('a new calendar of the phone', (tester) async {
    final repo = await start(tester);
    await openScreen(tester, const AddCalendarScreen());
    await tap(tester, find.text('Nouveau calendrier local'));
    await tester.enterText(find.byType(TextField), 'Famille');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect((await repo.getCalendars()).map((c) => c.name), contains('Famille'));
    expect(find.byType(AddCalendarScreen), findsNothing);
  });

  testWidgets('a cancelled Google sign-in is not an error', (tester) async {
    final repo = await phoneRepository();
    await pumpApp(tester, repository: repo, google: _CancelledGoogle());
    await openScreen(tester, const AddCalendarScreen());
    await tap(tester, find.text('Compte Google'));
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(AddCalendarScreen), findsOneWidget);
  });
}

class _CancelledGoogle extends FakeGoogleGateway {
  @override
  Future<String> signIn() async => throw const GoogleSignInException(code: GoogleSignInExceptionCode.canceled);
}
