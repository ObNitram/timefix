// Renders the main screens to PNG files (in build/screenshots/), with the
// real Roboto and Material Icons fonts. Skipped by default; run with:
//   flutter test test/screenshot_test.dart --update-goldens --dart-define=SCREENSHOTS=true
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/data/caldav/pending_changes.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';

import 'helpers.dart';

const _enabled = bool.fromEnvironment('SCREENSHOTS');

/// The usual test data, with a few events that are drawn differently.
Future<CalendarRepository> _busyRepository() async {
  final repo = await seededRepository(today: DateTime(2026, 11, 10));
  CalendarEvent event(String id, String title, DateTime start, DateTime end,
          {bool allDay = false, AttendeeStatus? answer, PaletteColor? color}) =>
      CalendarEvent(
        id: id,
        calendarId: 'local:default',
        title: title,
        start: start,
        end: end,
        allDay: allDay,
        selfResponse: answer,
        color: color?.color,
      );
  for (final e in [
    event('s1', 'Point produit', DateTime(2026, 11, 10, 9, 30), DateTime(2026, 11, 10, 10, 30),
        color: calendarPalette[9]),
    event('s2', 'Afterwork', DateTime(2026, 11, 10, 18), DateTime(2026, 11, 10, 20),
        answer: AttendeeStatus.declined, color: calendarPalette[0]),
    event('s3', 'Train pour Lyon', DateTime(2026, 11, 11, 15), DateTime(2026, 11, 11, 17, 15),
        color: calendarPalette[2]),
    event('s4', 'Conférence Flutter', DateTime(2026, 11, 10), DateTime(2026, 11, 12),
        allDay: true, color: calendarPalette[7]),
    event('s5', 'Dentiste', DateTime(2026, 11, 9, 14), DateTime(2026, 11, 9, 14, 30),
        color: calendarPalette[3]),
  ]) {
    await repo.upsertEvent(e);
  }
  return repo;
}

void main() {
  setUpAll(() async {
    if (_enabled) await loadAppFonts();
  });

  const phone = Size(411, 891);

  Future<void> shoot(
    WidgetTester tester,
    String name, {
    CalendarViewMode view = CalendarViewMode.schedule,
    Brightness brightness = Brightness.light,
    Size size = phone,
    double textScale = 1,
    Future<void> Function()? before,
  }) async {
    tester.platformDispatcher.localesTestValue = const [Locale('fr', 'FR')];
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    // Status bar and gesture navigation bar.
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 48);
    addTearDown(tester.view.reset);
    // Tests replace shadows by black outlines.
    debugDisableShadows = false;
    try {
      await tester.pumpWidget(await buildTestApp(
        repository: await _busyRepository(),
        now: DateTime(2026, 11, 10, 11, 20),
        prefs: {'viewMode': view.name},
        overrides: [
          pendingChangesProvider.overrideWith(
              (ref) async => const PendingChanges(waiting: 1, eventIds: {'2'})),
        ],
      ));
      await tester.pumpAndSettle();
      if (before != null) await before();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../build/screenshots/$name.png'),
      );
    } finally {
      debugDisableShadows = true;
    }
  }

  for (final view in CalendarViewMode.values) {
    for (final brightness in Brightness.values) {
      final name = '${view.name}_${brightness.name}';
      testWidgets(name, (t) => shoot(t, name, view: view, brightness: brightness), skip: !_enabled);
    }
    testWidgets('${view.name}_landscape',
        (t) => shoot(t, '${view.name}_landscape', view: view, size: const Size(800, 360)),
        skip: !_enabled);
    testWidgets('${view.name}_tablet',
        (t) => shoot(t, '${view.name}_tablet', view: view, size: const Size(1280, 800)),
        skip: !_enabled);
    testWidgets('${view.name}_large_font',
        (t) => shoot(t, '${view.name}_large_font', view: view, textScale: 2),
        skip: !_enabled);
  }
  testWidgets('month_banner', (t) async {
    await shoot(t, 'month_banner', before: () async {
      await t.drag(find.byType(CustomScrollView), const Offset(0, -1500));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('new_event_block', (t) async {
    await shoot(t, 'new_event_block', view: CalendarViewMode.threeDays, before: () async {
      await t.tapAt(const Offset(230, 600));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('drag_event', (t) async {
    TestGesture? finger;
    await shoot(t, 'drag_event', view: CalendarViewMode.week, before: () async {
      finger = await t.startGesture(t.getCenter(find.text('Déjeuner avec Paul')));
      await t.pump(const Duration(milliseconds: 700));
      await finger!.moveBy(const Offset(100, 100));
      await t.pump();
    });
    await finger?.up();
    await t.pumpAndSettle();
  }, skip: !_enabled);
  testWidgets('mini_calendar_landscape', (t) async {
    await shoot(t, 'mini_calendar_landscape', view: CalendarViewMode.month, size: const Size(800, 360),
        before: () async {
      await t.tap(find.byIcon(Icons.arrow_drop_down));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('drawer', (t) async {
    await shoot(t, 'drawer', before: () async {
      await t.tap(find.byTooltip('Ouvrir le menu'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('mini_calendar', (t) async {
    await shoot(t, 'mini_calendar', view: CalendarViewMode.week, before: () async {
      await t.tap(find.byIcon(Icons.arrow_drop_down));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('details', (t) async {
    await shoot(t, 'details', before: () async {
      await t.tap(find.text('Réunion d\'équipe'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('editor', (t) async {
    await shoot(t, 'editor', before: () async {
      await t.tap(find.text('Course à pied').first);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Modifier'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('add_calendar', (t) async {
    await shoot(t, 'add_calendar', before: () async {
      await t.tap(find.byTooltip('Ouvrir le menu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ajouter un calendrier'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('editor_reminders', (t) async {
    await shoot(t, 'editor_reminders', before: () async {
      await t.tap(find.byTooltip('Nouvel événement'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Vol pour Lyon');
      await t.ensureVisible(find.text('Ajouter un rappel'));
      await t.tap(find.text('Ajouter un rappel'));
      await t.pumpAndSettle();
      await t.tap(find.text('Alarme'));
      await t.pumpAndSettle();
      await t.tap(find.text('1 heure avant'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Ajouter un rappel'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('reminder_picker', (t) async {
    await shoot(t, 'reminder_picker', before: () async {
      await t.tap(find.byTooltip('Nouvel événement'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Ajouter un rappel'));
      await t.tap(find.text('Ajouter un rappel'));
      await t.pumpAndSettle();
      await t.tap(find.text('Alarme'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('reminder_settings', (t) async {
    await shoot(t, 'reminder_settings', before: () async {
      await t.tap(find.byTooltip('Ouvrir le menu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Paramètres'));
      await t.pumpAndSettle();
      await t.tap(find.text('Rappels'));
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
  testWidgets('caldav_account', (t) async {
    await shoot(t, 'caldav_account', before: () async {
      await t.tap(find.byTooltip('Ouvrir le menu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ajouter un calendrier'));
      await t.pumpAndSettle();
      await t.tap(find.text('Serveur TimeFix ou CalDAV'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField).at(0), 'https://cal.exemple.fr');
      await t.enterText(find.byType(TextFormField).at(1), 'marie');
      await t.pumpAndSettle();
    });
  }, skip: !_enabled);
}
