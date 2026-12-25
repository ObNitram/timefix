import 'package:flutter/material.dart';

import '../domain/models.dart';
import 'event/event_details_screen.dart';
import 'event/event_editor_screen.dart';

Future<void> openEventDetails(BuildContext context, EventOccurrence occurrence) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => EventDetailsScreen(occurrence: occurrence),
    ));

/// Opens the editor. True when something was saved.
Future<bool?> openEventEditor(
  BuildContext context, {
  EventOccurrence? occurrence,
  DateTime? start,
  DateTime? end,
  bool allDay = false,
}) =>
    Navigator.of(context).push(MaterialPageRoute<bool>(
      fullscreenDialog: true,
      builder: (_) => EventEditorScreen(
        occurrence: occurrence,
        initialStart: start,
        initialEnd: end,
        initialAllDay: allDay,
      ),
    ));
