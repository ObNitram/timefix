// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get appTitle => 'TimeFix';

  @override
  String get viewSchedule => 'Planning';

  @override
  String get viewWeek => 'Semaine';

  @override
  String get viewMonth => 'Mois';

  @override
  String get today => 'Aujourd\'hui';

  @override
  String get search => 'Rechercher';

  @override
  String get searchHint => 'Rechercher des événements';

  @override
  String get noResults => 'Aucun résultat';

  @override
  String get settings => 'Paramètres';

  @override
  String get refresh => 'Actualiser';

  @override
  String get addCalendar => 'Ajouter un calendrier';

  @override
  String get calendars => 'Calendriers';

  @override
  String get myCalendar => 'Mon calendrier';

  @override
  String get noTitle => '(Sans titre)';

  @override
  String get allDay => 'Toute la journée';

  @override
  String get addTitle => 'Ajouter un titre';

  @override
  String get save => 'Enregistrer';

  @override
  String get cancel => 'Annuler';

  @override
  String get delete => 'Supprimer';

  @override
  String get edit => 'Modifier';

  @override
  String get close => 'Fermer';

  @override
  String get ok => 'OK';

  @override
  String get discardChangesTitle => 'Abandonner les modifications ?';

  @override
  String get discard => 'Abandonner';

  @override
  String get deleteEventTitle => 'Supprimer cet événement ?';

  @override
  String get deleteRecurringTitle => 'Supprimer l\'événement périodique';

  @override
  String get editRecurringTitle => 'Modifier l\'événement périodique';

  @override
  String get scopeThis => 'Cet événement';

  @override
  String get scopeFollowing => 'Cet événement et les suivants';

  @override
  String get scopeAll => 'Tous les événements';

  @override
  String get addLocation => 'Ajouter un lieu';

  @override
  String get addDescription => 'Ajouter une description';

  @override
  String get calendar => 'Calendrier';

  @override
  String get defaultColor => 'Couleur par défaut';

  @override
  String get color => 'Couleur';

  @override
  String get repeatNone => 'Ne se répète pas';

  @override
  String get repeatDaily => 'Tous les jours';

  @override
  String get repeatWeekdays =>
      'Tous les jours de la semaine (du lundi au vendredi)';

  @override
  String get repeatCustom => 'Répétition personnalisée';

  @override
  String repeatEveryNDays(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Tous les $countString jours',
      one: 'Tous les jours',
    );
    return '$_temp0';
  }

  @override
  String repeatEveryNWeeks(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Toutes les $countString semaines',
      one: 'Toutes les semaines',
    );
    return '$_temp0';
  }

  @override
  String repeatEveryNMonths(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Tous les $countString mois',
      one: 'Tous les mois',
    );
    return '$_temp0';
  }

  @override
  String repeatEveryNYears(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Tous les $countString ans',
      one: 'Tous les ans',
    );
    return '$_temp0';
  }

  @override
  String repeatOnDays(String base, String days) {
    return '$base $days';
  }

  @override
  String repeatUntil(String base, String date) {
    return '$base, jusqu\'au $date';
  }

  @override
  String repeatCount(String base, int count) {
    return '$base, $count fois';
  }

  @override
  String get nothingPlanned =>
      'Rien de prévu. Touchez pour créer un événement.';

  @override
  String moreEvents(int count) {
    return '+$count';
  }

  @override
  String get readOnlyCalendar => 'Calendrier en lecture seule';

  @override
  String get sourceIcal => 'S\'abonner via une URL iCal';

  @override
  String get sourceIcalSubtitle =>
      'Lien .ics ou webcal:// (Google, Outlook, iCloud…)';

  @override
  String get sourceGoogle => 'Compte Google';

  @override
  String get sourceGoogleSubtitle =>
      'Synchroniser et modifier vos agendas Google';

  @override
  String get sourceLocal => 'Nouveau calendrier local';

  @override
  String get sourceLocalSubtitle => 'Stocké uniquement sur cet appareil';

  @override
  String get icalUrl => 'URL du calendrier';

  @override
  String get icalUrlHint => 'https://… ou webcal://…';

  @override
  String get nameOptional => 'Nom (facultatif)';

  @override
  String get name => 'Nom';

  @override
  String get subscribe => 'S\'abonner';

  @override
  String get create => 'Créer';

  @override
  String get invalidUrl => 'URL invalide';

  @override
  String get requiredField => 'Champ obligatoire';

  @override
  String get googleSingleAccountNote =>
      'Un seul compte Google peut être connecté à la fois sur cette version.';

  @override
  String get calendarAdded => 'Calendrier ajouté';

  @override
  String get manageCalendars => 'Gérer les calendriers';

  @override
  String lastSync(String date) {
    return 'Dernière synchro : $date';
  }

  @override
  String get neverSynced => 'Jamais synchronisé';

  @override
  String get syncNow => 'Synchroniser';

  @override
  String get removeSource => 'Supprimer la source';

  @override
  String removeSourceConfirm(String name) {
    return 'Supprimer « $name » et tous ses événements de cet appareil ?';
  }

  @override
  String get deleteCalendar => 'Supprimer le calendrier';

  @override
  String deleteCalendarConfirm(String name) {
    return 'Supprimer « $name » et tous ses événements ?';
  }

  @override
  String get rename => 'Renommer';

  @override
  String get general => 'Général';

  @override
  String get firstDayOfWeek => 'Premier jour de la semaine';

  @override
  String get localeDefault => 'Selon la langue';

  @override
  String get theme => 'Thème';

  @override
  String get themeSystem => 'Par défaut du système';

  @override
  String get themeLight => 'Clair';

  @override
  String get themeDark => 'Sombre';

  @override
  String get defaultDuration => 'Durée par défaut des événements';

  @override
  String minutes(int count) {
    return '$count minutes';
  }

  @override
  String get syncing => 'Synchronisation…';

  @override
  String syncFailed(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Échec de la synchronisation de $countString sources',
      one: 'Échec de la synchronisation d\'une source',
    );
    return '$_temp0';
  }

  @override
  String get eventDeleted => 'Événement supprimé';

  @override
  String get sourceTypeLocal => 'Sur cet appareil';

  @override
  String get sourceTypeIcal => 'Abonnement iCal';

  @override
  String get noWritableCalendar =>
      'Aucun calendrier modifiable. Connectez votre serveur TimeFix, un compte Google, ou créez un calendrier sur cet appareil.';

  @override
  String get seriesInstanceNote =>
      'Seule cette occurrence de la série sera modifiée.';

  @override
  String get openMenu => 'Ouvrir le menu';

  @override
  String get goToToday => 'Aller à aujourd\'hui';

  @override
  String get newEvent => 'Nouvel événement';

  @override
  String get about => 'À propos';

  @override
  String get colorTomato => 'Tomate';

  @override
  String get colorFlamingo => 'Flamant';

  @override
  String get colorTangerine => 'Mandarine';

  @override
  String get colorBanana => 'Banane';

  @override
  String get colorSage => 'Sauge';

  @override
  String get colorBasil => 'Basilic';

  @override
  String get colorPeacock => 'Paon';

  @override
  String get colorBlueberry => 'Myrtille';

  @override
  String get colorLavender => 'Lavande';

  @override
  String get colorGrape => 'Raisin';

  @override
  String get colorGraphite => 'Graphite';

  @override
  String get repeat => 'Répétition';

  @override
  String get googleReconnect => 'Reconnexion à Google nécessaire';

  @override
  String get sourceCalDav => 'Serveur TimeFix ou CalDAV';

  @override
  String get sourceCalDavSubtitle =>
      'Votre serveur TimeFix, ou un autre serveur CalDAV compatible';

  @override
  String get serverUrl => 'Adresse du serveur';

  @override
  String get serverUrlHint => 'https://cal.exemple.fr';

  @override
  String get username => 'Identifiant';

  @override
  String get password => 'Mot de passe';

  @override
  String get connect => 'Se connecter';

  @override
  String get caldavAuthError => 'Identifiant ou mot de passe incorrect';

  @override
  String googleAccountLimitError(String email) {
    return 'Un seul compte Google à la fois : retirez d\'abord $email.';
  }

  @override
  String googleAccountMismatchError(String actual, String expected) {
    return 'Google est connecté avec $actual au lieu de $expected. Reconnectez $expected ou retirez ce compte.';
  }

  @override
  String get newCalendar => 'Nouveau calendrier';

  @override
  String get passwordUpdated => 'Mot de passe mis à jour';

  @override
  String get conflictError =>
      'Cet événement a été modifié ailleurs. Les données ont été actualisées : réessayez.';

  @override
  String get caldavHelp =>
      'Pour un serveur TimeFix, utilisez l\'adresse du serveur (ex. https://cal.exemple.fr) et le compte créé par l\'administrateur.';

  @override
  String get account => 'Compte';

  @override
  String get reminders => 'Rappels';

  @override
  String get addReminder => 'Ajouter un rappel';

  @override
  String get reminderTypePush => 'Notification';

  @override
  String get reminderTypeFullScreen => 'Plein écran';

  @override
  String get reminderTypeAlarm => 'Alarme';

  @override
  String get reminderAtStart => 'Au moment de l\'événement';

  @override
  String reminderMinutesBefore(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString minutes avant',
      one: '1 minute avant',
    );
    return '$_temp0';
  }

  @override
  String reminderHoursBefore(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString heures avant',
      one: '1 heure avant',
    );
    return '$_temp0';
  }

  @override
  String reminderDaysBefore(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString jours avant',
      one: '1 jour avant',
    );
    return '$_temp0';
  }

  @override
  String reminderWeeksBefore(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString semaines avant',
      one: '1 semaine avant',
    );
    return '$_temp0';
  }

  @override
  String reminderHoursMinutesBefore(int hours, int minutes) {
    return '$hours h $minutes min avant';
  }

  @override
  String reminderMinutesAfter(int count) {
    return '$count min après le début';
  }

  @override
  String reminderSameDayAt(String time) {
    return 'Le jour même à $time';
  }

  @override
  String reminderDayBeforeAt(String time) {
    return 'La veille à $time';
  }

  @override
  String reminderDaysBeforeAt(int count, String time) {
    return '$count jours avant à $time';
  }

  @override
  String get reminderCustom => 'Personnalisé…';

  @override
  String get reminderCustomTitle => 'Rappel personnalisé';

  @override
  String get myPresets => 'Mes presets';

  @override
  String get unitMinutes => 'minutes';

  @override
  String get unitHours => 'heures';

  @override
  String get unitDays => 'jours';

  @override
  String get unitWeeks => 'semaines';

  @override
  String get daysBefore => 'Jours avant';

  @override
  String get fullScreenIosNote =>
      'Sur iPhone : notification urgente, sans plein écran.';

  @override
  String get alarmIosNote =>
      'Sur iPhone : alarme système à partir d\'iOS 26, notification urgente avant.';

  @override
  String get defaultReminders => 'Rappels par défaut';

  @override
  String get defaultRemindersTimed => 'Événements';

  @override
  String get defaultRemindersAllDay => 'Événements sur la journée';

  @override
  String get noReminders => 'Aucun rappel';

  @override
  String get newPreset => 'Nouveau preset';

  @override
  String get editPreset => 'Modifier le preset';

  @override
  String get deletePreset => 'Supprimer le preset';

  @override
  String get presetForAllDay => 'Pour les événements sur la journée';

  @override
  String get presetsHint =>
      'Vos presets apparaissent quand vous ajoutez un rappel à un événement.';

  @override
  String get alarmSection => 'Alarme';

  @override
  String get alarmSound => 'Sonnerie';

  @override
  String get soundSystem => 'Sonnerie d\'alarme du téléphone';

  @override
  String get soundClassic => 'Classique';

  @override
  String get soundDigital => 'Numérique';

  @override
  String get soundGentle => 'Douce';

  @override
  String get snoozeDuration => 'Répétition (snooze)';

  @override
  String get autoStop => 'Arrêt automatique après';

  @override
  String get vibration => 'Vibration';

  @override
  String get permissions => 'Autorisations';

  @override
  String get permissionNotifications => 'Notifications';

  @override
  String get permissionExactAlarms => 'Alarmes et rappels à l\'heure exacte';

  @override
  String get permissionFullScreen => 'Notifications plein écran';

  @override
  String get permissionAlarmKit => 'Alarmes (iOS 26 et plus)';

  @override
  String get permissionGranted => 'Autorisé';

  @override
  String get permissionDenied => 'Non autorisé';

  @override
  String get grant => 'Autoriser';

  @override
  String get testSection => 'Tester';

  @override
  String get testPush => 'Tester une notification';

  @override
  String get testFullScreen => 'Tester le plein écran';

  @override
  String get testAlarm => 'Tester l\'alarme';

  @override
  String get testScheduled =>
      'Déclenchement dans 5 secondes. Verrouillez l\'écran pour voir le rendu réel.';

  @override
  String get testEventTitle => 'Test TimeFix';

  @override
  String get alarmStop => 'Arrêter';

  @override
  String alarmSnooze(int minutes) {
    return 'Répéter ($minutes min)';
  }

  @override
  String get alarmDismiss => 'Fermer';

  @override
  String get openEvent => 'Ouvrir l\'événement';

  @override
  String get channelPush => 'Rappels';

  @override
  String get channelPushDescription => 'Notifications de rappel des événements';

  @override
  String get channelFullScreen => 'Rappels plein écran';

  @override
  String get channelFullScreenDescription => 'Rappels affichés en plein écran';

  @override
  String get channelAlarm => 'Alarmes';

  @override
  String get channelAlarmDescription => 'Rappels qui sonnent comme un réveil';

  @override
  String get notificationStartsNow => 'Commence maintenant';

  @override
  String get remindersDeviceOnly =>
      'Rappels enregistrés sur cet appareil uniquement.';

  @override
  String get deviceRemindersScopeTitle =>
      'Appliquer les rappels de cet appareil à';

  @override
  String get alarmSnoozeShort => 'Répéter';

  @override
  String get notificationPermissionHint =>
      'Autorisez les notifications pour recevoir vos rappels.';

  @override
  String get fullScreenPermissionHint =>
      'Les rappels plein écran et les alarmes ont besoin d\'une autorisation pour s\'afficher sur l\'écran verrouillé.';

  @override
  String get remindersSentinel =>
      'Ouvrez TimeFix pour programmer vos prochains rappels.';

  @override
  String get repeatSeries => 'Fait partie d\'une série';

  @override
  String insecureUrlError(String host) {
    return '$host n\'est pas sur votre réseau local. Utilisez une adresse https:// pour protéger votre mot de passe.';
  }

  @override
  String serverRedirectError(String url) {
    return 'Ce serveur renvoie vers $url. Si vous faites confiance à cette adresse, saisissez-la directement.';
  }

  @override
  String passwordRejectedError(String reason) {
    return 'Le serveur refuse ce nouveau mot de passe. $reason';
  }

  @override
  String repeatDayItem(String weekday) {
    return 'le $weekday';
  }

  @override
  String repeatMonthDayItem(num day) {
    final intl.NumberFormat dayNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String dayString = dayNumberFormat.format(day);

    String _temp0 = intl.Intl.pluralLogic(
      day,
      locale: localeName,
      other: 'le $dayString',
      one: 'le 1er',
    );
    return '$_temp0';
  }

  @override
  String get repeatLastDayItem => 'le dernier jour';

  @override
  String repeatOrdinal(String position) {
    String _temp0 = intl.Intl.selectLogic(position, {
      '1': 'le premier',
      '2': 'le deuxième',
      '3': 'le troisième',
      '4': 'le quatrième',
      '5': 'le cinquième',
      'm1': 'le dernier',
      'm2': 'l\'avant-dernier',
      'other': '',
    });
    return '$_temp0';
  }

  @override
  String repeatOrdinalDayItem(String position, String weekday) {
    return '$position $weekday';
  }

  @override
  String repeatWorkdayItem(String position) {
    return '$position jour ouvré';
  }

  @override
  String repeatDateItem(num day, String month) {
    final intl.NumberFormat dayNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String dayString = dayNumberFormat.format(day);

    String _temp0 = intl.Intl.pluralLogic(
      day,
      locale: localeName,
      other: 'le $dayString $month',
      one: 'le 1er $month',
    );
    return '$_temp0';
  }

  @override
  String repeatOfMonth(String number, String month) {
    String _temp0 = intl.Intl.selectLogic(number, {
      '4': 'd\'$month',
      '8': 'd\'$month',
      '10': 'd\'$month',
      'other': 'de $month',
    });
    return '$_temp0';
  }

  @override
  String repeatOrdinalDayOfMonthItem(
    String position,
    String weekday,
    String month,
  ) {
    return '$position $weekday $month';
  }

  @override
  String repeatCustomBased(String frequency) {
    return 'Personnalisé ($frequency)';
  }

  @override
  String listAnd(String first, String last) {
    return '$first et $last';
  }

  @override
  String get repeatCustomChoice => 'Personnalisé…';

  @override
  String get customRecurrenceTitle => 'Répétition personnalisée';

  @override
  String customRecurrenceReplaces(String rule) {
    return 'Répétition actuelle : $rule. Elle ne peut pas être modifiée ici, « Terminé » la remplacera.';
  }

  @override
  String get done => 'Terminé';

  @override
  String repeatEvery(String unit) {
    String _temp0 = intl.Intl.selectLogic(unit, {
      'week': 'Répéter toutes les',
      'other': 'Répéter tous les',
    });
    return '$_temp0';
  }

  @override
  String repeatUnitDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'jours',
      one: 'jour',
    );
    return '$_temp0';
  }

  @override
  String repeatUnitWeeks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'semaines',
      one: 'semaine',
    );
    return '$_temp0';
  }

  @override
  String repeatUnitMonths(int count) {
    return 'mois';
  }

  @override
  String repeatUnitYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'ans',
      one: 'an',
    );
    return '$_temp0';
  }

  @override
  String get repeatOnTitle => 'Se répète le';

  @override
  String get repeatEnds => 'Se termine';

  @override
  String get repeatEndsNever => 'Jamais';

  @override
  String get repeatEndsOn => 'Le';

  @override
  String get repeatEndsAfter => 'Après';

  @override
  String repeatOccurrences(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'occurrences',
      one: 'occurrence',
    );
    return '$_temp0';
  }

  @override
  String get timeZoneSearch => 'Rechercher une ville';

  @override
  String get timeZoneDevice => 'Fuseau horaire de l\'appareil';

  @override
  String get endBeforeStart => 'La fin est avant le début.';

  @override
  String get savedOffline =>
      'Enregistré sur cet appareil. L\'envoi se fera plus tard.';

  @override
  String get notSentYet => 'Modification pas encore envoyée au serveur';

  @override
  String get eventDeletedElsewhere => 'Cet événement a été supprimé ailleurs.';

  @override
  String get eventMovedElsewhere => 'Cet événement a été déplacé ailleurs.';

  @override
  String get editorConflict =>
      'Cet événement a été modifié ailleurs entre-temps. Voici sa nouvelle version.';

  @override
  String get editorRestoreChanges => 'Reprendre mes modifications';

  @override
  String get editorSaveAsNew =>
      'Enregistrez pour créer un nouvel événement avec vos modifications.';

  @override
  String guestCount(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString invités',
      one: '1 invité',
    );
    return '$_temp0';
  }

  @override
  String guestsYes(int count) {
    return '$count oui';
  }

  @override
  String guestsNo(int count) {
    return '$count non';
  }

  @override
  String guestsMaybe(int count) {
    return '$count peut-être';
  }

  @override
  String guestsWaiting(int count) {
    return '$count en attente';
  }

  @override
  String guestsShowAll(int count) {
    return 'Voir les $count invités';
  }

  @override
  String get guestOrganizer => 'Organisateur';

  @override
  String get guestYou => 'Vous';

  @override
  String yourAnswer(String answer) {
    return 'Votre réponse : $answer';
  }

  @override
  String get answerYes => 'Oui';

  @override
  String get answerNo => 'Non';

  @override
  String get answerMaybe => 'Peut-être';

  @override
  String get answerWaiting => 'En attente';

  @override
  String get searchPast => 'Passés';

  @override
  String get defaultCalendar => 'Calendrier par défaut';

  @override
  String get defaultCalendarAutomatic => 'Automatique';

  @override
  String defaultCalendarAutomaticNow(String name) {
    return 'Automatique ($name)';
  }

  @override
  String get showDeclined => 'Afficher les événements refusés';

  @override
  String get dynamicColor => 'Couleurs du fond d\'écran';

  @override
  String get dynamicColorSubtitle => 'À partir d\'Android 12';

  @override
  String get addWeekWidget => 'Ajouter le widget à l\'écran d\'accueil';

  @override
  String get addWeekWidgetSubtitle => 'Votre semaine, sous forme de grille';

  @override
  String calendarCount(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString calendriers',
      one: '1 calendrier',
      zero: 'Aucun calendrier',
    );
    return '$_temp0';
  }

  @override
  String appVersion(String version) {
    return 'Version $version';
  }

  @override
  String get licenses => 'Licences';

  @override
  String get showPassword => 'Afficher le mot de passe';

  @override
  String get hidePassword => 'Masquer le mot de passe';

  @override
  String get updateSavedPassword => 'Mettre à jour le mot de passe enregistré';

  @override
  String get updateSavedPasswordSubtitle => 'S\'il a été changé ailleurs';

  @override
  String get updateSavedPasswordHelp =>
      'Saisissez le mot de passe actuel de ce compte. Celui du serveur ne change pas.';

  @override
  String get changeMyPassword => 'Changer mon mot de passe';

  @override
  String get changeMyPasswordSubtitle =>
      'Sur le serveur, pour tous vos appareils';

  @override
  String get changeMyPasswordHelp =>
      'Vos autres appareils demanderont le nouveau mot de passe.';

  @override
  String get currentPassword => 'Mot de passe actuel';

  @override
  String get newPassword => 'Nouveau mot de passe';

  @override
  String get repeatPassword => 'Nouveau mot de passe, encore une fois';

  @override
  String passwordTooShort(int count) {
    return '$count caractères au minimum';
  }

  @override
  String get passwordsDiffer => 'Les deux mots de passe sont différents';

  @override
  String get wrongCurrentPassword => 'Le mot de passe actuel est incorrect';

  @override
  String get passwordChanged => 'Mot de passe changé';

  @override
  String deleteServerCalendarConfirm(String name) {
    return 'Supprimer « $name » et tous ses événements du serveur ? Ils disparaîtront de tous vos appareils, sans retour possible.';
  }

  @override
  String get removeSourceKept => 'Rien ne sera supprimé du compte lui-même.';

  @override
  String removeSourceWaiting(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString modifications pas encore envoyées seront perdues.',
      one: '1 modification pas encore envoyée sera perdue.',
    );
    return '$_temp0';
  }

  @override
  String get connecting => 'Connexion et téléchargement des calendriers…';

  @override
  String get alreadyConnected => 'Ce compte est déjà connecté.';

  @override
  String get alreadySubscribed => 'Vous êtes déjà abonné à ce calendrier';

  @override
  String get insecureUrlWarning =>
      'Avec « http:// », votre mot de passe peut être lu par d\'autres. Utilisez une adresse en « https:// ».';

  @override
  String get conflictsTitle => 'Modifications à vérifier';

  @override
  String get conflictsNone => 'Rien à vérifier';

  @override
  String get conflictsHelp =>
      'Ces événements ont changé sur cet appareil et sur le serveur. Choisissez la version à garder.';

  @override
  String get conflictBothChanged =>
      'Modifié sur cet appareil et sur le serveur';

  @override
  String get conflictMineDeleted =>
      'Supprimé sur cet appareil, modifié sur le serveur';

  @override
  String get conflictTheirsDeleted =>
      'Modifié sur cet appareil, supprimé sur le serveur';

  @override
  String get conflictKeepMine => 'Garder ma version';

  @override
  String get conflictKeepTheirs => 'Garder celle du serveur';

  @override
  String get conflictDeleteAnyway => 'Supprimer quand même';

  @override
  String get conflictAcceptDeletion => 'Accepter la suppression';

  @override
  String bannerConflicts(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString modifications à vérifier',
      one: '1 modification à vérifier',
    );
    return '$_temp0';
  }

  @override
  String get bannerCheck => 'Vérifier';

  @override
  String bannerPassword(String account) {
    return '$account : mot de passe refusé';
  }

  @override
  String get bannerFix => 'Corriger';

  @override
  String bannerWaiting(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString modifications en attente d\'envoi',
      one: '1 modification en attente d\'envoi',
    );
    return '$_temp0';
  }

  @override
  String get bannerRetry => 'Réessayer';

  @override
  String get welcomeTitle => 'Bienvenue dans TimeFix';

  @override
  String get welcomeText =>
      'Retrouvez vos calendriers sur tous vos appareils grâce à votre propre serveur, ou gardez-les uniquement sur ce téléphone.';

  @override
  String get welcomeConnect => 'Me connecter à mon serveur TimeFix';

  @override
  String get welcomeWithoutAccount => 'Utiliser sans compte';

  @override
  String get welcomeLater =>
      'Vous pourrez ajouter d\'autres comptes plus tard : Google, un autre serveur, un lien iCal.';

  @override
  String get errorDetails => 'Détails';

  @override
  String get errorOffline =>
      'Connexion impossible. Vérifiez votre accès à Internet et l\'adresse du serveur.';

  @override
  String get errorTimeout =>
      'Le serveur met trop de temps à répondre. Réessayez plus tard.';

  @override
  String get errorCertificate =>
      'La connexion n\'est pas sûre : le certificat du serveur n\'est pas valide.';

  @override
  String get errorInsecure =>
      'Cette adresse n\'est pas protégée. Utilisez une adresse qui commence par https://.';

  @override
  String get errorForbidden =>
      'Le serveur refuse : vous n\'avez pas les droits nécessaires.';

  @override
  String get errorNotFound =>
      'Introuvable sur le serveur. Il a peut-être été supprimé ou déplacé.';

  @override
  String get errorTooLarge =>
      'Cet événement est trop volumineux pour le serveur.';

  @override
  String get errorTooManyRequests =>
      'Trop de tentatives. Attendez quelques minutes avant de réessayer.';

  @override
  String get errorStorageFull => 'Il n\'y a plus de place sur le serveur.';

  @override
  String get errorServer =>
      'Le serveur a rencontré un problème. Réessayez plus tard.';

  @override
  String get errorRejected => 'Le serveur a refusé la demande.';

  @override
  String get errorNotACalendar => 'Aucun calendrier trouvé à cette adresse.';

  @override
  String get errorReadOnly => 'Ce calendrier est en lecture seule.';

  @override
  String get errorSeriesCannotFollow =>
      'Toute la série ne peut pas être déplacée à cette date. Modifiez seulement cet événement, ou changez la répétition.';

  @override
  String get errorGoogleUnavailable =>
      'La connexion à Google n\'a pas fonctionné. Réessayez plus tard.';

  @override
  String get errorCancelled => 'Opération annulée';

  @override
  String get errorUnknown => 'Une erreur est survenue. Réessayez.';

  @override
  String get errorSavedPassword =>
      'Mot de passe refusé par le serveur. Mettez à jour le mot de passe enregistré.';

  @override
  String get colorRadicchio => 'Radicchio';

  @override
  String get colorCherryBlossom => 'Fleur de cerisier';

  @override
  String get colorPumpkin => 'Citrouille';

  @override
  String get colorMango => 'Mangue';

  @override
  String get colorCitron => 'Cédrat';

  @override
  String get colorAvocado => 'Avocat';

  @override
  String get colorPistachio => 'Pistache';

  @override
  String get colorEucalyptus => 'Eucalyptus';

  @override
  String get colorCobalt => 'Cobalt';

  @override
  String get colorWisteria => 'Glycine';

  @override
  String get colorAmethyst => 'Améthyste';

  @override
  String get colorCocoa => 'Cacao';

  @override
  String get colorBirch => 'Bouleau';

  @override
  String get colorCustom => 'Personnalisée';

  @override
  String get alarmMissed => 'Rappel manqué';

  @override
  String get alarmsMissed => 'Rappels manqués';

  @override
  String get channelMissed => 'Rappels manqués';

  @override
  String get channelMissedDescription =>
      'Rappels dont la sonnerie s\'est arrêtée sans réponse';

  @override
  String get reminderDetailsHidden => 'Rappel';

  @override
  String get lockScreenDetails => 'Détails sur l\'écran verrouillé';

  @override
  String get lockScreenDetailsHint =>
      'Affiche le titre et le lieu de l\'événement. Sinon, seulement « Rappel » et l\'heure.';

  @override
  String get backgroundRefresh => 'Actualiser quand l\'application est fermée';

  @override
  String get backgroundRefreshHint =>
      'Met à jour vos calendriers et vos rappels de temps en temps. Sinon, les changements faits sur un autre appareil arrivent à l\'ouverture de l\'application.';

  @override
  String get remindersBlockedBanner =>
      'Vos rappels ne peuvent pas s\'afficher : les notifications de TimeFix ne sont pas autorisées.';

  @override
  String get remindersFullScreenBanner =>
      'Vos alarmes ne peuvent pas s\'afficher sur l\'écran verrouillé sans votre autorisation.';

  @override
  String get remindersExactBanner =>
      'Vos rappels peuvent arriver en retard sans l\'autorisation « Alarmes et rappels ».';

  @override
  String get notNow => 'Plus tard';

  @override
  String get fileWithoutEvent =>
      'Ce fichier ne contient aucun événement lisible.';

  @override
  String get fileWithSeveralEvents =>
      'Ce fichier contient plusieurs événements : seul le premier est ouvert.';

  @override
  String get viewDay => 'Jour';

  @override
  String get viewThreeDays => '3 jours';

  @override
  String get chooseDate => 'Choisir une date';

  @override
  String get undo => 'Annuler';

  @override
  String eventMoved(String when) {
    return 'Déplacé : $when';
  }

  @override
  String get notSynced => 'Pas encore synchronisé';

  @override
  String get declinedEvent => 'Refusé';

  @override
  String dayOfEvent(String title, int day, int total) {
    return '$title (jour $day/$total)';
  }

  @override
  String todayWithDate(String date) {
    return '$date, aujourd\'hui';
  }

  @override
  String eventCount(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count événements',
      one: '1 événement',
      zero: 'aucun événement',
    );
    return '$_temp0';
  }

  @override
  String createEventOn(String date) {
    return 'Créer un événement le $date';
  }

  @override
  String createAllDayEventOn(String date) {
    return 'Créer un événement sur toute la journée le $date';
  }

  @override
  String get showMoreAllDay => 'Afficher tous les événements de la journée';

  @override
  String get showLessAllDay => 'Afficher moins d\'événements de la journée';

  @override
  String get conflictBothGone =>
      'Déplacé sur cet appareil, déplacé ou supprimé sur le serveur';
}
