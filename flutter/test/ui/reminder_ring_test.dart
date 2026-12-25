import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/time_zone.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminder_settings.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/home/home_screen.dart';
import 'package:timefix/ui/reminders/alarm_ring_screen.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import '../helpers.dart';

/// Records whether the calendar was visible when the app was uncovered.
class _UncoverPlatform extends FakeReminderPlatform {
  bool? calendarVisible;

  @override
  Future<void> enterRing() {
    calendarVisible ??= find.byType(HomeScreen).evaluate().isNotEmpty;
    return super.enterRing();
  }
}

void main() {
  final now = DateTime(2026, 11, 10, 12);

  /// Time zone reported by the phone.
  late String zone;

  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
    zone = 'Europe/Paris';
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_timezone'), (_) async => zone);
    tzdata.initializeTimeZones();
    addTearDown(tzdata.initializeTimeZones);
  });

  void screen(WidgetTester tester, Size size, {double text = 1}) {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  ReminderAlert alert(int id, String title,
          {ReminderType type = ReminderType.alarm, DateTime? at, String eventId = 'test', String? location}) =>
      ReminderAlert(id: id, type: type, fireAt: at ?? now, title: title, body: '', location: location,
          eventId: eventId, start: now, end: now.add(const Duration(hours: 1)));

  /// The app at noon; the ringing screen animates, so that `pumpAndSettle`
  /// cannot be used while it is open.
  Future<void> start(WidgetTester tester, FakeReminderPlatform platform,
      {CalendarRepository? repository, Map<String, Object> prefs = const {}}) async {
    await tester.pumpWidget(await buildTestApp(
        repository: repository ?? await seededRepository(today: now), now: now, reminders: platform, prefs: prefs));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> respond(WidgetTester tester, FakeReminderPlatform platform, ReminderAlert a,
      [ReminderAction action = ReminderAction.open]) async {
    platform.respond(ReminderResponse(a, action));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> tapAndPump(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Finder rings() => find.byType(AlarmRingScreen, skipOffstage: false);

  group('the buttons stay on screen', () {
    const longTitle = 'Rendez-vous médical avec le cardiologue du centre hospitalier universitaire, apporter la '
        'carte vitale, les résultats de la prise de sang, les ordonnances et la lettre du médecin (3e étage, bâtiment B)';
    const address = '12 rue de la République, bâtiment B, troisième étage, 69001 Lyon, France';
    for (final (name, size, text) in [
      ('landscape', const Size(800, 360), 1.0),
      ('small landscape', const Size(640, 320), 1.0),
      ('landscape, large text', const Size(800, 360), 2.0),
      ('portrait', const Size(360, 740), 1.0),
      ('portrait, large text', const Size(360, 740), 2.0),
      ('small phone, largest text', const Size(320, 568), 3.0),
    ]) {
      testWidgets(name, (tester) async {
        screen(tester, size, text: text);
        final platform = FakeReminderPlatform()..displayed = {55};
        await start(tester, platform);
        // The calendar behind may not fit such a screen: not the point here.
        while (tester.takeException() != null) {}
        await respond(tester, platform, alert(55, longTitle, location: address));
        expect(tester.takeException(), isNull);
        final bounds = Offset.zero & size;
        for (final label in ['Arrêter', 'Répéter (10 min)']) {
          final rect = tester.getRect(find.text(label));
          expect(bounds.contains(rect.topLeft) && bounds.contains(rect.bottomRight), isTrue, reason: '$label $rect');
        }
        await tapAndPump(tester, 'Arrêter');
        expect(platform.stopped, [55]);
        expect(rings(), findsNothing);
        while (tester.takeException() != null) {}
      });
    }
  });

  testWidgets('the calendar is hidden before the app is uncovered', (tester) async {
    final platform = _UncoverPlatform()..displayed = {8};
    await start(tester, platform);
    expect(find.byType(HomeScreen), findsOneWidget);
    await respond(tester, platform, alert(8, 'Vol'));
    expect(platform.enteredRing, 1);
    expect(platform.calendarVisible, isFalse);
    await tapAndPump(tester, 'Arrêter');
  });

  testWidgets('a locked phone does not show the calendar when its alarm stops', (tester) async {
    final platform = _TwicePlatform()
      ..displayed = {61}
      ..deviceLocked = true
      ..launchResponse = ReminderResponse(alert(61, 'Médicament'), ReminderAction.open);
    await start(tester, platform);
    final seen = <bool>[];
    await tester.tap(find.text('Arrêter'));
    // Android needs an instant to put the app behind the lock screen.
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      seen.add(find.byType(HomeScreen).hitTestable().evaluate().isNotEmpty);
    }
    expect(rings(), findsNothing);
    expect(platform.leftRingBackground, [true]);
    expect(seen, everyElement(isFalse));

    leaveApp(tester);
    returnToApp(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(HomeScreen).hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  for (final locked in [true, false]) {
    testWidgets('the event of an alarm opens on a phone that is ${locked ? 'locked' : 'in use'}', (tester) async {
      final platform = FakeReminderPlatform()
        ..displayed = {61}
        ..deviceLocked = locked
        ..launchResponse = ReminderResponse(alert(61, 'Réunion', eventId: '1'), ReminderAction.open);
      await start(tester, platform);
      await tapAndPump(tester, "Ouvrir l'événement");
      expect(platform.leftRingBackground, [false]);
      final details = find.byType(EventDetailsScreen).hitTestable();
      expect(details, locked ? findsNothing : findsOneWidget);
      if (locked) {
        // Once the phone is unlocked.
        leaveApp(tester);
        platform.deviceLocked = false;
        returnToApp(tester);
        await tester.pump(const Duration(seconds: 1));
        expect(details, findsOneWidget);
      }
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('an iPhone, which cannot go back by itself, shows the app at once', (tester) async {
    final platform = FakeReminderPlatform()
      ..displayed = {61}
      ..launchResponse = ReminderResponse(alert(61, 'Médicament'), ReminderAction.open);
    await start(tester, platform);
    await tapAndPump(tester, 'Arrêter');
    expect(find.byType(HomeScreen).hitTestable(), findsOneWidget);
  });

  testWidgets('two alarms at the same time both get a screen', (tester) async {
    final platform = FakeReminderPlatform();
    final repo = await seededRepository(today: now);
    for (final id in ['Premier', 'Second']) {
      final start = now.add(const Duration(seconds: 30));
      await repo.upsertEvent(CalendarEvent(id: id, calendarId: 'local:default', title: id, start: start,
          end: start.add(const Duration(hours: 1)), reminders: const [Reminder(0, ReminderType.alarm)]));
    }
    await start(tester, platform, repository: repo);
    final both = platform.scheduled.values.where((a) => a.type == ReminderType.alarm).toList();
    expect(both, hasLength(2));
    platform.ringing.addAll(both);
    platform.displayed = {for (final a in both) a.id};
    for (var i = 0; i < 31; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(rings(), findsNWidgets(2));

    await tapAndPump(tester, 'Arrêter');
    expect(rings(), findsOneWidget, reason: 'the other alarm still rings');
    expect(platform.leftRing, 0);
    await tapAndPump(tester, 'Arrêter');
    expect(rings(), findsNothing);
    expect(platform.stopped.toSet(), {for (final a in both) a.id});
    expect(platform.leftRing, 1);
  });

  testWidgets('alarms ringing without a screen get one, then the phone goes back to its lock screen',
      (tester) async {
    // Two alarms on a locked phone: the system launches the app with one.
    final platform = FakeReminderPlatform()
      ..displayed = {61, 62}
      ..launchResponse = ReminderResponse(alert(62, 'Second'), ReminderAction.open);
    platform.ringing.addAll([alert(61, 'Premier'), alert(62, 'Second')]);
    await start(tester, platform);
    expect(rings(), findsNWidgets(2));
    // A third one starts behind the last screen.
    await tapAndPump(tester, 'Arrêter');
    platform.ringing.add(alert(63, 'Troisième'));
    await tapAndPump(tester, 'Arrêter');
    expect(find.text('Troisième'), findsOneWidget);
    expect(platform.leftRing, 0, reason: 'still needed over the lock screen');
    await tapAndPump(tester, 'Arrêter');
    expect(platform.stopped.toSet(), {61, 62, 63});
    expect(platform.leftRingBackground, [true]);
  });

  testWidgets('an alarm that cannot be stopped does not reopen its screen for ever', (tester) async {
    final platform = _StuckPlatform();
    await start(tester, platform);
    await respond(tester, platform, alert(64, 'Coincée'));
    await tapAndPump(tester, 'Arrêter');
    expect(rings(), findsNothing);
    expect(platform.leftRing, 1);
  });

  testWidgets('opened from its icon, the app shows the alarm that rings', (tester) async {
    final platform = FakeReminderPlatform()..displayed = {61};
    await start(tester, platform);
    leaveApp(tester);
    platform.ringing.add(alert(61, 'Médicament'));
    returnToApp(tester);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Médicament'), findsOneWidget);
    await tapAndPump(tester, 'Arrêter');
    expect(platform.leftRingBackground, [false]);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a full-screen reminder nobody saw stays in the notifications', (tester) async {
    final platform = FakeReminderPlatform()..displayed = {7};
    await start(tester, platform);
    await respond(tester, platform, alert(7, 'Dentiste', type: ReminderType.fullScreen));
    expect(rings(), findsOneWidget);
    await tester.pump(const Duration(minutes: 5, seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(rings(), findsNothing);
    expect(platform.stopped, isEmpty);
    expect(platform.expired, isEmpty);
  });

  testWidgets('an alarm of this morning does not ring again', (tester) async {
    final fired = now.subtract(const Duration(hours: 5));
    // Known (it fired), but nothing rings any more.
    final platform = FakeReminderPlatform()
      ..displayed = {}
      ..launchResponse =
          ReminderResponse(alert(4242, 'Réunion', at: fired, eventId: '1'), ReminderAction.open);
    await start(tester, platform, prefs: {'deliveredReminders': '{"4242": ${fired.millisecondsSinceEpoch}}'});
    await tester.pump(const Duration(seconds: 1));
    expect(rings(), findsNothing);
    expect(find.byType(EventDetailsScreen), findsOneWidget);
    expect(platform.leftRing, 0);
  });

  testWidgets('a response delivered twice is handled once', (tester) async {
    final platform = FakeReminderPlatform()..displayed = {70};
    await start(tester, platform);
    final a = alert(70, 'Réunion', type: ReminderType.push, eventId: '1');
    platform.respond(ReminderResponse(a, ReminderAction.open));
    await respond(tester, platform, a);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(EventDetailsScreen, skipOffstage: false), findsOneWidget);
    expect(platform.stopped, [70]);
  });

  testWidgets('details stay hidden while the phone is locked, if asked', (tester) async {
    final platform = FakeReminderPlatform()
      ..displayed = {9}
      ..deviceLocked = true;
    await start(tester, platform, prefs: {'reminderSettings': '{"lockScreenDetails": false}'});
    await respond(tester, platform, alert(9, 'Oncologue', location: 'Hôpital'));
    expect(find.text('Rappel'), findsOneWidget);
    expect(find.text('Oncologue'), findsNothing);
    expect(find.text('Hôpital'), findsNothing);
    platform.deviceLocked = false; // unlocked to see more
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Oncologue'), findsOneWidget);
    expect(find.text('Hôpital'), findsOneWidget);
    await tapAndPump(tester, 'Arrêter');
  });

  testWidgets('the time zone of the phone is read again on return to the app', (tester) async {
    await start(tester, FakeReminderPlatform());
    zone = 'Asia/Tokyo';
    leaveApp(tester);
    returnToApp(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(deviceLocation.name, 'Asia/Tokyo');
  });

  test('settings saved before a new option keep their default', () {
    final s = ReminderSettings.fromJson('{"snoozeMinutes": 5}');
    expect((s.snoozeMinutes, s.lockScreenDetails, s.backgroundRefresh), (5, true, true));
  });
}

/// Reports the alarm that launched the app twice, as Android does for a
/// full-screen notification: first as if the app had been open.
class _TwicePlatform extends FakeReminderPlatform {
  @override
  Future<void> initialize({
    required ReminderTexts texts,
    required void Function(ReminderResponse response) onResponse,
  }) async {
    await super.initialize(texts: texts, onResponse: onResponse);
    if (launchResponse case final response?) respond(response);
  }
}

/// Keeps reporting the alarm 64, whatever the user does.
class _StuckPlatform extends FakeReminderPlatform {
  @override
  Future<List<ReminderAlert>> ringingAlerts() async => [
        ReminderAlert(id: 64, type: ReminderType.alarm, fireAt: DateTime(2026, 11, 10, 12), title: 'Coincée',
            body: '', eventId: 'test', start: DateTime(2026), end: DateTime(2026)),
      ];

  @override
  Future<bool?> isRinging(int id) async => id == 64;
}
