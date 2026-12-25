import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_utils.dart';
import '../data/caldav/caldav_client.dart';
import '../data/caldav/pending_changes.dart';
import '../data/calendar_repository.dart';
import '../data/credentials.dart';
import '../data/event_service.dart';
import '../data/google/google_calendar_service.dart';
import '../data/ical/ical_service.dart';
import '../data/sync/sync_service.dart';
import '../domain/models.dart';
import '../domain/occurrences.dart';

export '../domain/occurrences.dart';
import '../domain/reminders.dart';
import 'clock.dart';
import 'settings.dart';

// -----------------------------------------------------------------------------
// Services
// -----------------------------------------------------------------------------

final repositoryProvider = Provider<CalendarRepository>(
  (ref) => throw UnimplementedError('Overridden in main()'),
);

final googleGatewayProvider =
    Provider<GoogleCalendarGateway>((ref) => GoogleCalendarService());

final icalServiceProvider = Provider<IcalService>((ref) => IcalService());

final credentialStoreProvider =
    Provider<CredentialStore>((ref) => const SecureCredentialStore());

/// Creates CalDAV clients (overridden in tests).
final calDavClientFactoryProvider = Provider<CalDavClientFactory>(
    (ref) => (username, password) => CalDavClient(username: username, password: password));

final syncServiceProvider = Provider<SyncService>((ref) => SyncService(
      repository: ref.watch(repositoryProvider),
      ical: ref.watch(icalServiceProvider),
      google: ref.watch(googleGatewayProvider),
      credentials: ref.watch(credentialStoreProvider),
      caldavClientFactory: ref.watch(calDavClientFactoryProvider),
      now: ref.watch(clockProvider),
      onChanged: () {
        if (ref.mounted) ref.read(dataRevisionProvider.notifier).bump();
      },
    ));

final eventServiceProvider = Provider<EventService>((ref) => EventService(
      repository: ref.watch(repositoryProvider),
      google: ref.watch(googleGatewayProvider),
      sync: ref.watch(syncServiceProvider),
    ));

// -----------------------------------------------------------------------------
// Data
// -----------------------------------------------------------------------------

/// Incremented after every write so that data providers reload.
class DataRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final dataRevisionProvider = NotifierProvider<DataRevision, int>(DataRevision.new);

final sourcesProvider = FutureProvider<List<CalendarSource>>((ref) {
  ref.watch(dataRevisionProvider);
  return ref.watch(repositoryProvider).getSources();
});

final calendarsProvider = FutureProvider<List<CalendarInfo>>((ref) {
  ref.watch(dataRevisionProvider);
  return ref.watch(repositoryProvider).getCalendars();
});

/// Device-only reminders of one event (by [localReminderKey]).
/// Reminders kept on this device under the keys given one per line (see
/// [deviceReminderKeys]).
final localRemindersProvider =
    FutureProvider.family<Map<String, List<Reminder>>, String>((ref, keys) async {
  ref.watch(dataRevisionProvider);
  return ref.watch(repositoryProvider).localReminders(keys.split('\n').toSet());
}, isAutoDispose: true);

final calendarsByIdProvider = Provider<Map<String, CalendarInfo>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? const [];
  return {for (final c in cals) c.id: c};
});

final sourcesByIdProvider = Provider<Map<String, CalendarSource>>((ref) {
  final sources = ref.watch(sourcesProvider).value ?? const [];
  return {for (final s in sources) s.id: s};
});

/// Calendars the user can create events in.
final writableCalendarsProvider = Provider<List<CalendarInfo>>((ref) {
  final cals = ref.watch(calendarsProvider).value ?? const [];
  return cals.where((c) => !c.readOnly).toList();
});

/// Calendar proposed for a new event: the user's choice, else a visible
/// calendar of an account (CalDAV server first, then Google), else a calendar
/// of the phone. Null when there is none, or while calendars are loading.
final defaultCalendarProvider = Provider<CalendarInfo?>((ref) {
  final writable = ref.watch(writableCalendarsProvider);
  if (writable.isEmpty) return null;
  final chosen = ref.watch(settingsProvider.select((s) => s.defaultCalendarId));
  final sources = ref.watch(sourcesByIdProvider);
  final preferred = writable.where((c) => c.id == chosen).firstOrNull;
  if (preferred != null) return preferred;
  if (!ref.watch(sourcesProvider).hasValue) return null;
  for (final onlyVisible in [true, false]) {
    for (final type in [SourceType.caldav, SourceType.google, SourceType.local]) {
      for (final c in writable) {
        if (sources[c.sourceId]?.type == type && (c.visible || !onlyVisible)) return c;
      }
    }
  }
  return writable.first;
});

/// Occurrences of visible calendars overlapping a range, sorted by start.
///
/// Kept for a few minutes after the last use: a day or a week that comes back
/// on screen is complete from its first frame.
final occurrencesProvider =
    FutureProvider.family<List<EventOccurrence>, DateRange>((ref, range) async {
  _keepAliveFor(ref, const Duration(minutes: 5));
  ref.watch(dataRevisionProvider);
  final showDeclined = ref.watch(settingsProvider.select((s) => s.showDeclined));
  final calendars = await ref.watch(calendarsProvider.future);
  return visibleOccurrences(ref.watch(repositoryProvider), calendars, range,
      showDeclined: showDeclined);
}, isAutoDispose: true);

/// What the user chose to see of [calendars] in [range], sorted by start.
Future<List<EventOccurrence>> visibleOccurrences(
  CalendarRepository repository,
  List<CalendarInfo> calendars,
  DateRange range, {
  required bool showDeclined,
}) async {
  final visible = {
    for (final c in calendars)
      if (c.visible) c.id: c
  };
  if (visible.isEmpty) return const [];
  final events = await repository.eventsForRange(range, visible.keys.toSet());
  return expandEvents(
      showDeclined ? events : events.where((e) => !e.isDeclined), visible, range);
}

/// Delays the disposal of an auto-dispose provider by [duration] once nothing
/// listens to it any more.
void _keepAliveFor(Ref ref, Duration duration) {
  final link = ref.keepAlive();
  Timer? timer;
  ref.onCancel(() => timer = Timer(duration, link.close));
  ref.onResume(() => timer?.cancel());
  ref.onDispose(() => timer?.cancel());
}

/// Changes made offline and not sent to the server yet.
final pendingChangesProvider = FutureProvider<PendingChanges>((ref) {
  ref.watch(dataRevisionProvider);
  return ref.watch(syncServiceProvider).pendingChanges();
});

// -----------------------------------------------------------------------------
// Navigation state
// -----------------------------------------------------------------------------

/// The view on screen: the one chosen in the menu, or the Day view of a day
/// opened from another view or from the home-screen widget. The latter is left
/// with "back" and is not the view the app starts on next time.
class ActiveView extends Notifier<CalendarViewMode> {
  @override
  CalendarViewMode build() => ref.watch(settingsProvider.select((s) => s.viewMode));

  void select(CalendarViewMode mode) {
    ref.read(settingsProvider.notifier).setViewMode(mode);
    state = mode;
  }

  void openDay(DateTime day) => _open(CalendarViewMode.day, day);

  /// The Week view, for the home-screen widget.
  void openWeek(DateTime day) => _open(CalendarViewMode.week, day);

  void _open(CalendarViewMode mode, DateTime day) {
    // Before the view changes: the new view starts on the focused date.
    ref.read(focusedDateProvider.notifier).set(day);
    // The widget may ask for the view that is already on screen.
    if (state == mode) ref.read(jumpProvider.notifier).jumpTo(day);
    state = mode;
  }

  /// Back from what [openDay] or [openWeek] opened.
  void back() => state = ref.read(settingsProvider).viewMode;
}

final activeViewProvider = NotifierProvider<ActiveView, CalendarViewMode>(ActiveView.new);

/// Date currently shown by the active view (drives the app bar title). Follows
/// today when the day changes, unless the user is looking at another date.
class FocusedDate extends Notifier<DateTime> {
  @override
  DateTime build() {
    ref.listen(todayProvider, (previous, today) {
      if (state != previous) return;
      state = today;
      ref.read(jumpProvider.notifier).jumpTo(today);
    });
    return ref.read(todayProvider);
  }

  void set(DateTime date) {
    final d = dateOnly(date);
    if (d != state) state = d;
  }
}

final focusedDateProvider = NotifierProvider<FocusedDate, DateTime>(FocusedDate.new);

/// A request for the active view to scroll to a date. The [id] makes every
/// request distinct, so jumping twice to the same date works.
class JumpRequest {
  JumpRequest(this.date, this.id);
  final DateTime date;
  final int id;
}

class JumpController extends Notifier<JumpRequest?> {
  int _counter = 0;

  @override
  JumpRequest? build() => null;

  void jumpTo(DateTime date) => state = JumpRequest(dateOnly(date), ++_counter);
}

final jumpProvider = NotifierProvider<JumpController, JumpRequest?>(JumpController.new);

// -----------------------------------------------------------------------------
// Synchronisation status
// -----------------------------------------------------------------------------

class SyncState {
  const SyncState({this.running = false, this.lastReport});
  final bool running;
  final SyncReport? lastReport;
}

class SyncController extends Notifier<SyncState> {
  /// Completes when the synchronisation in progress ends.
  Completer<void>? _current;

  @override
  SyncState build() => const SyncState();

  Future<SyncReport?> syncAll({bool interactive = false}) async {
    if (state.running) return null;
    _start();
    SyncReport? report;
    try {
      report = await ref.read(syncServiceProvider).syncAll(interactive: interactive);
    } finally {
      _finish(report);
    }
    return report;
  }

  /// Like [syncAll], but also waits when a synchronisation is in progress.
  Future<void> syncAllOrWait() async {
    if (_current case final current?) return current.future;
    await syncAll();
  }

  /// Synchronises one account, after the synchronisation in progress if any.
  Future<void> syncSource(CalendarSource source) async {
    while (_current != null) {
      await _current!.future;
    }
    if (!ref.mounted) return;
    _start();
    try {
      await ref.read(syncServiceProvider).syncSource(source, interactive: true);
    } finally {
      _finish(ref.mounted ? state.lastReport : null);
    }
  }

  void _start() {
    _current = Completer();
    state = SyncState(running: true, lastReport: state.lastReport);
  }

  void _finish(SyncReport? report) {
    final done = _current!;
    _current = null;
    if (ref.mounted) {
      state = SyncState(lastReport: report);
      ref.read(dataRevisionProvider.notifier).bump();
    }
    done.complete();
  }
}

final syncControllerProvider =
    NotifierProvider<SyncController, SyncState>(SyncController.new);
