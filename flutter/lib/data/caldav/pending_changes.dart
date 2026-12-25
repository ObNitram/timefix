import '../../domain/models.dart';

/// How a change was saved.
enum SaveOutcome {
  /// Accepted by the server (or stored in a calendar of the device).
  saved,

  /// Kept on the device: it will be sent when the server is reachable.
  savedOffline,
}

/// A change made offline to an event that was also changed on the server.
class SyncConflict {
  const SyncConflict({
    required this.id,
    required this.calendar,
    required this.title,
    required this.start,
    required this.mineDeleted,
    required this.theirsDeleted,
  });

  final int id;
  final CalendarInfo calendar;
  final String title;
  final DateTime? start;

  /// The event was deleted, or moved, on this device / on the server.
  final bool mineDeleted;
  final bool theirsDeleted;
}

/// Changes waiting to be sent to CalDAV servers.
class PendingChanges {
  const PendingChanges({
    this.waiting = 0,
    this.waitingBySource = const {},
    this.conflicts = const [],
    this.eventIds = const {},
  });

  /// Number of events to send, in all and by account.
  final int waiting;
  final Map<String, int> waitingBySource;

  /// Changes the user must decide on.
  final List<SyncConflict> conflicts;

  /// Ids of the local events with a change not sent yet.
  final Set<String> eventIds;

  bool get isEmpty => waiting == 0 && conflicts.isEmpty;
}
