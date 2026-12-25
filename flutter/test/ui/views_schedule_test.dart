import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/views/week/week_view.dart';
import 'package:timefix/ui/widgets/common.dart';

import '../helpers.dart';
import 'views_support.dart';

/// Answers after a few frames, as SQLite does on a phone.
class SlowRepository extends InMemoryCalendarRepository {
  /// Ranges read since the start.
  final read = <DateRange>[];

  @override
  Future<List<CalendarEvent>> eventsForRange(DateRange range, Set<String> calendarIds) async {
    read.add(range);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return super.eventsForRange(range, calendarIds);
  }
}

/// Tops of the cards on screen.
Map<String, double> cardTops(WidgetTester tester) => {
      for (final element in find.byType(EventCard).evaluate())
        (element.widget as EventCard).occurrence.key:
            (element.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
    };

void main() {
  setUpAll(loadAppFonts);

  group('scrolling back up', () {
    Future<void> scroll(WidgetTester tester, double step, int count) async {
      final finger = await tester.startGesture(tester.getCenter(find.byType(CustomScrollView)));
      await finger.moveBy(Offset(0, step.sign * 30));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 0; i < count; i++) {
        final before = cardTops(tester);
        await finger.moveBy(Offset(0, step));
        await tester.pump(const Duration(milliseconds: 16));
        final after = cardTops(tester);
        final visible = before.keys.where((key) => before[key]! > 60 && before[key]! < 860);
        expect(visible.where(after.containsKey), isNotEmpty, reason: 'step $i');
        for (final key in visible.where(after.containsKey)) {
          expect(after[key]! - before[key]!, closeTo(step, 1), reason: 'step $i, $key');
        }
      }
      await finger.up();
      await tester.pumpAndSettle();
    }

    Future<ProviderContainer> openLongSchedule(WidgetTester tester) async => openApp(tester,
        repository: await repositoryWith([
          // Weeks of different heights.
          for (var i = -30; i < 60; i++)
            for (var h = 0; h < 2 + i % 3; h++)
              testEvent('J$i-$h', addDays(testToday, i).copyWith(hour: 9 + 2 * h),
                  addDays(testToday, i).copyWith(hour: 10 + 2 * h)),
        ], into: SlowRepository()));

    testWidgets('the days follow the finger', (tester) async {
      await openLongSchedule(tester);
      for (var i = 0; i < 6; i++) {
        await scroll(tester, -20, 25);
      }
      for (var i = 0; i < 6; i++) {
        await scroll(tester, 20, 25);
      }
    });

    testWidgets('even after a synchronisation', (tester) async {
      final container = await openLongSchedule(tester);
      for (var i = 0; i < 6; i++) {
        await scroll(tester, -20, 25);
      }
      container.read(dataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      for (var i = 0; i < 6; i++) {
        await scroll(tester, 20, 25);
      }
    });
  });

  testWidgets('a week left a moment ago is not read again, an old one is', (tester) async {
    final repo = await repositoryWith(const [], into: SlowRepository()) as SlowRepository;
    final container = await openApp(tester, view: CalendarViewMode.week, repository: repo);
    final week = DateRange(DateTime(2026, 11, 9), DateTime(2026, 11, 16));
    int reads() => repo.read.where((r) => r.start == week.start && r.end == week.end).length;
    Future<void> goTo(DateTime date) async {
      container.read(jumpProvider.notifier).jumpTo(date);
      await tester.pumpAndSettle();
    }

    final before = reads();
    await goTo(DateTime(2027, 6, 1));
    await tester.pump(const Duration(minutes: 1));
    await goTo(testToday);
    expect(reads(), before);
    await goTo(DateTime(2027, 6, 1));
    await tester.pump(const Duration(minutes: 6));
    await goTo(testToday);
    expect(reads(), before + 1);
  });

  testWidgets('a picked day without events is shown and keeps the focus', (tester) async {
    final tuesday = DateTime(2027, 2, 9);
    final container = await openApp(tester,
        repository: await repositoryWith([
          testEvent('Vendredi', DateTime(2027, 2, 12, 9), DateTime(2027, 2, 12, 10)),
        ]));
    container.read(jumpProvider.notifier).jumpTo(tuesday);
    await tester.pumpAndSettle();
    expect(container.read(focusedDateProvider), tuesday);
    expect(find.widgetWithText(DayNumber, '9'), findsOneWidget);
    expect(find.text('Vendredi'), findsOneWidget);

    await tester.tap(find.byTooltip('Nouvel événement'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Mar. 9 févr.'), findsNWidgets(2));
    await pressBack(tester);

    await tester.tap(find.textContaining('Rien de prévu').first);
    await tester.pumpAndSettle();
    expect(find.byType(EventEditorScreen), findsOneWidget);
    expect(find.textContaining('Mar. 9 févr.'), findsNWidgets(2));
    expect(find.text('09:00'), findsOneWidget);
  });

  testWidgets('a tap on a date opens the day', (tester) async {
    await openApp(tester);
    await tester.tap(find.widgetWithText(DayNumber, '12'));
    await tester.pumpAndSettle();
    expect(find.byType(WeekView), findsOneWidget);
    expect(gridOf(tester).days, [DateTime(2026, 11, 12)]);
    expect(find.text('Yoga'), findsOneWidget);
  });

  testWidgets('declined events are hidden on request', (tester) async {
    final repo = await repositoryWith([
      testEvent('Invitation', DateTime(2026, 11, 10, 15), DateTime(2026, 11, 10, 16),
          answer: AttendeeStatus.declined),
    ]);
    final container = await openApp(tester, repository: repo);
    expect(find.text('Invitation'), findsOneWidget);
    container.read(settingsProvider.notifier).setShowDeclined(false);
    await tester.pumpAndSettle();
    expect(find.text('Invitation'), findsNothing);
  });
}
