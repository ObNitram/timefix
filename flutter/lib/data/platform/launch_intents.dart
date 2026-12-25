import 'package:flutter/services.dart';

import '../../core/date_utils.dart';
import '../../core/time_zone.dart';
import '../../domain/proposed_event.dart';
import '../../domain/recurrence.dart';
import '../ical/ical_service.dart';
import '../ical/ics_parser.dart';

/// A new event asked from outside the app: another app, an .ics file, or the
/// shortcut of the launcher.
class LaunchRequest {
  const LaunchRequest({this.draft, this.severalEvents = false});

  /// Null when the file holds no readable event.
  final ProposedEvent? draft;

  /// Whether the file holds more events than [draft].
  final bool severalEvents;
}

/// Requests received by the Android activity.
class LaunchIntents {
  static const _channel = MethodChannel('timefix/launch');

  /// Calls [onRequest] with the request that started the app, if any, then
  /// with each one received while it runs.
  Future<void> listen(void Function(LaunchRequest request) onRequest) async {
    void handle(Object? message) {
      if (message is! Map) return;
      final request = parseLaunchRequest(message);
      if (request != null) onRequest(request);
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') handle(call.arguments);
    });
    try {
      handle(await _channel.invokeMethod<Object?>('ready'));
    } on MissingPluginException {
      // iOS, tests: only the app's icon opens it.
    }
  }

  void dispose() => _channel.setMethodCallHandler(null);
}

/// Reads a message of MainActivity.kt. Everything in it was written by another
/// app: texts are cut, dates and rules that make no sense are left out.
LaunchRequest? parseLaunchRequest(Map<Object?, Object?> message) {
  switch (message['kind']) {
    case 'insert':
      return LaunchRequest(draft: _draftFromExtras(message));
    case 'ics':
      return _fromIcs(message['text']);
  }
  return null;
}

ProposedEvent _draftFromExtras(Map<Object?, Object?> m) {
  final allDay = m['allDay'] == true;
  final (start, end) = _times(m['beginTime'], m['endTime'], allDay: allDay);
  return ProposedEvent(
    title: _text(m['title'], _maxLine),
    location: _text(m['eventLocation'], _maxLine),
    description: _text(m['description'], _maxDescription),
    start: start,
    end: end,
    allDay: allDay,
    rrule: _rule(m['rrule']),
  );
}

LaunchRequest _fromIcs(Object? text) {
  if (text is! String) return const LaunchRequest();
  try {
    final calendar =
        IcsParser(defaultLocation: deviceTimeZoneName == null ? null : deviceLocation).parse(text);
    final events = IcalService.toEvents(calendar, 'import');
    if (events.isEmpty) return const LaunchRequest();
    final e = events.first;
    final usable = _isUsable(e.start) && _isUsable(e.end);
    return LaunchRequest(
      draft: ProposedEvent(
        title: _text(e.title, _maxLine),
        location: _text(e.location, _maxLine),
        description: _text(e.description, _maxDescription),
        start: usable ? e.start : null,
        end: usable ? e.end : null,
        allDay: e.allDay,
        timeZone: e.timeZone,
        rrule: _rule(e.rrule),
      ),
      severalEvents: events.length > 1,
    );
  } on IcsParseException {
    return const LaunchRequest();
  }
}

const _maxLine = 1000;
const _maxDescription = 20000;

String _text(Object? value, int max) {
  if (value is! String) return '';
  final text = value.trim();
  return text.length <= max ? text : text.substring(0, max);
}

/// Dates the pickers of the editor accept.
bool _isUsable(DateTime d) => d.year >= 1970 && d.year < 2200;

/// Milliseconds since the epoch. An all-day event should be given at midnight
/// UTC (CalendarContract), but many apps send the local midnight.
(DateTime?, DateTime?) _times(Object? begin, Object? end, {required bool allDay}) {
  DateTime? read(Object? ms) {
    // Beyond this range DateTime throws.
    const max = 8640000000000000;
    if (ms is! int || ms < -max || ms > max) return null;
    final local = DateTime.fromMillisecondsSinceEpoch(ms);
    if (!_isUsable(local)) return null;
    if (!allDay) return local;
    if (ms % Duration.millisecondsPerDay != 0) return local;
    final utc = local.toUtc();
    return DateTime(utc.year, utc.month, utc.day);
  }

  final from = read(begin);
  if (from == null) return (null, null);
  final to = read(end);
  if (!allDay) return (from, to == null || to.isBefore(from) ? null : to);
  final day = dateOnly(from);
  // The end is exclusive: midnight does not add a day.
  final last = to == null || to == dateOnly(to) ? to : addDays(dateOnly(to), 1);
  return (day, last == null || !last.isAfter(day) ? addDays(day, 1) : last);
}

String? _rule(Object? value) {
  if (value is! String || value.length > 500) return null;
  final rule = value.trim().replaceFirst(RegExp('^RRULE:', caseSensitive: false), '');
  return rule.isEmpty || parseRrule(rule).pattern == null ? null : rule;
}
