import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/caldav/pending_changes.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/theme.dart';
import 'package:timefix/ui/views/week/all_day_area.dart';
import 'package:timefix/ui/widgets/event_look.dart';

import 'views_support.dart';

/// Style really used for a text, with its inherited parts.
TextStyle styleOf(WidgetTester tester, String text) => tester
    .widget<RichText>(find.descendant(of: find.text(text), matching: find.byType(RichText)).first)
    .text
    .style!;

/// Background an event is drawn on, whatever the view.
Color backgroundOf(WidgetTester tester, String title) {
  final text = find.text(title).first;
  final decoration = find.ancestor(
      of: text,
      matching: find.byWidgetPredicate((w) => w is DecoratedBox && w.decoration is ShapeDecoration));
  if (decoration.evaluate().isNotEmpty) {
    return (tester.widget<DecoratedBox>(decoration.first).decoration as ShapeDecoration).color!;
  }
  return tester
      .widget<Material>(find.ancestor(of: text, matching: find.byType(Material)).first)
      .color!;
}

/// What Android answers for a wallpaper: 5 palettes (3 accents, 2 neutrals) of
/// 13 tones, from black to white.
Int32List _paletteOf(Color accent) => Int32List.fromList([
      for (final base in [accent, accent, accent, Colors.grey, Colors.grey])
        for (final tone in [0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 99, 100])
          (tone < 50
                  ? Color.lerp(Colors.black, base, tone / 50)!
                  : Color.lerp(base, Colors.white, (tone - 50) / 50)!)
              .toARGB32(),
    ]);

void main() {
  test('texts are readable on every event color', () {
    for (final color in [
      for (final p in calendarPalette) p.color,
      const Color(0xFF63DA38),
      const Color(0xFFC0C0C0),
      const Color(0xFFFFFF00),
      Colors.black,
      Colors.white,
      for (var gray = 0; gray < 256; gray += 5) Color.fromARGB(255, gray, gray, gray),
    ]) {
      expect(contrastRatio(onColor(color), color), greaterThanOrEqualTo(4.5), reason: '$color');
    }
    expect(contrastRatio(Colors.black, Colors.white), closeTo(21, 0.01));
    expect(contrastRatio(Colors.white, Colors.black), closeTo(21, 0.01));
  });

  test('the themes keep enough contrast', () {
    for (final brightness in Brightness.values) {
      final scheme = buildTheme(brightness).colorScheme;
      for (final background in [scheme.surface, scheme.gridCell, scheme.gridCellMuted]) {
        expect(contrastRatio(scheme.onSurface, background), greaterThanOrEqualTo(4.5));
        expect(contrastRatio(scheme.mutedText, background), greaterThanOrEqualTo(4.5));
      }
      expect(contrastRatio(scheme.fadedText, scheme.gridCellMuted), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(scheme.primary, scheme.gridCell), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(scheme.onPrimary, scheme.primary), greaterThanOrEqualTo(4.5));
      expect(contrastRatio(scheme.primary, scheme.surface), greaterThanOrEqualTo(4.5));
    }
  });

  group('past, declined and waiting events', () {
    const color = Color(0xFFD50000);
    for (final view in CalendarViewMode.values) {
      testWidgets('look the same in the ${view.name} view', (tester) async {
        CalendarEvent event(String id, int hour, [AttendeeStatus? answer]) => testEvent(
            id, DateTime(2026, 11, 10, hour), DateTime(2026, 11, 10, hour + 1),
            answer: answer, color: color);
        await openApp(tester,
            view: view,
            // Room for all of them in a day of the month.
            size: const Size(840, 1200),
            clock: TestClock(DateTime(2026, 11, 10, 14, 30)),
            repository: await repositoryWith([
              event('Fini', 13),
              event('En cours', 14),
              event('Refusé', 16, AttendeeStatus.declined),
              event('En attente', 18),
            ]),
            overrides: [
              pendingChangesProvider.overrideWith(
                  (ref) async => const PendingChanges(waiting: 1, eventIds: {'En attente'})),
            ]);
        final surface = Theme.of(tester.element(find.byType(Scaffold).first)).colorScheme.surface;
        expect(backgroundOf(tester, 'En cours'), color);
        expect(backgroundOf(tester, 'Fini'), isNot(color));
        expect(contrastRatio(backgroundOf(tester, 'Fini'), surface),
            lessThan(contrastRatio(color, surface)));
        expect(backgroundOf(tester, 'Refusé'), surface);
        expect(styleOf(tester, 'Refusé').decoration, TextDecoration.lineThrough);
        for (final title in ['Fini', 'En cours', 'Refusé', 'En attente']) {
          expect(contrastRatio(styleOf(tester, title).color!, backgroundOf(tester, title)),
              greaterThanOrEqualTo(4.5));
        }
        expect(find.byType(NotSyncedMark), findsOneWidget);
      });
    }
  });

  testWidgets('an event of several days says which one', (tester) async {
    await openApp(tester,
        repository: await repositoryWith([
          testEvent('Salon', testToday, addDays(testToday, 3), allDay: true),
        ]));
    for (var i = 1; i <= 3; i++) {
      expect(find.text('Salon (jour $i/3)'), findsOneWidget);
    }
  });

  testWidgets('an event of more than a day is in the all-day area', (tester) async {
    await openApp(tester,
        view: CalendarViewMode.week,
        repository: await repositoryWith([
          testEvent('Voyage', DateTime(2026, 11, 10, 8), DateTime(2026, 11, 12, 20)),
        ]));
    expect(find.descendant(of: find.byType(AllDayArea), matching: find.text('Voyage')),
        findsOneWidget);
  });

  group('colors of the wallpaper', () {
    const channel = MethodChannel('io.material.plugins/dynamic_color');
    void answer(Object? palette) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          channel, (call) async => call.method == 'getCorePalette' ? palette : null);
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
    }

    ColorScheme schemeOf(WidgetTester tester) =>
        Theme.of(tester.element(find.byType(Scaffold).first)).colorScheme;

    testWidgets('are used, in light and dark', (tester) async {
      answer(_paletteOf(const Color(0xFF2E8B40)));
      final usual = buildTheme(Brightness.light).colorScheme;
      final container = await openApp(tester);
      expect(schemeOf(tester).primary, isNot(usual.primary));
      expect(schemeOf(tester).primary.g, greaterThan(schemeOf(tester).primary.r));
      expect(contrastRatio(schemeOf(tester).onPrimary, schemeOf(tester).primary),
          greaterThanOrEqualTo(4.5));
      final fab = tester.widget<Material>(find
          .descendant(of: find.byType(FloatingActionButton), matching: find.byType(Material))
          .first);
      expect(fab.color, schemeOf(tester).primaryContainer);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(schemeOf(tester).brightness, Brightness.dark);
      expect(schemeOf(tester).primary.g, greaterThan(schemeOf(tester).primary.r));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;

      container.read(settingsProvider.notifier).setDynamicColor(false);
      await tester.pumpAndSettle();
      expect(schemeOf(tester).primary, usual.primary);
    });

    testWidgets('fall back to the colors of the app', (tester) async {
      answer(null);
      await openApp(tester);
      expect(schemeOf(tester).primary, buildTheme(Brightness.light).colorScheme.primary);
    });
  });
}
