import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:timefix/l10n/generated/app_localizations.dart';
import 'package:timefix/ui/format.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(() async {
    tzdata.initializeTimeZones();
    await initializeDateFormatting();
  });

  final fr = lookupAppLocalizations(const Locale('fr'));
  final en = lookupAppLocalizations(const Locale('en'));

  // Tuesday, the third of its month.
  final start = DateTime.utc(2026, 7, 21, 14, 30);

  test('rules are described in French and in English', () {
    for (final (rule, french, english) in [
      ('FREQ=DAILY', 'Tous les jours', 'Every day'),
      ('FREQ=DAILY;INTERVAL=3', 'Tous les 3 jours', 'Every 3 days'),
      ('FREQ=WEEKLY', 'Toutes les semaines le mardi', 'Every week on Tuesday'),
      // The day of the rule, not the one of the event.
      ('FREQ=WEEKLY;BYDAY=MO', 'Toutes les semaines le lundi', 'Every week on Monday'),
      (
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=TH,TU',
        'Toutes les 2 semaines le mardi et le jeudi',
        'Every 2 weeks on Tuesday and Thursday'
      ),
      (
        'FREQ=WEEKLY;BYDAY=MO,WE,FR;WKST=MO',
        'Toutes les semaines le lundi, le mercredi et le vendredi',
        'Every week on Monday, Wednesday and Friday'
      ),
      (
        'FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR',
        'Tous les jours de la semaine (du lundi au vendredi)',
        'Every weekday (Monday to Friday)'
      ),
      ('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR,SA,SU', 'Tous les jours', 'Every day'),
      ('FREQ=MONTHLY', 'Tous les mois le 21', 'Every month on day 21'),
      ('FREQ=MONTHLY;BYMONTHDAY=1,15', 'Tous les mois le 1er et le 15', 'Every month on day 1 and day 15'),
      ('FREQ=MONTHLY;BYMONTHDAY=-1', 'Tous les mois le dernier jour', 'Every month on the last day'),
      (
        'FREQ=MONTHLY;INTERVAL=2;BYDAY=3TU',
        'Tous les 2 mois le troisième mardi',
        'Every 2 months on the third Tuesday'
      ),
      ('FREQ=MONTHLY;BYDAY=-1FR', 'Tous les mois le dernier vendredi', 'Every month on the last Friday'),
      (
        'FREQ=MONTHLY;BYDAY=-2FR',
        "Tous les mois l'avant-dernier vendredi",
        'Every month on the second-to-last Friday'
      ),
      ('FREQ=MONTHLY;BYDAY=TU;BYSETPOS=2', 'Tous les mois le deuxième mardi', 'Every month on the second Tuesday'),
      (
        'FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1',
        'Tous les mois le dernier jour ouvré',
        'Every month on the last weekday'
      ),
      ('FREQ=YEARLY', 'Tous les ans le 21 juillet', 'Every year on July 21'),
      ('FREQ=YEARLY;BYMONTH=5;BYMONTHDAY=1', 'Tous les ans le 1er mai', 'Every year on May 1'),
      (
        'FREQ=YEARLY;BYMONTH=11;BYDAY=4TH',
        'Tous les ans le quatrième jeudi de novembre',
        'Every year on the fourth Thursday of November'
      ),
      (
        'FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU',
        "Tous les ans le dernier dimanche d'octobre",
        'Every year on the last Sunday of October'
      ),
      ('FREQ=DAILY;COUNT=5', 'Tous les jours, 5 fois', 'Every day, 5 times'),
      ('FREQ=DAILY;COUNT=1', 'Tous les jours, 1 fois', 'Every day, once'),
    ]) {
      expect(describeRule(fr, rule, start), french, reason: rule);
      expect(describeRule(en, rule, start), english, reason: rule);
    }
  });

  test('what cannot be put in words is said to be custom', () {
    for (final (rule, french) in [
      ('FREQ=MONTHLY;BYDAY=TU;BYMONTHDAY=13', 'Personnalisé (tous les mois)'),
      ('FREQ=MONTHLY;BYDAY=TU', 'Personnalisé (tous les mois)'),
      ('FREQ=MONTHLY;BYMONTH=1,2', 'Personnalisé (tous les mois)'),
      ('FREQ=YEARLY;BYWEEKNO=20', 'Personnalisé (tous les ans)'),
      ('FREQ=YEARLY;BYMONTHDAY=21', 'Personnalisé (tous les ans)'),
      ('FREQ=DAILY;INTERVAL=2;BYDAY=MO', 'Personnalisé (tous les 2 jours)'),
      ('FREQ=WEEKLY;BYDAY=TU;BYHOUR=8,20', 'Personnalisé (toutes les semaines)'),
      ('FREQ=HOURLY;INTERVAL=6', 'Répétition personnalisée'),
      ('nonsense', 'Répétition personnalisée'),
    ]) {
      expect(describeRule(fr, rule, start), french, reason: rule);
    }
    expect(describeRule(en, 'FREQ=YEARLY;BYWEEKNO=20', start), 'Custom (every year)');
  });

  test('the end is the last possible day in the zone of the event', () {
    final paris = tz.getLocation('Europe/Paris'), newYork = tz.getLocation('America/New_York');
    // End of July 31 in New York: already August in Paris and in UTC.
    const endOfDay = 'FREQ=DAILY;UNTIL=20260801T035959Z';
    expect(describeRule(fr, endOfDay, start, zone: newYork), "Tous les jours, jusqu'au 31 juil. 2026");
    // Cut one second before the occurrence of July 28 at 14:30.
    const cut = 'FREQ=DAILY;UNTIL=20260728T122959Z';
    expect(describeRule(fr, cut, start, zone: paris), "Tous les jours, jusqu'au 27 juil. 2026");
    expect(describeRule(en, 'FREQ=DAILY;UNTIL=20260731', start, allDay: true), 'Every day, until Jul 31, 2026');
  });
}
