import 'package:googleapis/calendar/v3.dart' as gcal;

/// Body of a PATCH request. Google keeps the fields that are not sent, so
/// those to empty are sent as null.
class GooglePatch extends gcal.Event {
  /// Names of the fields to empty.
  final Set<String> cleared = {};

  bool get isEmpty => toJson().isEmpty;

  @override
  Map<String, dynamic> toJson() => {
        ...super.toJson(),
        for (final field in cleared) field: null,
        if (start case final d?) 'start': _dateTime(d),
        if (end case final d?) 'end': _dateTime(d),
        if (reminders case final r?) 'reminders': {'overrides': null, ...r.toJson()},
      };

  /// An event has either a date or a time: sent alone, one would be merged
  /// with the other, which Google refuses.
  static Map<String, dynamic> _dateTime(gcal.EventDateTime d) =>
      {'date': null, 'dateTime': null, 'timeZone': null, ...d.toJson()};
}
