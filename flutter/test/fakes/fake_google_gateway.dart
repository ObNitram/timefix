import 'dart:convert';

import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/google/google_calendar_service.dart';
import 'package:timefix/data/google/google_mapper.dart';
import 'package:timefix/domain/recurrence.dart';

/// In-memory fake of the Google Calendar API. Like Google, it lists the
/// instances of the series in the requested period, merges PATCH bodies in
/// depth (null empties a field), refuses an event with both a date and a time,
/// and forgets the modified instances that a new rule no longer has.
class FakeGoogleGateway implements GoogleCalendarGateway {
  final calendars = <gcal.CalendarListEntry>[];

  /// What the server stores, by calendar: single events, series and their
  /// modified or deleted instances.
  final events = <String, List<gcal.Event>>{};
  String email = 'user@example.com';

  /// Body of the last PATCH request.
  gcal.Event? lastPatch;
  int _ids = 0;

  @override
  Future<String> signIn() async => email;
  @override
  Future<void> signOut() async {}
  @override
  Future<String?> currentAccount() async => email;

  @override
  Future<List<gcal.CalendarListEntry>> listCalendars({bool interactive = false}) async =>
      calendars;

  @override
  Future<List<gcal.Event>> listEvents(String calendarId, DateTime timeMin, DateTime timeMax,
      {bool interactive = false}) async {
    final period = DateRange(timeMin, timeMax);
    final stored = events[calendarId] ?? const <gcal.Event>[];
    final ids = {for (final e in stored) e.id};
    return [
      for (final e in stored)
        if (e.recurrence?.isNotEmpty ?? false)
          ..._instances(e, period).where((i) => !ids.contains(i.id))
        else if (GoogleMapper.fromGoogle(e, calendarId) case final mapped?)
          if (period.overlaps(mapped.start, mapped.end)) e,
    ];
  }

  @override
  Future<gcal.Event> getEvent(String calendarId, String eventId, {bool interactive = false}) async {
    final stored = events[calendarId] ?? const <gcal.Event>[];
    if (stored.where((e) => e.id == eventId).firstOrNull case final e?) return e;
    for (final e in stored) {
      if (eventId.startsWith('${e.id}_') && (e.recurrence?.isNotEmpty ?? false)) {
        final start = DateTime.parse(eventId.substring(e.id!.length + 1)).toLocal();
        final day = DateRange(start.subtract(const Duration(days: 1)), start.add(const Duration(days: 1)));
        final instance = _instances(e, day).where((i) => i.id == eventId).firstOrNull;
        if (instance != null) return instance;
      }
    }
    throw gcal.DetailedApiRequestError(404, 'Not Found');
  }

  @override
  Future<gcal.Event> insertEvent(String calendarId, gcal.Event event) async {
    final created = _checked({..._json(event), 'id': 'g${_ids++}'});
    events.putIfAbsent(calendarId, () => []).add(created);
    return created;
  }

  @override
  Future<gcal.Event> patchEvent(String calendarId, String eventId, gcal.Event event) async {
    lastPatch = event;
    final old = await getEvent(calendarId, eventId);
    final merged = _checked(_merge(_json(old), _json(event)));
    // A modified instance is stored on its own.
    _store(calendarId, merged);
    if (old.recurrence?.isNotEmpty ?? false) {
      final far = DateRange(DateTime(1970), DateTime(2100));
      final ids = {if (merged.recurrence != null) for (final i in _instances(merged, far)) i.id};
      events[calendarId]!.removeWhere((e) => e.recurringEventId == eventId && !ids.contains(e.id));
    }
    return merged;
  }

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    final old = await getEvent(calendarId, eventId);
    final list = events[calendarId]!;
    if (list.any((e) => e.id == old.recurringEventId)) {
      _store(calendarId, gcal.Event.fromJson({..._json(old), 'status': 'cancelled'}));
    } else {
      list.removeWhere((e) => e.id == eventId || e.recurringEventId == eventId);
    }
  }

  void _store(String calendarId, gcal.Event event) {
    final list = events[calendarId]!;
    final i = list.indexWhere((e) => e.id == event.id);
    i < 0 ? list.add(event) : list[i] = event;
  }

  static Iterable<gcal.Event> _instances(gcal.Event series, DateRange period) sync* {
    final mapped = GoogleMapper.fromGoogle(series, '')!;
    for (final (start, end) in const RecurrenceExpander().occurrences(mapped, period)) {
      Map<String, dynamic> time(DateTime d) => mapped.allDay
          ? {'date': _date(d)}
          : {'dateTime': d.toUtc().toIso8601String(), 'timeZone': ?series.start!.timeZone};
      final stamp = mapped.allDay
          ? _date(start).replaceAll('-', '')
          : start.toUtc().toIso8601String().replaceAll(RegExp('[-:]|[.]0+'), '');
      yield gcal.Event.fromJson({
        ..._json(series)..remove('recurrence'),
        'id': '${series.id}_$stamp',
        'recurringEventId': series.id,
        'originalStartTime': time(start),
        'start': time(start),
        'end': time(end),
      });
    }
  }

  static String _date(DateTime d) => DateTime.utc(d.year, d.month, d.day).toIso8601String().substring(0, 10);

  static Map<String, dynamic> _json(gcal.Event e) => jsonDecode(jsonEncode(e)) as Map<String, dynamic>;

  static Map<String, dynamic> _merge(Map<String, dynamic> old, Map<String, dynamic> patch) => {
        ...old,
        for (final MapEntry(:key, :value) in patch.entries)
          key: value is Map<String, dynamic> && old[key] is Map<String, dynamic>
              ? _merge(old[key] as Map<String, dynamic>, value)
              : value,
      }..removeWhere((_, value) => value == null);

  static gcal.Event _checked(Map<String, dynamic> json) {
    for (final key in ['start', 'end']) {
      final time = json[key];
      if (time is! Map || time.containsKey('date') == time.containsKey('dateTime')) {
        throw gcal.DetailedApiRequestError(400, 'Invalid $key time.');
      }
    }
    return gcal.Event.fromJson(json);
  }
}
