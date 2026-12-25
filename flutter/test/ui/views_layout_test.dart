import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/home/app_drawer.dart';
import 'package:timefix/ui/home/mini_month.dart';
import 'package:timefix/ui/views/month/month_view.dart';
import 'package:timefix/ui/views/week/all_day_area.dart';
import 'package:timefix/ui/views/week/time_grid.dart';
import 'package:timefix/ui/views/week/week_view.dart';
import 'package:timefix/ui/widgets/common.dart';

import '../helpers.dart';
import 'views_support.dart';

const landscape = Size(800, 360);

/// Lines and overflow of the texts drawn by [finder].
void expectWhole(WidgetTester tester, Finder finder) {
  final paragraphs = tester.renderObjectList<RenderParagraph>(
      find.descendant(of: finder, matching: find.byType(RichText)));
  expect(paragraphs, isNotEmpty);
  for (final paragraph in paragraphs) {
    final text = paragraph.text.toPlainText();
    final whole = TextPainter(
      text: paragraph.text,
      textDirection: TextDirection.ltr,
      textScaler: paragraph.textScaler,
    )..layout();
    expect(paragraph.size.width, greaterThanOrEqualTo(whole.width - 0.5), reason: '"$text" is cut');
    expect(paragraph.size.height, closeTo(whole.height, 0.5), reason: '"$text" is on two lines');
    whole.dispose();
  }
}

void main() {
  setUpAll(loadAppFonts);

  group('landscape phone', () {
    testWidgets('a month of six weeks shows its events and scrolls', (tester) async {
      final container = await openApp(tester,
          view: CalendarViewMode.month,
          size: landscape,
          repository: await repositoryWith([
            testEvent('Première', DateTime(2027, 8, 3, 9), DateTime(2027, 8, 3, 10)),
            testEvent('Dernière', DateTime(2027, 8, 31, 9), DateTime(2027, 8, 31, 10)),
          ]));
      container.read(jumpProvider.notifier).jumpTo(DateTime(2027, 8, 3));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Première')).bottom, lessThan(landscape.height));
      await tester.drag(find.byType(MonthView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Dernière')).bottom, lessThan(landscape.height));
      expect(container.read(focusedDateProvider), DateTime(2027, 8, 3));
    });

    for (final view in CalendarViewMode.values) {
      testWidgets('${view.name}: the mini calendar opens over the view', (tester) async {
        final container = await openApp(tester, view: view, size: landscape);
        await tester.tap(find.byIcon(Icons.arrow_drop_down));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final day =
            find.descendant(of: find.byType(MiniMonthPicker), matching: find.text('25'));
        expect(tester.getRect(day).bottom, lessThan(landscape.height));
        await tester.tap(day);
        await tester.pumpAndSettle();
        expect(container.read(focusedDateProvider), DateTime(2026, 11, 25));

        await tester.tap(find.byIcon(Icons.arrow_drop_down));
        await tester.pumpAndSettle();
        // A tap beside it closes it, and nothing else.
        await tester.tapAt(const Offset(600, 200));
        await tester.pumpAndSettle();
        expect(find.byType(MiniMonthPicker), findsNothing);
        expect(container.read(activeViewProvider), view);
      });
    }

    testWidgets('the views stay beside a navigation bar on the side', (tester) async {
      for (final view in CalendarViewMode.values) {
        await openApp(tester,
            view: view, size: landscape, insets: const EdgeInsets.only(left: 30, right: 48));
        final content = switch (view) {
          CalendarViewMode.schedule => find.byType(CustomScrollView),
          CalendarViewMode.month => find.byType(MonthView),
          _ => find.byType(WeekView),
        };
        expect(tester.getRect(content).left, 30);
        expect(tester.getRect(content).right, landscape.width - 48);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('navigation bar of the phone', () {
    for (final bar in [0.0, 24.0, 48.0]) {
      testWidgets('of $bar: the last week and the last hour can be seen', (tester) async {
        final insets = EdgeInsets.only(top: 24, bottom: bar);
        await openApp(tester, view: CalendarViewMode.month, insets: insets);
        final last = tester.getRect(find.byKey(ValueKey(DateTime(2026, 12, 6))));
        expect(last.bottom, lessThanOrEqualTo(phoneSize.height - bar + 0.01));
        await tester.pumpWidget(const SizedBox());

        await openApp(tester, view: CalendarViewMode.day, insets: insets);
        await tester.drag(find.byType(TimeGrid), const Offset(0, -2000));
        await tester.pumpAndSettle();
        final midnight = pointAt(tester, testToday).dy + 24 * gridOf(tester).hourHeight;
        expect(midnight, lessThanOrEqualTo(phoneSize.height - bar));
        expect(midnight,
            lessThanOrEqualTo(tester.getRect(find.byType(FloatingActionButton)).top));
      });
    }
  });

  group('large fonts', () {
    for (final scale in [1.0, 1.6, 2.0]) {
      for (final view in CalendarViewMode.values) {
        testWidgets('${view.name} at $scale: dates and hours are complete', (tester) async {
          await openApp(tester, view: view, textScale: scale);
          expect(tester.takeException(), isNull);
          expectWhole(tester, find.byType(DayNumber));
          if (find.byType(TimeGrid).evaluate().isNotEmpty) {
            for (final hour in ['09:00', '12:00', '20:00']) {
              expectWhole(tester, find.widgetWithText(Positioned, hour));
              expect(tester.getRect(find.text(hour)).left, greaterThanOrEqualTo(0));
            }
          }
          await tester.tap(find.byIcon(Icons.arrow_drop_down));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expectWhole(
              tester, find.descendant(of: find.byType(MiniMonthPicker), matching: find.text('28')));
        });
      }
    }

    testWidgets('the hours of the American format too', (tester) async {
      await openApp(tester,
          view: CalendarViewMode.day, textScale: 2, locale: const Locale('en', 'US'));
      final noon = find.textContaining(RegExp(r'^12\sPM$'));
      expectWhole(tester, find.ancestor(of: noon, matching: find.byType(Positioned)).first);
      expect(tester.getRect(noon).left, greaterThanOrEqualTo(0));
    });
  });

  testWidgets('many all-day events: collapsed, then scrolling', (tester) async {
    await openApp(tester,
        view: CalendarViewMode.week,
        repository: await repositoryWith([
          for (var i = 0; i < 40; i++)
            testEvent('Jour $i', testToday, addDays(testToday, 1), allDay: true),
        ]));
    expect(find.text('+38'), findsOneWidget);
    final collapsed = tester.getSize(find.byType(AllDayArea)).height;
    await tester.tap(find.byTooltip('Afficher tous les événements de la journée'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final expanded = tester.getSize(find.byType(AllDayArea)).height;
    expect(expanded, greaterThan(collapsed));
    expect(expanded, lessThan(phoneSize.height / 2));
    await tester.dragUntilVisible(
        find.text('Jour 39').hitTestable(), find.byType(AllDayArea), const Offset(0, -60));
    await tester.tap(find.byTooltip('Afficher moins d\'événements de la journée'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(AllDayArea)).height, collapsed);
  });

  group('window sizes', () {
    testWidgets('600: as on a phone', (tester) async {
      await openApp(tester, view: CalendarViewMode.week, size: const Size(600, 900));
      expect(find.byType(MiniMonthPicker), findsNothing);
      expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    });

    for (final width in [840.0, 1280.0]) {
      testWidgets('$width: the calendars are beside the view', (tester) async {
        final container =
            await openApp(tester, view: CalendarViewMode.week, size: Size(width, 800));
        expect(tester.takeException(), isNull);
        expect(find.byType(AppDrawer), findsNothing);
        expect(find.text('Sport'), findsOneWidget);
        expect(tester.getRect(find.byType(WeekView)).left, greaterThanOrEqualTo(300));

        // The month calendar of the pane drives the view, and follows it.
        final picker = find.byType(MiniMonthPicker);
        await tester.tap(find.descendant(of: picker, matching: find.text('25')));
        await tester.pumpAndSettle();
        expect(gridOf(tester).days, contains(DateTime(2026, 11, 25)));
        container.read(jumpProvider.notifier).jumpTo(DateTime(2027, 3, 4));
        await tester.pumpAndSettle();
        expect(find.descendant(of: picker, matching: find.text('Mars 2027')), findsOneWidget);

        // The views are in the app bar.
        await tester.tap(find.text('Mois'));
        await tester.pumpAndSettle();
        expect(find.byType(MonthView), findsOneWidget);

        // The menu button hides the pane.
        await tester.tap(find.byTooltip('Ouvrir le menu'));
        await tester.pumpAndSettle();
        expect(find.byType(MiniMonthPicker), findsNothing);
        expect(tester.getRect(find.byType(MonthView)).left, 0);
        expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
      });
    }

    testWidgets('840 in English with a large font fits', (tester) async {
      await openApp(tester,
          size: const Size(840, 800), textScale: 2, locale: const Locale('en', 'US'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('unfolding the phone keeps the hour on screen', (tester) async {
      await openApp(tester, view: CalendarViewMode.week, size: const Size(420, 900));
      await tester.drag(find.byType(TimeGrid), const Offset(0, 300));
      await tester.pumpAndSettle();
      double topHour() {
        final viewport = tester.getRect(find
            .ancestor(of: find.byType(TimeGrid), matching: find.byType(SingleChildScrollView))
            .first);
        return (viewport.top - pointAt(tester, testToday).dy) / gridOf(tester).hourHeight;
      }

      final before = topHour();
      tester.view.physicalSize = const Size(880, 900);
      await tester.pumpAndSettle();
      expect(find.byType(MiniMonthPicker), findsOneWidget);
      expect(topHour(), closeTo(before, 0.1));
    });

    testWidgets('the lines of the schedule stay short', (tester) async {
      await openApp(tester, size: const Size(1280, 800));
      expect(tester.getSize(find.byType(EventCard).first).width, lessThanOrEqualTo(720));
      // The weeks are named above their events.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('16 – 22 nov.')).left,
          closeTo(tester.getRect(find.byType(EventCard).last).left, 8));
    });
  });
}
