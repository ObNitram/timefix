import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timefix/ui/event/event_details_screen.dart';
import 'package:timefix/ui/event/event_editor_screen.dart';
import 'package:timefix/ui/views/week/all_day_area.dart';
import 'package:timefix/ui/views/week/grid_block.dart';

import '../helpers.dart';
import 'views_support.dart';

DateTime at(int day, int hour, [int minute = 0]) => DateTime(2026, 11, day, hour, minute);

GridBlock? blockOf(ProviderContainer container) => container.read(gridBlockProvider);

/// Moves an event by the middle of its tile, from [from] to [to].
Future<void> moveEvent(WidgetTester tester, DateTime from, DateTime to) async {
  final finger = await longPressDrag(tester, pointAt(tester, from), pointAt(tester, to));
  await finger.up();
  await tester.pumpAndSettle();
}

/// Refuses every change, as a server that has a newer version.
class RefusingService implements EventService {
  @override
  Future<SaveOutcome> update({
    required EventOccurrence original,
    required CalendarEvent edited,
    RecurrenceScope? scope,
  }) =>
      throw CalDavConflictException();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadAppFonts);

  group('moving an event', () {
    late InMemoryCalendarRepository repo;
    setUp(() async {
      repo = await repositoryWith([testEvent('Point', at(10, 12), at(10, 13))]);
    });

    testWidgets('to another day and another time, then undoing', (tester) async {
      final container =
          await openApp(tester, view: CalendarViewMode.week, repository: repo);
      await moveEvent(tester, at(10, 12, 30), at(12, 15, 20));
      // Steps of 15 minutes.
      final moved = (await repo.getEvent('Point'))!;
      expect(moved.start, at(12, 14, 45));
      expect(moved.end, at(12, 15, 45));
      expect(blockOf(container), isNull);
      expect(tester.getRect(find.text('Point')).center.dx,
          closeTo(pointAt(tester, at(12, 15)).dx, 30));

      expect(find.textContaining('Déplacé'), findsOneWidget);
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      final back = (await repo.getEvent('Point'))!;
      expect((back.start, back.end), (at(10, 12), at(10, 13)));
    });

    testWidgets('can be undone from another view', (tester) async {
      final container =
          await openApp(tester, view: CalendarViewMode.week, repository: repo);
      await moveEvent(tester, at(10, 12, 30), at(12, 15));
      container.read(activeViewProvider.notifier).select(CalendarViewMode.month);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      expect((await repo.getEvent('Point'))!.start, at(10, 12));
    });

    testWidgets('shows the time under the finger without saving it', (tester) async {
      final container =
          await openApp(tester, view: CalendarViewMode.threeDays, repository: repo);
      final finger = await longPressDrag(
          tester, pointAt(tester, at(10, 12, 30)), pointAt(tester, at(11, 14)));
      expect(blockOf(container)!.start, at(11, 13, 30));
      expect(find.text('13:30 – 14:30'), findsOneWidget);
      expect((await repo.getEvent('Point'))!.start, at(10, 12));
      await finger.moveTo(pointAt(tester, at(10, 12, 32)));
      await finger.up();
      await tester.pumpAndSettle();
      // Dropped where it was: nothing to save, the handles are shown.
      expect(blockOf(container)!.phase, GridBlockPhase.adjusting);
      expect((await repo.getEvent('Point'))!.start, at(10, 12));
      await pressBack(tester);
      expect(blockOf(container), isNull);
    });

    testWidgets('near the bottom, the hours scroll under the finger', (tester) async {
      final container = await openApp(tester,
          view: CalendarViewMode.day, repository: repo, clock: TestClock(at(10, 6)));
      final screen = tester.view.physicalSize;
      final finger = await longPressDrag(
          tester, pointAt(tester, at(10, 12, 30)), Offset(200, screen.height - 6));
      final before = blockOf(container)!.start;
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(blockOf(container)!.start.isAfter(before), isTrue);
      expect(gridOf(tester).days, [testToday]);
      await finger.up();
      await tester.pumpAndSettle();
      final moved = (await repo.getEvent('Point'))!;
      expect(moved.start.isAfter(before), isTrue);
      expect(moved.end.difference(moved.start), const Duration(hours: 1));
    });

    testWidgets('held at the side, it goes to the next page', (tester) async {
      await openApp(tester, view: CalendarViewMode.day, repository: repo);
      final from = pointAt(tester, at(10, 12, 30));
      final finger = await longPressDrag(tester, from, Offset(phoneSize.width - 3, from.dy));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 70; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(gridOf(tester).days, [DateTime(2026, 11, 11)]);
      await finger.moveTo(from);
      await tester.pump(const Duration(milliseconds: 16));
      await finger.up();
      await tester.pumpAndSettle();
      expect((await repo.getEvent('Point'))!.start, at(11, 12));
    });

    testWidgets('is refused in a read-only calendar', (tester) async {
      final calendar = (await repo.getCalendar('local:default'))!;
      await repo.upsertCalendar(calendar.copyWith(readOnly: true));
      final container =
          await openApp(tester, view: CalendarViewMode.week, repository: repo);
      await moveEvent(tester, at(10, 12, 30), at(12, 15));
      expect((await repo.getEvent('Point'))!.start, at(10, 12));
      expect(blockOf(container), isNull);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('goes back to its place when the server refuses', (tester) async {
      final container = await openApp(tester,
          view: CalendarViewMode.week,
          repository: repo,
          overrides: [eventServiceProvider.overrideWithValue(RefusingService())]);
      await moveEvent(tester, at(10, 12, 30), at(12, 15));
      expect(tester.takeException(), isNull);
      expect(blockOf(container), isNull);
      expect(tester.getRect(find.text('Point')).center.dx,
          closeTo(pointAt(tester, at(10, 12)).dx, 30));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('Déplacé'), findsNothing);
    });

    testWidgets('of a series asks which occurrences', (tester) async {
      await repo.upsertEvent(testEvent('Cours', at(9, 14), at(9, 15), rrule: 'FREQ=DAILY'));
      final container =
          await openApp(tester, view: CalendarViewMode.week, repository: repo);
      Future<List<DateTime>> starts() async => [
            for (final o in (await container
                .read(occurrencesProvider(DateRange(at(11, 0), at(14, 0))).future)))
              if (o.event.title == 'Cours') o.start,
          ];
      await moveEvent(tester, at(12, 14, 30), at(12, 17, 30));
      await tester.tap(find.widgetWithText(TextButton, 'Annuler'));
      await tester.pumpAndSettle();
      expect(blockOf(container), isNull);
      expect(await starts(), [at(11, 14), at(12, 14), at(13, 14)]);

      await moveEvent(tester, at(12, 14, 30), at(12, 17, 30));
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await tester.pumpAndSettle();
      expect(await starts(), [at(11, 14), at(12, 17), at(13, 14)]);
      // Undoing it would be a second exception.
      expect(find.textContaining('Déplacé'), findsOneWidget);
      expect(find.text('Annuler'), findsNothing);
    });

    testWidgets('of a series leaves out a choice that would change nothing', (tester) async {
      // The working days cannot follow one of them to another working day.
      await repo.upsertEvent(testEvent('Cours', at(9, 14), at(9, 15), rrule: 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'));
      await openApp(tester, view: CalendarViewMode.week, repository: repo);
      await moveEvent(tester, at(11, 14, 30), at(12, 14, 30));
      expect(find.text('Cet événement'), findsOneWidget);
      expect(find.text('Cet événement et les suivants'), findsOneWidget);
      expect(find.text('Tous les événements'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Annuler'));
      await tester.pumpAndSettle();
      // From the first one on is the whole series.
      await moveEvent(tester, at(9, 14, 30), at(10, 14, 30));
      expect(find.text('Cet événement'), findsOneWidget);
      expect(find.text('Cet événement et les suivants'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Annuler'));
      await tester.pumpAndSettle();
      // They can all move to another time.
      await moveEvent(tester, at(11, 14, 30), at(11, 16, 30));
      await tester.tap(find.text('Tous les événements'));
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await tester.pumpAndSettle();
      expect((await repo.getEvent('Cours'))!.start, at(9, 16));
    });

    testWidgets('cannot be undone once the event was deleted', (tester) async {
      await openApp(tester, view: CalendarViewMode.week, repository: repo);
      await moveEvent(tester, at(10, 12, 30), at(12, 15));
      await repo.deleteEvent('Point');
      await tester.tap(find.text('Annuler'));
      await tester.pumpAndSettle();
      expect(find.text('Cet événement a été supprimé ailleurs.'), findsOneWidget);
    });

    testWidgets('of a Google series asks too, and cannot be undone', (tester) async {
      final google = FakeGoogleGateway()
        ..calendars.add(gcal.CalendarListEntry(id: 'me@example.com', summary: 'Perso', accessRole: 'owner'));
      final series = google.events['me@example.com'] = [
        gcal.Event(
            id: 'S',
            summary: 'Équipe',
            start: gcal.EventDateTime(dateTime: at(3, 14).toUtc(), timeZone: 'UTC'),
            end: gcal.EventDateTime(dateTime: at(3, 15).toUtc(), timeZone: 'UTC'),
            recurrence: ['RRULE:FREQ=WEEKLY']),
      ];
      final container =
          await openApp(tester, view: CalendarViewMode.week, repository: repo, google: google);
      await container.read(syncServiceProvider).addGoogleAccount();
      container.read(dataRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();

      await moveEvent(tester, at(10, 14, 30), at(10, 17, 30));
      expect(series, hasLength(1), reason: 'nothing is saved before the answer');
      await tester.tap(find.widgetWithText(TextButton, 'OK'));
      await tester.pumpAndSettle();
      expect(series.first.start!.dateTime, at(3, 14).toUtc());
      expect(series.last.start!.dateTime!.toLocal(), at(10, 17));
      expect(find.textContaining('Déplacé'), findsOneWidget);
      expect(find.text('Annuler'), findsNothing);
    });

    for (final series in [true, false]) {
      testWidgets('of a Google ${series ? 'series' : 'event'} keeps its alarms, which are only on this phone', (tester) async {
        final google = FakeGoogleGateway()
          ..calendars.add(gcal.CalendarListEntry(id: 'me@example.com', summary: 'Perso', accessRole: 'owner'));
        google.events['me@example.com'] = [
          gcal.Event(
              id: 'S',
              summary: 'Équipe',
              start: gcal.EventDateTime(dateTime: at(series ? 3 : 10, 14).toUtc(), timeZone: 'UTC'),
              end: gcal.EventDateTime(dateTime: at(series ? 3 : 10, 15).toUtc(), timeZone: 'UTC'),
              recurrence: series ? ['RRULE:FREQ=WEEKLY'] : null),
        ];
        final container = await openApp(tester, view: CalendarViewMode.week, repository: repo, google: google);
        await container.read(syncServiceProvider).addGoogleAccount();
        container.read(dataRevisionProvider.notifier).bump();
        await tester.pumpAndSettle();
        Future<List<CalendarEvent>> stored() async => [
              for (final e in await repo.eventsForRange(
                  DateRange(at(1, 0), at(28, 0)), {for (final c in await repo.getCalendars()) c.id}))
                if (e.title == 'Équipe') e,
            ];
        const alarms = [Reminder(30, ReminderType.alarm)];
        await container.read(eventServiceProvider).setDeviceReminders((await stored()).first, alarms, wholeSeries: true);
        Future<void> expectAlarms(DateTime moved) async {
          final events = await stored();
          expect(events.map((e) => e.start), contains(moved));
          final local = await repo.localReminders();
          for (final e in events) {
            expect(effectiveReminders(e, local), alarms, reason: '${e.start}');
          }
        }

        await moveEvent(tester, at(10, 14, 30), at(10, 17, 30));
        if (series) {
          await tester.tap(find.text('Tous les événements'));
          await tester.tap(find.widgetWithText(TextButton, 'OK'));
          await tester.pumpAndSettle();
        }
        await expectAlarms(at(10, 17));
        if (series) return;
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();
        await expectAlarms(at(10, 14));
      });
    }

    testWidgets('a second finger does not zoom under it', (tester) async {
      await openApp(tester, view: CalendarViewMode.week, repository: repo);
      final height = gridOf(tester).hourHeight;
      final finger = await longPressDrag(
          tester, pointAt(tester, at(10, 12, 30)), pointAt(tester, at(11, 14)));
      final second = await tester.startGesture(pointAt(tester, at(13, 18)));
      await second.moveBy(const Offset(0, 120));
      await tester.pump();
      expect(gridOf(tester).hourHeight, height);
      await second.up();
      await finger.up();
      await tester.pumpAndSettle();
      expect((await repo.getEvent('Point'))!.start, at(11, 13, 30));
    });
  });

  group('the handles', () {
    Future<void> dragHandle(WidgetTester tester, GridHandle handle, double hours) async {
      final target = find.byWidgetPredicate((w) => w is MetaData && w.metaData == handle);
      final finger = await tester.startGesture(tester.getCenter(target));
      final distance = hours * gridOf(tester).hourHeight;
      for (var i = 0; i < 8; i++) {
        await finger.moveBy(Offset(0, distance / 8));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await finger.up();
      await tester.pumpAndSettle();
    }

    testWidgets('change the start and the end of an event', (tester) async {
      final repo = await repositoryWith([testEvent('Point', at(10, 12), at(10, 13))]);
      await openApp(tester, view: CalendarViewMode.threeDays, repository: repo);
      Future<void> select(DateTime time) async {
        await tester.longPressAt(pointAt(tester, time));
        await tester.pumpAndSettle();
      }

      await select(at(10, 12, 30));
      await dragHandle(tester, GridHandle.end, 1.5);
      expect((await repo.getEvent('Point'))!.end, at(10, 14, 30));
      expect((await repo.getEvent('Point'))!.start, at(10, 12));

      await select(at(10, 13));
      await dragHandle(tester, GridHandle.start, 0.7);
      expect((await repo.getEvent('Point'))!.start, at(10, 12, 45));

      // Never shorter than a step.
      await select(at(10, 13));
      await dragHandle(tester, GridHandle.start, 6);
      expect((await repo.getEvent('Point'))!.start, at(10, 14, 15));
      expect((await repo.getEvent('Point'))!.end, at(10, 14, 30));
    });
  });

  group('a new event', () {
    testWidgets('is placed with a first tap, opened with a second one', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.day);
      await tester.tapAt(pointAt(tester, at(10, 15, 40)));
      await tester.pumpAndSettle();
      expect(find.text('Nouvel événement'), findsOneWidget);
      expect((blockOf(container)!.start, blockOf(container)!.end), (at(10, 15, 30), at(10, 16, 30)));

      // Another free slot moves it.
      await tester.tapAt(pointAt(tester, at(10, 17, 10)));
      await tester.pumpAndSettle();
      expect(find.text('Nouvel événement'), findsOneWidget);
      expect(blockOf(container)!.start, at(10, 17));

      await tester.tap(find.text('Nouvel événement'));
      await tester.pumpAndSettle();
      expect(find.byType(EventEditorScreen), findsOneWidget);
      expect(find.text('17:00'), findsOneWidget);
      expect(find.text('18:00'), findsOneWidget);
      await pressBack(tester);
      expect(find.byType(EventEditorScreen), findsNothing);
      expect(blockOf(container), isNull);
    });

    testWidgets('can be dragged before it is opened with "+"', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.threeDays);
      await tester.tapAt(pointAt(tester, at(10, 15)));
      await tester.pumpAndSettle();
      final finger = await longPressDrag(
          tester, pointAt(tester, at(10, 15, 30)), pointAt(tester, at(11, 18)));
      await finger.up();
      await tester.pumpAndSettle();
      expect(blockOf(container)!.start, at(11, 17, 30));
      expect(blockOf(container)!.phase, GridBlockPhase.adjusting);

      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.text('Mer. 11 nov.'), findsNWidgets(2));
      expect(find.text('17:30'), findsOneWidget);
      expect(find.text('18:30'), findsOneWidget);
    });

    testWidgets('a long press on a free slot places and drags it', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.day);
      final finger = await longPressDrag(
          tester, pointAt(tester, at(10, 15, 5)), pointAt(tester, at(10, 16, 5)));
      await finger.up();
      await tester.pumpAndSettle();
      expect(blockOf(container)!.isNew, isTrue);
      expect(blockOf(container)!.start, at(10, 16));
    });

    testWidgets('"back", a swipe or another view drops it', (tester) async {
      final container = await openApp(tester, view: CalendarViewMode.week);
      Future<void> place() async {
        await tester.tapAt(pointAt(tester, gridOf(tester).days[3].add(const Duration(hours: 16))));
        await tester.pumpAndSettle();
        expect(blockOf(container), isNotNull);
      }

      await place();
      await pressBack(tester);
      expect(blockOf(container), isNull);

      await place();
      await tester.fling(find.byType(PageView).first, const Offset(-300, 0), 1500);
      await tester.pumpAndSettle();
      expect(blockOf(container), isNull);

      await place();
      container.read(activeViewProvider.notifier).select(CalendarViewMode.month);
      await tester.pumpAndSettle();
      expect(blockOf(container), isNull);
    });

    testWidgets('a tap in the all-day area creates an all-day event', (tester) async {
      await openApp(tester, view: CalendarViewMode.week);
      final area = tester.getRect(find.byType(AllDayArea));
      await tester.tapAt(Offset(pointAt(tester, at(11, 12)).dx, area.center.dy));
      await tester.pumpAndSettle();
      expect(find.byType(EventEditorScreen), findsOneWidget);
      expect(find.text('Mer. 11 nov.'), findsNWidgets(2));
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isTrue);
    });

    testWidgets('a tap on an event still opens it', (tester) async {
      await openApp(tester, view: CalendarViewMode.week);
      await tester.tapAt(pointAt(tester, at(10, 13)));
      await tester.pumpAndSettle();
      expect(find.byType(EventDetailsScreen), findsOneWidget);
    });
  });
}
