import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/reminders/refresh_handshake.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/settings/settings_screen.dart';
import 'package:timefix/ui/views/week/week_view.dart';
import 'package:timezone/timezone.dart' as tz;

import '../helpers.dart';
import 'harness.dart';

const _widget = MethodChannel('timefix/widget');
const _launch = MethodChannel('timefix/launch');

/// The native side of the widget.
class _FakeWidget {
  _FakeWidget(WidgetTester tester, {this.canPin = false}) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_widget, _answer);
    addTearDown(() => messenger.setMockMethodCallHandler(_widget, null));
  }

  final bool canPin;
  final updates = <Map<String, Object?>>[];
  int pins = 0;

  Future<Object?> _answer(MethodCall call) async {
    switch (call.method) {
      case 'update':
        updates.add(jsonDecode(call.arguments as String) as Map<String, Object?>);
        return null;
      case 'canPin':
        return canPin;
      case 'pin':
        pins++;
        return true;
    }
    throw MissingPluginException();
  }

  /// Titles of the week that starts on [start], in the last update.
  Set<Object?> titles(String start) {
    final week = (updates.last['weeks']! as List)
        .cast<Map<String, Object?>>()
        .singleWhere((w) => w['start'] == start);
    return {
      for (final kind in ['allDay', 'timed'])
        for (final item in (week[kind]! as List).cast<Map<String, Object?>>()) item['title'],
    };
  }
}

/// A server that answers when [answer] is completed.
class _SlowSync extends Fake implements SyncService {
  final answer = Completer<SyncReport>();

  @override
  Future<SyncReport> syncAll({bool interactive = false}) => answer.future;
}

/// Time after which a change reaches the widget.
const _soon = Duration(milliseconds: 1100);

void main() {
  Future<void> open(WidgetTester tester, Map<String, Object?> request) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _launch.name, _launch.codec.encodeMethodCall(MethodCall('open', request)), (_) {});
    await tester.pumpAndSettle();
  }

  Future<InMemoryCalendarRepository> start(WidgetTester tester, {Map<String, Object> prefs = const {}}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_launch, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(_launch, null));
    final repository = await seededRepository(today: testNow);
    await pumpApp(tester, repository: repository, prefs: prefs);
    return repository;
  }

  group('what the widget shows', () {
    testWidgets('follows the events, the calendars and the settings', (tester) async {
      final widget = _FakeWidget(tester);
      final repository = await start(tester);
      await tester.pump(_soon);
      expect(widget.titles('2026-07-20'), containsAll(['Réunion d\'équipe', 'Vacances', 'Yoga']));

      Future<void> change(Future<void> Function() action) async {
        await action();
        appContainer.read(dataRevisionProvider.notifier).bump();
        final before = widget.updates.length;
        await tester.pump(_soon);
        expect(widget.updates, hasLength(before + 1));
      }

      await change(() => repository.upsertEvent(CalendarEvent(
          id: 'new', calendarId: 'local:default', title: 'Coiffeur',
          start: DateTime(2026, 7, 23, 18), end: DateTime(2026, 7, 23, 19),
          selfResponse: AttendeeStatus.declined)));
      expect(widget.titles('2026-07-20'), contains('Coiffeur'));

      final sport = (await repository.getCalendars()).singleWhere((c) => c.id == 'local:sport');
      await change(() => repository.upsertCalendar(sport.copyWith(visible: false)));
      expect(widget.titles('2026-07-20'), isNot(contains('Yoga')));

      final settings = appContainer.read(settingsProvider.notifier);
      settings.setShowDeclined(false);
      await tester.pump(_soon);
      expect(widget.titles('2026-07-20'), isNot(contains('Coiffeur')));
      settings.setFirstWeekday(DateTime.sunday);
      await tester.pump(_soon);
      expect(widget.titles('2026-07-19'), contains('Réunion d\'équipe'));
    });

    testWidgets('is written before the app leaves the screen', (tester) async {
      final widget = _FakeWidget(tester);
      final repository = await start(tester);
      await tester.pump(_soon);
      await repository.deleteEvent('1');
      appContainer.read(dataRevisionProvider.notifier).bump();
      final before = widget.updates.length;
      leaveApp(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(widget.updates, hasLength(before + 1));
      expect(widget.titles('2026-07-20'), isNot(contains('Réunion d\'équipe')));
      returnToApp(tester);
      await tester.pumpAndSettle();
      await tester.pump(_soon);
    });
  });

  testWidgets('is written again when the system asks the open app, in the time zone of the phone', (tester) async {
    final widget = _FakeWidget(tester);
    await start(tester);
    await tester.pump(_soon);
    final before = tz.local;
    addTearDown(() => tz.setLocalLocation(before));
    final messenger = tester.binding.defaultBinaryMessenger;
    const zone = MethodChannel('flutter_timezone');
    messenger.setMockMethodCallHandler(zone, (_) async => 'Asia/Tokyo');
    addTearDown(() => messenger.setMockMethodCallHandler(zone, null));
    final updates = widget.updates.length;
    final asked = await withServer(tester,
        () => RefreshHandshake.ask(RefreshHandshake.app, message: [false, 'fr'], timeout: const Duration(seconds: 5)));
    expect((asked, tz.local.name), (true, 'Asia/Tokyo'));
    expect(widget.updates.length, greaterThan(updates));
    await tester.pump(_soon);
  });

  testWidgets('the app answers the system once the sync in progress has ended', (tester) async {
    _FakeWidget(tester);
    final sync = _SlowSync();
    await pumpApp(tester,
        repository: await seededRepository(today: testNow),
        overrides: [syncServiceProvider.overrideWithValue(sync)]);
    unawaited(appContainer.read(syncControllerProvider.notifier).syncAll());
    var answered = false;
    final asked = RefreshHandshake.ask(RefreshHandshake.app,
            message: [true, 'fr'], timeout: const Duration(minutes: 5))
        .whenComplete(() => answered = true);
    Future<void> wait(int times) async {
      for (var i = 0; i < times && !answered; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      }
    }

    await wait(40);
    expect(answered, isFalse);
    sync.answer.complete(SyncReport(const {}));
    await wait(1000);
    expect(answered, isTrue);
    expect(await asked, isTrue);
    await tester.pump(_soon);
  });

  testWidgets('a sync that fails while the app is hidden leaves no message for its return', (tester) async {
    _FakeWidget(tester);
    final sync = _SlowSync();
    await pumpApp(tester,
        repository: await seededRepository(today: testNow),
        overrides: [syncServiceProvider.overrideWithValue(sync)]);
    sync.answer.complete(SyncReport(const {'s1': 'refused'}));
    Future<void> syncAll() async {
      await appContainer.read(syncControllerProvider.notifier).syncAll();
      await tester.pumpAndSettle();
    }

    leaveApp(tester);
    await syncAll();
    await syncAll();
    returnToApp(tester);
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    await syncAll();
    expect(find.byType(SnackBar), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('takes the new language of the phone while the app is hidden', (tester) async {
    final widget = _FakeWidget(tester);
    await start(tester);
    await tester.pump(_soon);
    expect(widget.titles('2026-07-20'), isNotEmpty);
    leaveApp(tester);
    await withServer(tester,
        () => RefreshHandshake.ask(RefreshHandshake.app, message: [false, 'en'], timeout: const Duration(seconds: 5)));
    // Weeks start on Sunday in English.
    expect(widget.titles('2026-07-19'), isNotEmpty);
    returnToApp(tester);
    await tester.pumpAndSettle();
    await tester.pump(_soon);
  });

  group('a tap on the widget', () {
    testWidgets('on a day opens it, and "back" returns to the chosen view', (tester) async {
      await start(tester, prefs: {'viewMode': 'month', 'onboardingDone': true});
      await open(tester, {'kind': 'day', 'day': '2026-07-23'});
      expect(tester.widget<WeekView>(find.byType(WeekView)).dayCount, 1);
      expect(appContainer.read(focusedDateProvider), DateTime(2026, 7, 23));
      expect(find.text('Revue de code'), findsOneWidget);

      // The same view on another day.
      await open(tester, {'kind': 'day', 'day': '2026-07-21'});
      expect(appContainer.read(focusedDateProvider), DateTime(2026, 7, 21));
      expect(find.text('Réunion d\'équipe'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(WeekView), findsNothing);
      expect(appContainer.read(settingsProvider).viewMode, CalendarViewMode.month);
    });

    testWidgets('on the title opens the week, over whatever was open', (tester) async {
      await start(tester, prefs: {'viewMode': 'schedule', 'onboardingDone': true});
      await openScreen(tester, const SettingsScreen());
      await open(tester, {'kind': 'week', 'day': '2026-07-27'});
      expect(find.byType(SettingsScreen), findsNothing);
      expect(tester.widget<WeekView>(find.byType(WeekView)).dayCount, 7);
      expect(find.text('Course à pied'), findsOneWidget);
      await open(tester, {'kind': 'week', 'day': '2026-07-20'});
      expect(find.text('Yoga'), findsOneWidget);
    });

    testWidgets('on an event opens its details, one at a time', (tester) async {
      await start(tester, prefs: {'onboardingDone': true});
      Map<String, Object?> event(String id, DateTime from) => {
            'kind': 'event',
            'id': id,
            'start': from.millisecondsSinceEpoch,
            'end': from.add(const Duration(hours: 1)).millisecondsSinceEpoch,
            'day': '2026-07-${from.day}',
          };
      await open(tester, event('1', DateTime(2026, 7, 21, 9)));
      await open(tester, event('3', DateTime(2026, 7, 29, 7)));
      final details = tester.widget<EventDetailsScreen>(find.byType(EventDetailsScreen, skipOffstage: false));
      expect((details.occurrence.title, details.occurrence.start), ('Course à pied', DateTime(2026, 7, 29, 7)));

      // Deleted since the widget was drawn.
      await open(tester, event('gone', DateTime(2026, 7, 23, 9)));
      expect(find.byType(EventDetailsScreen), findsNothing);
      expect(appContainer.read(focusedDateProvider), DateTime(2026, 7, 23));
      expect(appContainer.read(activeViewProvider), CalendarViewMode.day);
    });

    testWidgets('on a whole day opens this day, even after a journey', (tester) async {
      final repository = await start(tester, prefs: {'onboardingDone': true});
      for (final (rule, days) in [('DAILY', 1), ('WEEKLY', 1), ('WEEKLY', 3)]) {
        await repository.upsertEvent(CalendarEvent(
            id: '$rule $days',
            calendarId: 'local:sport',
            title: rule,
            start: DateTime(2026, 7, 7),
            end: DateTime(2026, 7, 7 + days),
            allDay: true,
            rrule: 'FREQ=$rule'));
        // The widget was written where this day starts earlier, then later.
        for (final shift in [for (final hours in [-24, -9, 0, 13, 24]) Duration(hours: hours)]) {
          await open(tester, {
            'kind': 'event',
            'id': '$rule $days',
            'start': DateTime(2026, 7, 28).add(shift).millisecondsSinceEpoch,
            'end': DateTime(2026, 7, 28 + days).add(shift).millisecondsSinceEpoch,
            'day': '2026-07-28',
          });
          final details = tester.widget<EventDetailsScreen>(find.byType(EventDetailsScreen));
          expect((details.occurrence.start, details.occurrence.end),
              (DateTime(2026, 7, 28), DateTime(2026, 7, 28 + days)),
              reason: '$rule $days $shift');
        }
      }
    });

    testWidgets('on an event moved since then opens it', (tester) async {
      final repository = await start(tester, prefs: {'onboardingDone': true});
      await repository.upsertEvent(CalendarEvent(
          id: 'moved',
          calendarId: 'local:sport',
          title: 'Déplacé',
          start: DateTime(2026, 7, 30),
          end: DateTime(2026, 7, 31),
          allDay: true));
      for (final hour in [0, 10]) {
        await open(tester, {
          'kind': 'event',
          'id': 'moved',
          'start': DateTime(2026, 7, 28, hour).millisecondsSinceEpoch,
          'end': DateTime(2026, 7, 29, hour).millisecondsSinceEpoch,
          'day': '2026-07-28',
        });
        expect(find.byType(EventDetailsScreen), findsOneWidget);
        expect(find.textContaining('30 juillet'), findsWidgets);
      }
    });

    testWidgets('closes the menu', (tester) async {
      await start(tester, prefs: {'onboardingDone': true});
      tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
      await open(tester, {'kind': 'day', 'day': '2026-07-23'});
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(WeekView), findsOneWidget);
    });

    testWidgets('does not throw away an event being written', (tester) async {
      await start(tester, prefs: {'onboardingDone': true});
      await openScreen(tester, const EventEditorScreen());
      await tester.enterText(find.byType(TextField).first, 'Pas encore enregistré');
      await tester.pumpAndSettle();
      await open(tester, {'kind': 'day', 'day': '2026-07-23'});
      expect(find.text('Pas encore enregistré'), findsOneWidget);
    });
  });

  testWidgets('the settings offer to add the widget where the launcher can', (tester) async {
    final widget = _FakeWidget(tester, canPin: true);
    await start(tester, prefs: {'onboardingDone': true});
    await openScreen(tester, const SettingsScreen());
    await tap(tester, find.text('Ajouter le widget à l\'écran d\'accueil'));
    expect(widget.pins, 1);
  });

  testWidgets('the settings do not offer what only the user can do', (tester) async {
    _FakeWidget(tester);
    await start(tester, prefs: {'onboardingDone': true});
    await openScreen(tester, const SettingsScreen());
    expect(find.text('Ajouter le widget à l\'écran d\'accueil'), findsNothing);
  });
}
