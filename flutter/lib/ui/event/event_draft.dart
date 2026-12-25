import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/painting.dart' show Color;

import '../../core/time_zone.dart';
import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import '../../domain/recurrence_form.dart';
import '../../domain/reminders.dart';
import '../../domain/series_edit.dart';
import '../../domain/wall_clock.dart';
import 'event_times.dart';

/// What the editor shows: every field the user can change.
class EventDraft {
  const EventDraft({
    this.title = '',
    this.location = '',
    this.description = '',
    required this.times,
    this.rrule,
    this.rdates = const [],
    this.calendarId,
    this.color,
    this.reminders = const [],
  });

  /// The fields of an existing [occurrence].
  factory EventDraft.of(EventOccurrence occurrence) {
    final e = occurrence.event;
    final times = EventTimes.of(occurrence);
    return EventDraft(
      title: e.title,
      location: e.location ?? '',
      description: e.description ?? '',
      times: times,
      rrule: e.rrule == null
          ? null
          : ruleWithSameLastDay(e.rrule!,
              oldStart: times.start, oldAllDay: e.allDay, oldZone: times.zone, allDay: true),
      rdates: e.rdates,
      calendarId: e.calendarId,
      color: e.color,
      reminders: e.reminders,
    );
  }

  final String title;
  final String location;
  final String description;
  final EventTimes times;

  /// Recurrence rule. Its UNTIL is always a date here: the user picks a day,
  /// and the event can still become all-day or change time zone. [toEvent]
  /// gives it the type the event needs.
  final String? rrule;

  /// Occurrences added by hand to an existing series, kept as long as its
  /// recurrence is not changed.
  final List<DateTime> rdates;

  /// Null until the user picks a calendar for a new event.
  final String? calendarId;
  final Color? color;
  final List<Reminder> reminders;

  bool get repeats => rrule != null || rdates.isNotEmpty;

  EventDraft copyWith({
    String? title,
    String? location,
    String? description,
    EventTimes? times,
    String? calendarId,
    List<Reminder>? reminders,
  }) =>
      EventDraft(
        title: title ?? this.title,
        location: location ?? this.location,
        description: description ?? this.description,
        times: times ?? this.times,
        rrule: rrule,
        rdates: rdates,
        calendarId: calendarId ?? this.calendarId,
        color: color,
        reminders: reminders ?? this.reminders,
      );

  EventDraft withColor(Color? color) => EventDraft(
        title: title,
        location: location,
        description: description,
        times: times,
        rrule: rrule,
        rdates: rdates,
        calendarId: calendarId,
        color: color,
        reminders: reminders,
      );

  /// A new [rule] (null: does not repeat). The event moves to the first day
  /// the rule applies to.
  EventDraft withRule(String? rule) => EventDraft(
        title: title,
        location: location,
        description: description,
        times: rule == null ? times : times.withStartDate(firstDayOfRule(rule, times.start)),
        rrule: rule,
        calendarId: calendarId,
        color: color,
        reminders: reminders,
      );

  /// This occurrence of a Google [series], which only the series knows the rule
  /// of.
  EventDraft withSeries(CalendarEvent series) => series.rrule == null
      ? this
      : EventDraft(
          title: title,
          location: location,
          description: description,
          times: times,
          rrule: ruleWithSameLastDay(series.rrule!,
              oldStart: times.start,
              oldAllDay: series.allDay,
              oldZone: zoneNamed(series.timeZone),
              allDay: true),
          rdates: rdates,
          calendarId: calendarId,
          color: color,
          reminders: reminders,
        );

  /// The dates were changed. A rule chosen in the editor follows them ("every
  /// Monday" moved to a Tuesday), but not its end, which is a date the user
  /// picked. The rule [stored] with the event follows on save, for the
  /// occurrences the change applies to.
  EventDraft withTimes(EventTimes value, {String? stored}) {
    final rule = rrule;
    if (rule == null || rule == stored) return copyWith(times: value);
    return EventDraft(
      title: title,
      location: location,
      description: description,
      times: value,
      rrule: _movedKeepingUntil(rule, times.start, value.start),
      rdates: rdates,
      calendarId: calendarId,
      color: color,
      reminders: reminders,
    );
  }

  static String _movedKeepingUntil(String rule, DateTime from, DateTime to) {
    final parts = parseRrule(rule).parts;
    final until = parts['UNTIL'];
    final endless = [
      for (final e in parts.entries)
        if (e.key != 'UNTIL') '${e.key}=${e.value}',
    ].join(';');
    final moved = rruleMovedBy(endless, from, to);
    return until == null ? moved : '$moved;UNTIL=$until';
  }

  /// This draft made from [base], applied to another version [onto] of the
  /// event: only the fields the user changed replace those of [onto].
  EventDraft rebase({required EventDraft base, required EventDraft onto}) {
    final ruleChanged = rrule != base.rrule || !listEquals(rdates, base.rdates);
    return EventDraft(
      title: title == base.title ? onto.title : title,
      location: location == base.location ? onto.location : location,
      description: description == base.description ? onto.description : description,
      times: times == base.times ? onto.times : times,
      rrule: ruleChanged ? rrule : onto.rrule,
      rdates: ruleChanged ? rdates : onto.rdates,
      calendarId: calendarId == base.calendarId ? onto.calendarId : calendarId,
      color: color == base.color ? onto.color : color,
      reminders: listEquals(reminders, base.reminders) ? onto.reminders : reminders,
    );
  }

  /// The event to save: a new one called [newId], or the new version of
  /// [occurrence], whose identity and other properties are kept. For an
  /// occurrence of a Google series, whose rule was [seriesRule], the rule is
  /// null when it was not changed and empty when it does not repeat any more.
  CalendarEvent toEvent({
    required String calendarId,
    required String newId,
    EventOccurrence? occurrence,
    String? seriesRule,
  }) {
    final original = occurrence?.event;
    final stored = occurrence == null ? null : EventDraft.of(occurrence);
    final (:start, :end) = times.toEvent();
    final isGoogleInstance = original?.recurringRemoteId != null;
    // One occurrence of a series edited alone has no rule of its own.
    final isInstance = isGoogleInstance ? rrule == seriesRule : original?.recurrenceId != null;
    final sameZone = stored != null && stored.times.zoneName == times.zoneName;

    String? rule;
    if (rrule == null && isGoogleInstance && !isInstance) {
      rule = '';
    } else if (rrule != null && !isInstance) {
      if (sameZone && rrule == stored.rrule && times.allDay == original!.allDay) {
        rule = original.rrule;
      } else {
        rule = ruleWithSameLastDay(rrule!,
            oldStart: times.start, oldAllDay: true, allDay: times.allDay, zone: times.zone);
        // Its UNTIL was rewritten: it no longer is the rule of the series,
        // which would have followed the move by itself.
        if (rrule == stored?.rrule && rule != original!.rrule) {
          rule = _movedKeepingUntil(rule, stored!.times.start, times.start);
        }
      }
    }
    final becomesSeries = rule != null && !isGoogleInstance && !(original?.isRecurring ?? false);
    return CalendarEvent(
      id: original?.id ?? newId,
      calendarId: calendarId,
      title: title.trim(),
      start: start,
      end: end,
      allDay: times.allDay,
      description: description.trim().isEmpty ? null : description.trim(),
      location: location.trim().isEmpty ? null : location.trim(),
      // The days of a series are computed in its zone: a new one needs the
      // zone its times were entered in.
      timeZone: sameZone && !becomesSeries ? original!.timeZone : times.zoneName ?? deviceTimeZoneName,
      rrule: rule,
      exdates: original?.exdates ?? const [],
      rdates: isInstance ? const [] : rdates,
      color: color,
      remoteId: original?.remoteId,
      recurringRemoteId: original?.recurringRemoteId,
      href: original?.href,
      etag: original?.etag,
      recurrenceId: original?.recurrenceId,
      recurrenceIdIsDate: original?.recurrenceIdIsDate,
      reminders: reminders,
      extraAlarms: original?.extraAlarms ?? const [],
      attendees: original?.attendees ?? const [],
      selfResponse: original?.selfResponse,
      updatedAt: original?.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EventDraft &&
      other.title == title &&
      other.location == location &&
      other.description == description &&
      other.times == times &&
      other.rrule == rrule &&
      listEquals(other.rdates, rdates) &&
      other.calendarId == calendarId &&
      other.color == color &&
      listEquals(other.reminders, reminders);

  @override
  int get hashCode => Object.hash(title, location, description, times, rrule, calendarId, color,
      Object.hashAll(rdates), Object.hashAll(reminders));
}
