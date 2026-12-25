import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/reminders/background_refresh.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/state/reminder_providers.dart';
import 'package:timefix/state/reminder_settings.dart';
import 'package:timefix/ui/reminders/reminder_permissions.dart';
import 'package:timefix/ui/settings/reminder_settings_screen.dart';

import '../helpers.dart';

/// Grants what is asked, like a user who taps "Allow".
class _DeniedPlatform extends FakeReminderPlatform {
  _DeniedPlatform(this.denied);

  final Set<ReminderPermission> denied;
  final requested = <ReminderPermission>[];

  @override
  Future<Map<ReminderPermission, PermissionState>> permissions() async => {
        for (final p in ReminderPermission.values)
          p: denied.contains(p) ? PermissionState.denied : PermissionState.granted,
      };

  @override
  Future<void> request(ReminderPermission permission, {bool openSettingsIfDenied = false}) async {
    requested.add(permission);
    denied.remove(permission);
  }
}

/// The system refuses the alerts.
class _BrokenPlatform extends FakeReminderPlatform {
  @override
  Future<void> scheduleAll(List<ReminderAlert> alerts, AlarmOptions options) => throw StateError('refused');
}

class _RecordingRefresh implements BackgroundRefresh {
  final states = <bool>[];

  @override
  Future<void> setEnabled(bool enabled) async => states.add(enabled);
}

void main() {
  final now = DateTime(2026, 11, 10, 12);

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
  });

  const blocked = "Vos rappels ne peuvent pas s'afficher : les notifications de TimeFix ne sont pas autorisées.";

  /// A calendar received from a server, with a reminder of this [type].
  Future<CalendarRepository> synced(ReminderType type) async {
    final repo = await seededRepository(today: now);
    await repo.upsertEvent(CalendarEvent(
        id: 'synced', calendarId: 'local:default', title: 'Vol', start: DateTime(2026, 11, 11, 9),
        end: DateTime(2026, 11, 11, 10), reminders: [Reminder(30, type)]));
    return repo;
  }

  Future<void> pumpHome(WidgetTester tester, CalendarRepository repo, ReminderPlatform platform) async {
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(await buildTestApp(repository: repo, now: now, reminders: platform));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  }

  testWidgets('reminders of a synced calendar ask for the permission they miss', (tester) async {
    final platform = _DeniedPlatform({ReminderPermission.notifications});
    await pumpHome(tester, await synced(ReminderType.push), platform);
    expect(find.text(blocked), findsOneWidget);

    await tester.tap(find.text('Autoriser'));
    await tester.pumpAndSettle();
    expect(platform.requested, [ReminderPermission.notifications]);
    expect(find.text(blocked), findsNothing);
  });

  testWidgets('"not now" hides the banner', (tester) async {
    await pumpHome(tester, await synced(ReminderType.push), _DeniedPlatform({ReminderPermission.notifications}));
    await tester.tap(find.text('Plus tard'));
    await tester.pumpAndSettle();
    expect(find.text(blocked), findsNothing);
  });

  testWidgets('no banner without reminders', (tester) async {
    await pumpHome(
        tester, await seededRepository(today: now), _DeniedPlatform({ReminderPermission.notifications}));
    expect(find.text(blocked), findsNothing);
  });

  test('the missing permission depends on the kinds of reminders', () {
    Map<ReminderPermission, PermissionState> without(Set<ReminderPermission> denied) => {
          for (final p in ReminderPermission.values)
            p: denied.contains(p) ? PermissionState.denied : PermissionState.granted,
        };
    const push = {ReminderType.push};
    const alarm = {ReminderType.push, ReminderType.alarm};
    final both = without({ReminderPermission.fullScreen, ReminderPermission.exactAlarms});
    expect(missingReminderPermission(alarm, both), ReminderPermission.fullScreen);
    expect(missingReminderPermission(push, both), ReminderPermission.exactAlarms);
    expect(missingReminderPermission(push, without({ReminderPermission.fullScreen})), isNull);
    expect(missingReminderPermission(const {}, without({ReminderPermission.notifications})), isNull);
    expect(missingReminderPermission(alarm, const {}), isNull, reason: 'unknown is not denied');
  });

  testWidgets('background refresh and lock screen details can be turned off', (tester) async {
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final refresh = _RecordingRefresh();
    final app = await buildTestApp(repository: await seededRepository(today: now), now: now) as ProviderScope;
    await tester.pumpWidget(ProviderScope(
      overrides: [...app.overrides, backgroundRefreshProvider.overrideWithValue(refresh)],
      child: app.child,
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvrir le menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paramètres'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rappels'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(ReminderSettingsScreen)));
    for (final title in ["Détails sur l'écran verrouillé", "Actualiser quand l'application est fermée"]) {
      await tester.scrollUntilVisible(find.text(title), 200,
          scrollable: find.descendant(of: find.byType(ReminderSettingsScreen), matching: find.byType(Scrollable)).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }
    final settings = container.read(reminderSettingsProvider);
    expect((settings.backgroundRefresh, settings.lockScreenDetails), (false, false));
    expect(refresh.states, [true, false]);
  });

  testWidgets('accounts are synchronised at the start even when reminders fail', (tester) async {
    final google = FakeGoogleGateway();
    google.calendars.add(gcal.CalendarListEntry()
      ..id = 'me'
      ..summary = 'Agenda du compte'
      ..accessRole = 'owner');
    final repo = await synced(ReminderType.push);
    await repo.upsertSource(CalendarSource(
        id: 'google', type: SourceType.google, name: google.email, accountEmail: google.email));
    await tester.pumpWidget(await buildTestApp(
        repository: repo, now: now, google: google, reminders: _BrokenPlatform(),
        prefs: {'onboardingDone': true}, syncOnStart: true));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isStateError);
    expect((await repo.getCalendars()).map((c) => c.name), contains('Agenda du compte'));
  });
}
