/// Content proposed for a new event: the editor opens filled with it, and
/// nothing is saved until the user decides.
class ProposedEvent {
  const ProposedEvent({
    this.title = '',
    this.location = '',
    this.description = '',
    this.start,
    this.end,
    this.allDay = false,
    this.timeZone,
    this.rrule,
  });

  final String title;
  final String location;
  final String description;

  /// Local time, midnight for an all-day event. Null: chosen by the editor.
  final DateTime? start;

  /// Exclusive, as in [CalendarEvent]. Null without a [start].
  final DateTime? end;
  final bool allDay;

  /// IANA name of the zone the event was written in, which gives the days and
  /// times of [rrule]. Null for the device's.
  final String? timeZone;
  final String? rrule;
}
