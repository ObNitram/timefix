import 'package:flutter/material.dart';

import '../../data/event_service.dart';
import '../../domain/models.dart';
import '../../domain/series_edit.dart';
import '../format.dart';

/// What can be chosen to save [occurrence] as [edited]. The whole series is
/// left out when it cannot follow the occurrence to its new day (from one day
/// to the other of "Tuesdays and Thursdays"): nothing would move.
List<RecurrenceScope> editScopes(EventOccurrence occurrence, CalendarEvent edited,
    {bool ruleChanged = false}) {
  final event = occurrence.event;
  // A new rule applies whatever the day. A Google instance does not know its
  // series: the writer checks it.
  final follows =
      ruleChanged || !event.isRecurring || seriesCanFollow(event, occurrence.start, edited);
  return [
    // A rule belongs to several occurrences.
    if (!ruleChanged) RecurrenceScope.thisEvent,
    // From the first occurrence on, this is the whole series.
    if (follows || occurrence.start != event.start) RecurrenceScope.thisAndFollowing,
    if (follows) RecurrenceScope.all,
  ];
}

/// Asks which occurrences of a recurring event an action applies to.
Future<RecurrenceScope?> askRecurrenceScope(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  List<RecurrenceScope> options = RecurrenceScope.values,
}) {
  var selected = options.first;
  return showDialog<RecurrenceScope>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final l10n = context.l10n;
        String label(RecurrenceScope s) => switch (s) {
              RecurrenceScope.thisEvent => l10n.scopeThis,
              RecurrenceScope.thisAndFollowing => l10n.scopeFollowing,
              RecurrenceScope.all => l10n.scopeAll,
            };
        return AlertDialog(
          // Large fonts and small screens.
          scrollable: true,
          title: Text(title),
          contentPadding: const EdgeInsets.only(top: 12, bottom: 8),
          content: RadioGroup<RecurrenceScope>(
            groupValue: selected,
            onChanged: (v) => setState(() => selected = v!),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final o in options)
                  RadioListTile<RecurrenceScope>(value: o, title: Text(label(o))),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.cancel)),
            TextButton(
                onPressed: () => Navigator.pop(context, selected),
                child: Text(confirmLabel)),
          ],
        );
      },
    ),
  );
}
