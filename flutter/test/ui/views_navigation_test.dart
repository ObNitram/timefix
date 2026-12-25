import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/state/clock.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/home/mini_month.dart';
import 'package:timefix/ui/views/month/month_view.dart';
import 'package:timefix/ui/views/schedule/schedule_view.dart';
import 'package:timefix/ui/views/week/week_view.dart';
import 'package:timefix/ui/widgets/common.dart';

import '../helpers.dart';
import 'views_support.dart';

DateTime focused(ProviderContainer container) => container.read(focusedDateProvider);

Future<void> jump(WidgetTester tester, ProviderContainer container, DateTime date) async {
  container.read(jumpProvider.notifier).jumpTo(date);
  await tester.pumpAndSettle();
}

/// Swipes to the next page, or to the previous one with -1.
Future<void> swipe(WidgetTester tester, int pages) async {
  await tester.fling(find.byType(PageView).first, Offset(-300.0 * pages, 0), 1500);
  await tester.pumpAndSettle();
}

void main() {
  group('pages of the hourly grid', () {
    const grids = {
      CalendarViewMode.day: 1,
      CalendarViewMode.threeDays: 3,
      CalendarViewMode.week: 7,
    };
    for (final MapEntry(key: view, value: count) in grids.entries) {
      final first = count == 7 ? DateTime(2026, 11, 9) : testToday;

      testWidgets('${view.name}: a swipe shows the next and the previous days', (tester) async {
        final container = await openApp(tester, view: view);
        expect(gridOf(tester).days, [for (var i = 0; i < count; i++) addDays(first, i)]);
        await swipe(tester, 1);
        expect(gridOf(tester).days.first, addDays(first, count));
        expect(focused(container), addDays(first, count));
        await swipe(tester, -1);
        expect(focused(container), testToday, reason: 'back on the page of today');
        await swipe(tester, -1);
        expect(gridOf(tester).days.first, addDays(first, -count));
        expect(focused(container), addDays(first, -count));
      });

      testWidgets('${view.name}: a jump shows and keeps the date', (tester) async {
        final container = await openApp(tester, view: view);
        for (final days in [1, -1, count, -count, 2 * count - 1, -2 * count, 45, -400]) {
          final date = addDays(testToday, days);
          await jump(tester, container, date);
          expect(gridOf(tester).days, contains(date), reason: 'jump of $days days');
          expect(focused(container), date, reason: 'jump of $days days');
          await jump(tester, container, testToday);
          expect(focused(container), testToday);
        }
      });
    }

    testWidgets('grabbing the pager during a jump follows the finger again', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.week);
      container.read(jumpProvider.notifier).jumpTo(DateTime(2026, 11, 26));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final finger = await tester.startGesture(tester.getCenter(find.byType(WeekView)));
      await finger.moveBy(const Offset(40, 0));
      await finger.moveBy(const Offset(200, 0));
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      expect(gridOf(tester).days, contains(focused(container)));
      await swipe(tester, 1);
      expect(focused(container), gridOf(tester).days.first);
    });
  });

  testWidgets('month: jumps of one, two and many months keep the date', (tester) async {
    final container = await openApp(tester, view: CalendarViewMode.month);
    for (final date in [
      DateTime(2026, 12, 24),
      DateTime(2027, 1, 15),
      DateTime(2026, 9, 3),
      DateTime(2030, 2, 28),
    ]) {
      await jump(tester, container, date);
      expect(focused(container), date);
      expect(find.byKey(ValueKey(date)), findsOneWidget);
      await jump(tester, container, testToday);
      expect(focused(container), testToday);
    }
    await swipe(tester, 1);
    expect(focused(container), DateTime(2026, 12, 1));
    await swipe(tester, -1);
    expect(focused(container), testToday);
  });

  testWidgets('the mini calendar keeps the picked day in the week view', (tester) async {
    final container = await openApp(tester, view: CalendarViewMode.week);
    await tester.tap(find.byIcon(Icons.arrow_drop_down));
    await tester.pumpAndSettle();
    await tester.tap(
        find.descendant(of: find.byType(MiniMonthPicker), matching: find.text('19')));
    await tester.pumpAndSettle();
    expect(find.byType(MiniMonthPicker), findsNothing);
    expect(focused(container), DateTime(2026, 11, 19));
    expect(gridOf(tester).days.first, DateTime(2026, 11, 16));
  });

  testWidgets('the menu lists the five views in the order of Google Calendar', (tester) async {
    await openApp(tester);
    final views = {
      'Planning': (find.byType(ScheduleView), null),
      'Jour': (find.byType(WeekView), 1),
      '3 jours': (find.byType(WeekView), 3),
      'Semaine': (find.byType(WeekView), 7),
      'Mois': (find.byType(MonthView), null),
    };
    await tester.tap(find.byTooltip('Ouvrir le menu'));
    await tester.pumpAndSettle();
    final tops = [for (final name in views.keys) tester.getTopLeft(find.text(name)).dy];
    expect(tops, [...tops]..sort());
    await pressBack(tester);

    for (final MapEntry(key: name, value: (view, dayCount)) in views.entries) {
      await tester.tap(find.byTooltip('Ouvrir le menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(view, findsOneWidget);
      if (dayCount != null) expect(gridOf(tester).days, hasLength(dayCount));
    }
  });

  testWidgets('a tap on a day of the month opens it, "back" returns to the month', (tester) async {
    final container = await openApp(tester, view: CalendarViewMode.month);
    await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 12))));
    await tester.pumpAndSettle();
    expect(gridOf(tester).days, [DateTime(2026, 11, 12)]);
    expect(find.text('Revue de code'), findsOneWidget);
    expect(focused(container), DateTime(2026, 11, 12));
    // A glance at a day does not change the view of the next start.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('viewMode'), CalendarViewMode.month.name);

    await pressBack(tester);
    expect(find.byType(MonthView), findsOneWidget);
  });

  testWidgets('a tap on the date of a column opens that day', (tester) async {
    await openApp(tester, view: CalendarViewMode.week);
    await tester.tap(find.widgetWithText(DayNumber, '13'));
    await tester.pumpAndSettle();
    expect(gridOf(tester).days, [DateTime(2026, 11, 13)]);
  });

  testWidgets('"back" closes the menu, then the mini calendar, before the day', (tester) async {
    final container = await openApp(tester, view: CalendarViewMode.month);
    container.read(activeViewProvider.notifier).openDay(DateTime(2026, 11, 12));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_drop_down));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Ouvrir le menu'));
    await tester.pumpAndSettle();

    await pressBack(tester);
    expect(find.byType(Drawer), findsNothing);
    expect(find.byType(MiniMonthPicker), findsOneWidget);
    await pressBack(tester);
    expect(find.byType(MiniMonthPicker), findsNothing);
    expect(find.byType(WeekView), findsOneWidget);
    await pressBack(tester);
    expect(find.byType(MonthView), findsOneWidget);
  });

  group('when the day changes', () {
    /// The number drawn as today.
    int todayShown(WidgetTester tester) => tester
        .widgetList<DayNumber>(find.byType(DayNumber))
        .firstWhere((number) => number.isToday)
        .day;

    for (final view in [CalendarViewMode.schedule, CalendarViewMode.week, CalendarViewMode.month]) {
      testWidgets('${view.name}: today and the focused date move at midnight', (tester) async {
        final clock = TestClock(DateTime(2026, 11, 10, 23, 59, 30));
        final container = await openApp(tester, view: view, clock: clock);
        expect(todayShown(tester), 10);
        clock.now = DateTime(2026, 11, 11, 0, 0, 1);
        await tester.pump(const Duration(seconds: 32));
        await tester.pumpAndSettle();
        expect(todayShown(tester), 11);
        expect(focused(container), DateTime(2026, 11, 11));
      });
    }

    testWidgets('a phone taken out of the pocket the next day shows that day', (tester) async {
      final clock = TestClock(DateTime(2026, 11, 10, 18));
      final container = await openApp(tester, view: CalendarViewMode.day, clock: clock);
      leaveApp(tester);
      clock.now = DateTime(2026, 11, 11, 8);
      returnToApp(tester);
      await tester.pumpAndSettle();
      expect(container.read(todayProvider), DateTime(2026, 11, 11));
      expect(container.read(currentMinuteProvider), DateTime(2026, 11, 11, 8));
      expect(gridOf(tester).days, [DateTime(2026, 11, 11)]);
      expect(find.byTooltip('Aller à aujourd\'hui'), findsOneWidget);
    });

    testWidgets('a date the user is looking at stays', (tester) async {
      final clock = TestClock(DateTime(2026, 11, 10, 23, 59, 30));
      final container = await openApp(tester, view: CalendarViewMode.week, clock: clock);
      await jump(tester, container, DateTime(2026, 12, 3));
      clock.now = DateTime(2026, 11, 11, 0, 0, 1);
      await tester.pump(const Duration(seconds: 32));
      await tester.pumpAndSettle();
      expect(focused(container), DateTime(2026, 12, 3));
    });
  });

  group('the "+" button', () {
    Future<void> create(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Nouvel événement'));
      await tester.pumpAndSettle();
    }

    testWidgets('proposes the next full hour today', (tester) async {
      await openApp(tester);
      await create(tester);
      expect(find.text('Mar. 10 nov.'), findsNWidgets(2));
      expect(find.text('12:00'), findsOneWidget);
    });

    testWidgets('proposes midnight late in the evening, not a past hour', (tester) async {
      await openApp(tester, clock: TestClock(DateTime(2026, 11, 10, 23, 10)));
      await create(tester);
      expect(find.text('Mer. 11 nov.'), findsNWidgets(2));
      expect(find.text('00:00'), findsOneWidget);
    });

    testWidgets('proposes the morning of another day', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.month);
      await jump(tester, container, DateTime(2026, 11, 20));
      await create(tester);
      expect(find.text('Ven. 20 nov.'), findsNWidgets(2));
      expect(find.text('09:00'), findsOneWidget);
    });
  });
}
