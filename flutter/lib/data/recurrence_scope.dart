/// Which occurrences of a recurring event an edit / deletion applies to.
enum RecurrenceScope { thisEvent, thisAndFollowing, all }

class ReadOnlyCalendarException implements Exception {
  @override
  String toString() => 'This calendar is read only';
}
