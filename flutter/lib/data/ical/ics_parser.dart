import 'package:timezone/timezone.dart' as tz;

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/reminders.dart';
import 'ics_alarms.dart';
import 'ics_dates.dart';
import 'ics_document.dart';
import 'ics_time_zones.dart';

/// A VEVENT extracted from an .ics file.
class IcsEvent {
  IcsEvent({
    required this.component,
    required this.dates,
    required this.uid,
    required this.summary,
    required this.start,
    required this.end,
    required this.allDay,
    this.description,
    this.location,
    this.timeZone,
    this.rrule,
    this.exdates = const [],
    this.rdates = const [],
    this.recurrenceId,
    this.recurrenceIdIsDate,
    this.cancelled = false,
    this.lastModified,
    this.color,
    this.reminders = const [],
    this.extraAlarms = const [],
    this.attendees = const [],
  });

  /// The component this event was read from, and how to read its dates.
  final IcsComponent component;
  final IcsDateReader dates;

  final String uid;
  final String summary;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String? description;
  final String? location;
  final String? timeZone;
  final String? rrule;
  final List<DateTime> exdates;

  /// Start of the occurrences added to the rule (RDATE).
  final List<DateTime> rdates;

  /// Set when this VEVENT overrides one occurrence of a recurring event.
  final DateTime? recurrenceId;

  /// Whether [recurrenceId] is a date, as the start of the series is.
  final bool? recurrenceIdIsDate;
  final bool cancelled;
  final DateTime? lastModified;

  /// Optional `COLOR` property (CSS color name or hex).
  final String? color;

  /// VALARMs with a usable trigger, converted to reminders.
  final List<Reminder> reminders;

  /// Other VALARM blocks, verbatim (CRLF-separated unfolded lines).
  final List<String> extraAlarms;

  /// Guests and organizer.
  final List<EventAttendee> attendees;
}

class IcsCalendar {
  IcsCalendar({this.name, this.color, this.timeZone, required this.events});

  final String? name;
  final String? color;

  /// IANA name of the zone of the calendar.
  final String? timeZone;
  final List<IcsEvent> events;
}

class IcsParseException implements Exception {
  IcsParseException(this.message);
  final String message;
  @override
  String toString() => 'IcsParseException: $message';
}

/// Lenient RFC 5545 parser, covering what calendar providers (Google, Outlook,
/// iCloud, Proton, Nextcloud...) publish in their .ics feeds.
class IcsParser {
  IcsParser({this.defaultLocation});

  /// Zone used for floating times when the feed has no X-WR-TIMEZONE.
  final tz.Location? defaultLocation;

  IcsCalendar parse(String content) => read(IcsDocument.parse(content));

  IcsCalendar read(IcsDocument document) {
    final calendars = [
      for (final c in document.calendars) (component: c, zones: IcsTimeZones.of(c, device: defaultLocation)),
    ];
    if (calendars.isEmpty) throw IcsParseException('Not an iCalendar file');
    String? property(List<String> names) => calendars
        .expand((c) => c.component.properties)
        .where((p) => names.contains(p.name))
        .firstOrNull
        ?.value
        .trim();

    final events = [
      for (final c in calendars)
        for (final e in c.component.components('VEVENT')) (component: e, dates: IcsDateReader(c.zones)),
    ];
    // The dates of a modified occurrence are read like those of its series,
    // which may come later in the file.
    final series = <String, IcsDate>{
      for (final (:component, :dates) in events)
        if (component.property('RECURRENCE-ID') == null)
          _uid(component): ?dates.read(component.property('DTSTART')),
    };
    final name = property(const ['X-WR-CALNAME', 'NAME']);
    return IcsCalendar(
      name: name == null ? null : unescapeText(name),
      color: property(const ['X-APPLE-CALENDAR-COLOR', 'COLOR']),
      timeZone: calendars.map((c) => c.zones.calendarZone).nonNulls.firstOrNull,
      events: [
        for (final (:component, :dates) in events) ?_event(component, dates, series[_uid(component)]),
      ],
    );
  }

  static String _uid(IcsComponent e) =>
      e.property('UID')?.value.trim() ??
      '${e.property('DTSTART')?.value}-${e.property('SUMMARY')?.value.hashCode}';

  IcsEvent? _event(IcsComponent e, IcsDateReader dates, IcsDate? series) {
    final cancelled = e.property('STATUS')?.value.trim().toUpperCase() == 'CANCELLED';
    var recurrenceId = dates.read(e.property('RECURRENCE-ID'), series: series);
    if (series != null) recurrenceId = recurrenceId?.inSeries(series);
    // A cancelled occurrence is not always given a start.
    final start = dates.read(e.property('DTSTART')) ?? (cancelled ? recurrenceId : null);
    if (start == null) return null;
    final end = dates.end(e, start);

    List<DateTime> list(String name) => [
          for (final p in e.allOf(name))
            for (final v in dates.readList(p, start)) ?v.date?.value,
        ];
    final rrule = e.property('RRULE')?.value.trim();
    final rdates = list('RDATE');
    final alarms = [
      for (final a in e.components('VALARM'))
        (
          component: a,
          reminder: reminderOf(a,
              start: start.value,
              length: start.isDate
                  ? Duration(days: daysBetween(start.value, end))
                  : end.difference(start.value),
              recurring: rrule != null || rdates.isNotEmpty,
              dates: dates),
        ),
    ];

    return IcsEvent(
      component: e,
      dates: dates,
      uid: _uid(e),
      summary: unescapeText(e.property('SUMMARY')?.value ?? ''),
      description: _optText(e.property('DESCRIPTION')?.value),
      location: _optText(e.property('LOCATION')?.value),
      start: start.value,
      end: end,
      allDay: start.isDate,
      timeZone: start.form.timeZone ?? dates.zones.floating(start.wall)?.name,
      rrule: rrule,
      exdates: list('EXDATE'),
      rdates: rdates,
      recurrenceId: recurrenceId?.value,
      recurrenceIdIsDate: recurrenceId?.isDate,
      cancelled: cancelled,
      lastModified: dates.read(e.property('LAST-MODIFIED') ?? e.property('DTSTAMP'))?.value,
      color: (e.property('X-TIMEFIX-COLOR') ?? e.property('COLOR'))?.value,
      reminders: Reminder.normalize(alarms.map((a) => a.reminder).nonNulls),
      extraAlarms: [
        for (final a in alarms)
          if (a.reminder == null) a.component.lines.join('\r\n'),
      ],
      attendees: _attendees(e),
    );
  }

  /// Guests of an event, the organizer first. Rooms and equipment are left
  /// out: they are not people, and their name is in the location.
  static List<EventAttendee> _attendees(IcsComponent e) {
    final guests = <String, EventAttendee>{};
    void add(IcsProperty p, AttendeeStatus status, {bool isOrganizer = false}) {
      final address = _address(p);
      final known = guests[address.toLowerCase()];
      final email = address.contains('@') ? address : '';
      final name = _personName(p) ?? known?.name;
      if (email.isEmpty && name == null) return;
      guests[address.toLowerCase()] = EventAttendee(
        email: email,
        name: name,
        status: status,
        isOrganizer: isOrganizer || (known?.isOrganizer ?? false),
      );
    }

    if (e.property('ORGANIZER') case final p?) add(p, AttendeeStatus.accepted, isOrganizer: true);
    for (final p in e.allOf('ATTENDEE')) {
      if (const {'ROOM', 'RESOURCE'}.contains(p.param('CUTYPE')?.toUpperCase())) continue;
      add(p, switch (p.param('PARTSTAT')?.toUpperCase()) {
        'ACCEPTED' => AttendeeStatus.accepted,
        // Someone else comes instead.
        'DECLINED' || 'DELEGATED' => AttendeeStatus.declined,
        'TENTATIVE' => AttendeeStatus.tentative,
        _ => AttendeeStatus.needsAction,
      });
    }
    return guests.values.toList();
  }

  /// Address of a person: an e-mail, or an identifier of the server, which
  /// may then give the e-mail in a parameter.
  static String _address(IcsProperty person) => (person.param('EMAIL') ?? person.value)
      .trim()
      .replaceFirst(RegExp('^mailto:', caseSensitive: false), '');

  static String? _personName(IcsProperty person) {
    // RFC 6868: characters that a parameter cannot contain.
    final name = person
        .param('CN')
        ?.replaceAllMapped(RegExp(r"\^([n'^])"), (m) => switch (m.group(1)) { 'n' => ' ', "'" => '"', _ => '^' })
        .trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? _optText(String? v) {
    if (v == null) return null;
    final t = unescapeText(v).trim();
    return t.isEmpty ? null : t;
  }

  /// See [unfoldLines].
  static List<String> unfold(String content) => unfoldLines(content);

  /// See [parseIcsDuration].
  static Duration? parseDuration(String v) => parseIcsDuration(v);
}
