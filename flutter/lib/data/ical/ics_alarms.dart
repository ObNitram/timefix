/// Reminders of an event as iCalendar alarms (`VALARM`).
library;

import '../../domain/reminders.dart';
import 'ics_dates.dart';
import 'ics_document.dart';

/// The reminder an alarm stands for, or null for those the app cannot
/// represent: e-mails, no usable trigger, more than 4 weeks… Alarms written
/// by other clients become standard notifications. [length] is the duration of
/// the event.
Reminder? reminderOf(
  IcsComponent alarm, {
  required DateTime start,
  required Duration length,
  required bool recurring,
  required IcsDateReader dates,
}) {
  final action = alarm.property('ACTION')?.value.trim().toUpperCase();
  if (action != 'DISPLAY' && action != 'AUDIO') return null;
  final trigger = alarm.property('TRIGGER');
  if (trigger == null) return null;

  final int minutesBefore;
  if (isAbsoluteTrigger(trigger)) {
    // An absolute trigger fires once: it cannot be a per-occurrence delay.
    if (recurring) return null;
    final at = dates.read(trigger)?.value;
    if (at == null) return null;
    minutesBefore = start.difference(at).inMinutes;
  } else {
    final offset = parseIcsDuration(trigger.value);
    if (offset == null) return null;
    final relatedToEnd = trigger.param('RELATED')?.toUpperCase() == 'END';
    minutesBefore = -(relatedToEnd ? length + offset : offset).inMinutes;
  }
  if (minutesBefore.abs() > maxReminderMinutes) return null;
  final type = ReminderType.fromIcs(alarm.property('X-TIMEFIX-REMINDER-TYPE')?.value);
  return Reminder(minutesBefore, type ?? ReminderType.push);
}

bool isAbsoluteTrigger(IcsProperty trigger) => trigger.param('VALUE')?.toUpperCase() == 'DATE-TIME';

/// An alarm understood by any client (DISPLAY, or AUDIO for alarms), with the
/// TimeFix type in an extension property.
IcsComponent alarmFor(Reminder r, String title) => IcsComponent.ofLines('VALARM', [
      'ACTION:${r.type == ReminderType.alarm ? 'AUDIO' : 'DISPLAY'}',
      triggerLine(r.minutesBefore),
      'DESCRIPTION:${escapeText(title.isEmpty ? 'Reminder' : title)}',
      'X-TIMEFIX-REMINDER-TYPE:${r.type.icsValue}',
    ]);

/// RFC 5545 duration relative to the start: "-PT10M", "-P1D", "PT9H".
String triggerLine(int minutesBefore) {
  if (minutesBefore == 0) return 'TRIGGER:PT0S';
  final sign = minutesBefore > 0 ? '-' : '';
  final m = minutesBefore.abs();
  final duration = m % (24 * 60) == 0
      ? 'P${m ~/ (24 * 60)}D'
      : m % 60 == 0
          ? 'PT${m ~/ 60}H'
          : 'PT${m}M';
  return 'TRIGGER:$sign$duration';
}
