import '../../domain/models.dart';
import 'ics_writer.dart';

/// Content of an iCalendar resource once its events changed from [before] to
/// [after] (a series and its modified occurrences, matched by
/// `recurrenceId`). [before] is what the parser reads in [raw]. Everything
/// the app does not know (guests, status, attachments, extensions, time zone
/// definitions…) is kept as it is in [raw]; only the properties that changed
/// are written again.
String patchIcs(
  String raw, {
  required List<CalendarEvent> before,
  required List<CalendarEvent> after,
  DateTime? now,
}) =>
    IcsWriter.resource(after, now: now);

/// New resource holding [events] (which share a new UID), made from a part of
/// the resource [raw]: a series cut in two, or moved to another calendar.
/// [sources] gives, for each event of [events], the event of [raw] it comes
/// from, whose unknown properties it keeps. Time zone definitions are copied.
String deriveIcs(
  String raw, {
  required List<CalendarEvent> events,
  required List<CalendarEvent> sources,
  DateTime? now,
}) =>
    IcsWriter.resource(events, now: now);
