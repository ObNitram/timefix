import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/colors.dart';
import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../format.dart';
import '../layout/lane_layout.dart';

/// How an event is drawn in all the views: filled with its color, paler once
/// it is over, only outlined and struck through when it was declined.
class EventLook {
  const EventLook._({
    required this.background,
    required this.foreground,
    required this.outline,
    required this.declined,
    required this.pending,
  });

  final Color background;

  /// Readable on [background] at any size.
  final Color foreground;
  final Color? outline;
  final bool declined;

  /// A change of the event was not sent to the server yet.
  final bool pending;

  static EventLook watch(BuildContext context, WidgetRef ref, EventOccurrence o) {
    final surface = Theme.of(context).colorScheme.surface;
    final color = o.color.withValues(alpha: 1);
    final over = ref.watch(currentMinuteProvider.select((now) => !o.end.isAfter(now)));
    final declined = o.event.isDeclined;
    final shown = over ? Color.alphaBlend(color.withValues(alpha: 0.45), surface) : color;
    final background = declined ? surface : shown;
    return EventLook._(
      background: background,
      foreground: onColor(background),
      outline: declined ? shown : null,
      declined: declined,
      pending: ref.watch(pendingChangesProvider
          .select((changes) => changes.value?.eventIds.contains(o.event.id) ?? false)),
    );
  }

  ShapeBorder shape(BorderRadius radius) => RoundedRectangleBorder(
        borderRadius: radius,
        side: outline == null ? BorderSide.none : BorderSide(color: outline!, width: 1.5),
      );

  TextStyle text(double size, {FontWeight weight = FontWeight.w400}) => TextStyle(
        color: foreground,
        fontSize: size,
        fontWeight: weight,
        decoration: declined ? TextDecoration.lineThrough : null,
        decorationColor: foreground,
      );
}

/// Corners of an event bar: square on the side where the event goes on.
BorderRadius barRadius(LaneItem item, double radius) => BorderRadius.horizontal(
      left: Radius.circular(item.continuesBefore ? 0 : radius),
      right: Radius.circular(item.continuesAfter ? 0 : radius),
    );

/// Shown on an event whose last change is still on this device only.
class NotSyncedMark extends StatelessWidget {
  const NotSyncedMark({super.key, required this.color, this.size = 12});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: context.l10n.notSynced,
        child: Icon(Icons.cloud_off_outlined, size: size, color: color),
      );
}

/// "Conference (day 2/3)" for an event of several days listed under [day].
String eventTitleOn(BuildContext context, EventOccurrence o, DateTime? day) {
  final title = eventTitle(context, o.event);
  if (day == null || !o.isMultiDayOrAllDay) return title;
  final total = daysBetween(o.start, o.end.subtract(const Duration(microseconds: 1))) + 1;
  if (total < 2) return title;
  return context.l10n.dayOfEvent(title, daysBetween(o.start, day) + 1, total);
}

/// Date read out by screen readers: "mardi 10 novembre".
String spokenDate(BuildContext context, DateTime day) =>
    DateFormat.MMMMEEEEd(context.localeName).format(day);

/// Everything a screen reader says about an event, on one line: nothing else
/// tells its day, its end or its calendar.
String eventSemanticLabel(BuildContext context, WidgetRef ref, EventOccurrence o, {DateTime? day}) {
  final l10n = context.l10n;
  final calendar = ref.watch(calendarsByIdProvider.select((c) => c[o.event.calendarId]?.name));
  final pending = ref.watch(pendingChangesProvider
      .select((changes) => changes.value?.eventIds.contains(o.event.id) ?? false));
  return [
    eventTitleOn(context, o, day ?? o.start),
    spokenDate(context, day ?? o.start),
    formatOccurrenceTime(context, o, day: day),
    ?calendar,
    if (o.event.isDeclined) l10n.declinedEvent,
    if (pending) l10n.notSynced,
  ].join(', ');
}
