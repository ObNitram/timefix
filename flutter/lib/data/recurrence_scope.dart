/// Which occurrences of a recurring event an edit / deletion applies to.
enum RecurrenceScope { thisEvent, thisAndFollowing, all }

/// The occurrence was moved to a day that its whole series cannot follow (from
/// one day to the other of "Tuesdays and Thursdays").
class SeriesCannotFollowException implements Exception {
  @override
  String toString() => 'The whole series cannot move to this date';
}

class ReadOnlyCalendarException implements Exception {
  @override
  String toString() => 'This calendar is read only';
}
