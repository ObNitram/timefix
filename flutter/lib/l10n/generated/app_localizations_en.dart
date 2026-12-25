// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'TimeFix';

  @override
  String get viewSchedule => 'Schedule';

  @override
  String get viewWeek => 'Week';

  @override
  String get viewMonth => 'Month';

  @override
  String get today => 'Today';

  @override
  String get search => 'Search';

  @override
  String get searchHint => 'Search events';

  @override
  String get noResults => 'No results';

  @override
  String get settings => 'Settings';

  @override
  String get refresh => 'Refresh';

  @override
  String get addCalendar => 'Add calendar';

  @override
  String get calendars => 'Calendars';

  @override
  String get myCalendar => 'My calendar';

  @override
  String get noTitle => '(No title)';

  @override
  String get allDay => 'All day';

  @override
  String get addTitle => 'Add title';

  @override
  String get save => 'Save';

  @override
  String get cancel => 'Cancel';

  @override
  String get delete => 'Delete';

  @override
  String get edit => 'Edit';

  @override
  String get close => 'Close';

  @override
  String get ok => 'OK';

  @override
  String get discardChangesTitle => 'Discard changes?';

  @override
  String get discard => 'Discard';

  @override
  String get deleteEventTitle => 'Delete this event?';

  @override
  String get deleteRecurringTitle => 'Delete recurring event';

  @override
  String get editRecurringTitle => 'Edit recurring event';

  @override
  String get scopeThis => 'This event';

  @override
  String get scopeFollowing => 'This and following events';

  @override
  String get scopeAll => 'All events';

  @override
  String get addLocation => 'Add location';

  @override
  String get addDescription => 'Add description';

  @override
  String get calendar => 'Calendar';

  @override
  String get defaultColor => 'Default color';

  @override
  String get color => 'Color';

  @override
  String get repeatNone => 'Does not repeat';

  @override
  String get repeatDaily => 'Every day';

  @override
  String get repeatWeekdays => 'Every weekday (Monday to Friday)';

  @override
  String get repeatCustom => 'Custom recurrence';

  @override
  String repeatEveryNDays(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Every $countString days',
      one: 'Every day',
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
      other: 'Every $countString weeks',
      one: 'Every week',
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
      other: 'Every $countString months',
      one: 'Every month',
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
      other: 'Every $countString years',
      one: 'Every year',
    );
    return '$_temp0';
  }

  @override
  String repeatOnDays(String base, String days) {
    return '$base on $days';
  }

  @override
  String repeatUntil(String base, String date) {
    return '$base, until $date';
  }

  @override
  String repeatCount(String base, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$base, $count times',
      one: '$base, once',
    );
    return '$_temp0';
  }

  @override
  String get nothingPlanned => 'Nothing planned. Tap to create an event.';

  @override
  String moreEvents(int count) {
    return '+$count';
  }

  @override
  String get readOnlyCalendar => 'Read-only calendar';

  @override
  String get sourceIcal => 'Subscribe with an iCal URL';

  @override
  String get sourceIcalSubtitle =>
      'An .ics or webcal:// link (Google, Outlook, iCloud…)';

  @override
  String get sourceGoogle => 'Google account';

  @override
  String get sourceGoogleSubtitle => 'Sync and edit your Google calendars';

  @override
  String get sourceLocal => 'New local calendar';

  @override
  String get sourceLocalSubtitle => 'Stored only on this device';

  @override
  String get icalUrl => 'Calendar URL';

  @override
  String get icalUrlHint => 'https://… or webcal://…';

  @override
  String get nameOptional => 'Name (optional)';

  @override
  String get name => 'Name';

  @override
  String get subscribe => 'Subscribe';

  @override
  String get create => 'Create';

  @override
  String get invalidUrl => 'Invalid URL';

  @override
  String get requiredField => 'Required';

  @override
  String get googleSingleAccountNote =>
      'Only one Google account can be connected at a time in this version.';

  @override
  String get calendarAdded => 'Calendar added';

  @override
  String get manageCalendars => 'Manage calendars';

  @override
  String lastSync(String date) {
    return 'Last synced: $date';
  }

  @override
  String get neverSynced => 'Never synced';

  @override
  String get syncNow => 'Sync now';

  @override
  String get removeSource => 'Remove source';

  @override
  String removeSourceConfirm(String name) {
    return 'Remove \"$name\" and all its events from this device?';
  }

  @override
  String get deleteCalendar => 'Delete calendar';

  @override
  String deleteCalendarConfirm(String name) {
    return 'Delete \"$name\" and all its events?';
  }

  @override
  String get rename => 'Rename';

  @override
  String get general => 'General';

  @override
  String get firstDayOfWeek => 'Start of the week';

  @override
  String get localeDefault => 'Locale default';

  @override
  String get theme => 'Theme';

  @override
  String get themeSystem => 'System default';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get defaultDuration => 'Default event duration';

  @override
  String minutes(int count) {
    return '$count minutes';
  }

  @override
  String get syncing => 'Syncing…';

  @override
  String syncFailed(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Sync failed for $countString sources',
      one: 'Sync failed for one source',
    );
    return '$_temp0';
  }

  @override
  String get eventDeleted => 'Event deleted';

  @override
  String get sourceTypeLocal => 'On this device';

  @override
  String get sourceTypeIcal => 'iCal subscription';

  @override
  String get noWritableCalendar =>
      'No editable calendar. Connect your TimeFix server or a Google account, or create a calendar on this device.';

  @override
  String get seriesInstanceNote =>
      'Only this occurrence of the series will be changed.';

  @override
  String get openMenu => 'Open menu';

  @override
  String get goToToday => 'Jump to today';

  @override
  String get newEvent => 'New event';

  @override
  String get about => 'About';

  @override
  String get colorTomato => 'Tomato';

  @override
  String get colorFlamingo => 'Flamingo';

  @override
  String get colorTangerine => 'Tangerine';

  @override
  String get colorBanana => 'Banana';

  @override
  String get colorSage => 'Sage';

  @override
  String get colorBasil => 'Basil';

  @override
  String get colorPeacock => 'Peacock';

  @override
  String get colorBlueberry => 'Blueberry';

  @override
  String get colorLavender => 'Lavender';

  @override
  String get colorGrape => 'Grape';

  @override
  String get colorGraphite => 'Graphite';

  @override
  String get repeat => 'Repeat';

  @override
  String get googleReconnect => 'Google sign-in required';

  @override
  String get sourceCalDav => 'TimeFix or CalDAV server';

  @override
  String get sourceCalDavSubtitle =>
      'Your TimeFix server, or another compatible CalDAV server';

  @override
  String get serverUrl => 'Server address';

  @override
  String get serverUrlHint => 'https://cal.example.com';

  @override
  String get username => 'Username';

  @override
  String get password => 'Password';

  @override
  String get connect => 'Connect';

  @override
  String get caldavAuthError => 'Wrong username or password';

  @override
  String googleAccountLimitError(String email) {
    return 'Only one Google account at a time: remove $email first.';
  }

  @override
  String googleAccountMismatchError(String actual, String expected) {
    return 'Google is signed in as $actual instead of $expected. Sign in to $expected again or remove this account.';
  }

  @override
  String get newCalendar => 'New calendar';

  @override
  String get passwordUpdated => 'Password updated';

  @override
  String get conflictError =>
      'This event was changed elsewhere. Data has been refreshed: please try again.';

  @override
  String get caldavHelp =>
      'For a TimeFix server, use the server address (e.g. https://cal.example.com) and the account created by the administrator.';

  @override
  String get account => 'Account';

  @override
  String get reminders => 'Reminders';

  @override
  String get addReminder => 'Add reminder';

  @override
  String get reminderTypePush => 'Notification';

  @override
  String get reminderTypeFullScreen => 'Full screen';

  @override
  String get reminderTypeAlarm => 'Alarm';

  @override
  String get reminderAtStart => 'At time of event';

  @override
  String reminderMinutesBefore(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString minutes before',
      one: '1 minute before',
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
      other: '$countString hours before',
      one: '1 hour before',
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
      other: '$countString days before',
      one: '1 day before',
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
      other: '$countString weeks before',
      one: '1 week before',
    );
    return '$_temp0';
  }

  @override
  String reminderHoursMinutesBefore(int hours, int minutes) {
    return '$hours h $minutes min before';
  }

  @override
  String reminderMinutesAfter(int count) {
    return '$count min after the start';
  }

  @override
  String reminderSameDayAt(String time) {
    return 'On the day at $time';
  }

  @override
  String reminderDayBeforeAt(String time) {
    return 'The day before at $time';
  }

  @override
  String reminderDaysBeforeAt(int count, String time) {
    return '$count days before at $time';
  }

  @override
  String get reminderCustom => 'Custom…';

  @override
  String get reminderCustomTitle => 'Custom reminder';

  @override
  String get myPresets => 'My presets';

  @override
  String get unitMinutes => 'minutes';

  @override
  String get unitHours => 'hours';

  @override
  String get unitDays => 'days';

  @override
  String get unitWeeks => 'weeks';

  @override
  String get daysBefore => 'Days before';

  @override
  String get fullScreenIosNote =>
      'On iPhone: time-sensitive notification, no full screen.';

  @override
  String get alarmIosNote =>
      'On iPhone: system alarm on iOS 26 and later, time-sensitive notification before.';

  @override
  String get defaultReminders => 'Default reminders';

  @override
  String get defaultRemindersTimed => 'Events';

  @override
  String get defaultRemindersAllDay => 'All-day events';

  @override
  String get noReminders => 'No reminders';

  @override
  String get newPreset => 'New preset';

  @override
  String get editPreset => 'Edit preset';

  @override
  String get deletePreset => 'Delete preset';

  @override
  String get presetForAllDay => 'For all-day events';

  @override
  String get presetsHint =>
      'Your presets are offered when you add a reminder to an event.';

  @override
  String get alarmSection => 'Alarm';

  @override
  String get alarmSound => 'Sound';

  @override
  String get soundSystem => 'Phone alarm sound';

  @override
  String get soundClassic => 'Classic';

  @override
  String get soundDigital => 'Digital';

  @override
  String get soundGentle => 'Gentle';

  @override
  String get snoozeDuration => 'Snooze length';

  @override
  String get autoStop => 'Stop automatically after';

  @override
  String get vibration => 'Vibration';

  @override
  String get permissions => 'Permissions';

  @override
  String get permissionNotifications => 'Notifications';

  @override
  String get permissionExactAlarms => 'Exact alarms and reminders';

  @override
  String get permissionFullScreen => 'Full-screen notifications';

  @override
  String get permissionAlarmKit => 'Alarms (iOS 26 and later)';

  @override
  String get permissionGranted => 'Allowed';

  @override
  String get permissionDenied => 'Not allowed';

  @override
  String get grant => 'Allow';

  @override
  String get testSection => 'Test';

  @override
  String get testPush => 'Test a notification';

  @override
  String get testFullScreen => 'Test full screen';

  @override
  String get testAlarm => 'Test the alarm';

  @override
  String get testScheduled =>
      'Firing in 5 seconds. Lock the screen to see the real behaviour.';

  @override
  String get testEventTitle => 'TimeFix test';

  @override
  String get alarmStop => 'Stop';

  @override
  String alarmSnooze(int minutes) {
    return 'Snooze ($minutes min)';
  }

  @override
  String get alarmDismiss => 'Dismiss';

  @override
  String get openEvent => 'Open event';

  @override
  String get channelPush => 'Reminders';

  @override
  String get channelPushDescription => 'Event reminder notifications';

  @override
  String get channelFullScreen => 'Full-screen reminders';

  @override
  String get channelFullScreenDescription => 'Reminders shown full screen';

  @override
  String get channelAlarm => 'Alarms';

  @override
  String get channelAlarmDescription =>
      'Reminders that ring like an alarm clock';

  @override
  String get notificationStartsNow => 'Starting now';

  @override
  String get remindersDeviceOnly => 'Reminders saved on this device only.';

  @override
  String get deviceRemindersScopeTitle => 'Apply this device\'s reminders to';

  @override
  String get alarmSnoozeShort => 'Snooze';

  @override
  String get notificationPermissionHint =>
      'Allow notifications to receive your reminders.';

  @override
  String get fullScreenPermissionHint =>
      'Full-screen reminders and alarms need a permission to show over the lock screen.';

  @override
  String get remindersSentinel =>
      'Open TimeFix to schedule your next reminders.';

  @override
  String get repeatSeries => 'Part of a series';

  @override
  String insecureUrlError(String host) {
    return '$host is not on your local network. Use an https:// address to protect your password.';
  }

  @override
  String serverRedirectError(String url) {
    return 'This server redirects to $url. If you trust that address, enter it directly.';
  }

  @override
  String passwordRejectedError(String reason) {
    return 'The server refuses this new password. $reason';
  }

  @override
  String repeatDayItem(String weekday) {
    return '$weekday';
  }

  @override
  String repeatMonthDayItem(num day) {
    final intl.NumberFormat dayNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String dayString = dayNumberFormat.format(day);

    return 'day $dayString';
  }

  @override
  String get repeatLastDayItem => 'the last day';

  @override
  String repeatOrdinal(String position) {
    String _temp0 = intl.Intl.selectLogic(position, {
      '1': 'the first',
      '2': 'the second',
      '3': 'the third',
      '4': 'the fourth',
      '5': 'the fifth',
      'm1': 'the last',
      'm2': 'the second-to-last',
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
    return '$position weekday';
  }

  @override
  String repeatDateItem(num day, String month) {
    final intl.NumberFormat dayNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String dayString = dayNumberFormat.format(day);

    return '$month $dayString';
  }

  @override
  String repeatOfMonth(String number, String month) {
    String _temp0 = intl.Intl.selectLogic(number, {'other': 'of $month'});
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
    return 'Custom ($frequency)';
  }

  @override
  String listAnd(String first, String last) {
    return '$first and $last';
  }

  @override
  String get repeatCustomChoice => 'Custom…';

  @override
  String get customRecurrenceTitle => 'Custom recurrence';

  @override
  String customRecurrenceReplaces(String rule) {
    return 'Current recurrence: $rule. It cannot be edited here: “Done” will replace it.';
  }

  @override
  String get done => 'Done';

  @override
  String repeatEvery(String unit) {
    String _temp0 = intl.Intl.selectLogic(unit, {'other': 'Repeat every'});
    return '$_temp0';
  }

  @override
  String repeatUnitDays(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'days',
      one: 'day',
    );
    return '$_temp0';
  }

  @override
  String repeatUnitWeeks(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'weeks',
      one: 'week',
    );
    return '$_temp0';
  }

  @override
  String repeatUnitMonths(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'months',
      one: 'month',
    );
    return '$_temp0';
  }

  @override
  String repeatUnitYears(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'years',
      one: 'year',
    );
    return '$_temp0';
  }

  @override
  String get repeatOnTitle => 'Repeats on';

  @override
  String get repeatEnds => 'Ends';

  @override
  String get repeatEndsNever => 'Never';

  @override
  String get repeatEndsOn => 'On';

  @override
  String get repeatEndsAfter => 'After';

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
  String get timeZoneSearch => 'Search for a city';

  @override
  String get timeZoneDevice => 'Device time zone';

  @override
  String get endBeforeStart => 'The end is before the start.';

  @override
  String get savedOffline => 'Saved on this device. It will be sent later.';

  @override
  String get notSentYet => 'Change not sent to the server yet';

  @override
  String get eventDeletedElsewhere => 'This event was deleted elsewhere.';

  @override
  String get eventMovedElsewhere => 'This event was moved elsewhere.';

  @override
  String get editorConflict =>
      'This event was changed elsewhere in the meantime. Here is its new version.';

  @override
  String get editorRestoreChanges => 'Restore my changes';

  @override
  String get editorSaveAsNew => 'Save to create a new event with your changes.';

  @override
  String guestCount(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString guests',
      one: '1 guest',
    );
    return '$_temp0';
  }

  @override
  String guestsYes(int count) {
    return '$count yes';
  }

  @override
  String guestsNo(int count) {
    return '$count no';
  }

  @override
  String guestsMaybe(int count) {
    return '$count maybe';
  }

  @override
  String guestsWaiting(int count) {
    return '$count awaiting';
  }

  @override
  String guestsShowAll(int count) {
    return 'Show all $count guests';
  }

  @override
  String get guestOrganizer => 'Organizer';

  @override
  String get guestYou => 'You';

  @override
  String yourAnswer(String answer) {
    return 'Your answer: $answer';
  }

  @override
  String get answerYes => 'Yes';

  @override
  String get answerNo => 'No';

  @override
  String get answerMaybe => 'Maybe';

  @override
  String get answerWaiting => 'Awaiting';

  @override
  String get searchPast => 'Past';

  @override
  String get defaultCalendar => 'Default calendar';

  @override
  String get defaultCalendarAutomatic => 'Automatic';

  @override
  String defaultCalendarAutomaticNow(String name) {
    return 'Automatic ($name)';
  }

  @override
  String get showDeclined => 'Show declined events';

  @override
  String get dynamicColor => 'Wallpaper colors';

  @override
  String get dynamicColorSubtitle => 'Android 12 and later';

  @override
  String get addWeekWidget => 'Add the widget to the home screen';

  @override
  String get addWeekWidgetSubtitle => 'Your week, as a grid';

  @override
  String calendarCount(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString calendars',
      one: '1 calendar',
      zero: 'No calendar',
    );
    return '$_temp0';
  }

  @override
  String appVersion(String version) {
    return 'Version $version';
  }

  @override
  String get licenses => 'Licenses';

  @override
  String get showPassword => 'Show password';

  @override
  String get hidePassword => 'Hide password';

  @override
  String get updateSavedPassword => 'Update the saved password';

  @override
  String get updateSavedPasswordSubtitle => 'If it was changed elsewhere';

  @override
  String get updateSavedPasswordHelp =>
      'Enter the current password of this account. The one on the server does not change.';

  @override
  String get changeMyPassword => 'Change my password';

  @override
  String get changeMyPasswordSubtitle => 'On the server, for all your devices';

  @override
  String get changeMyPasswordHelp =>
      'Your other devices will ask for the new password.';

  @override
  String get currentPassword => 'Current password';

  @override
  String get newPassword => 'New password';

  @override
  String get repeatPassword => 'New password, once again';

  @override
  String passwordTooShort(int count) {
    return 'At least $count characters';
  }

  @override
  String get passwordsDiffer => 'The two passwords are different';

  @override
  String get wrongCurrentPassword => 'The current password is incorrect';

  @override
  String get passwordChanged => 'Password changed';

  @override
  String deleteServerCalendarConfirm(String name) {
    return 'Delete “$name” and all its events from the server? They will disappear from all your devices. This cannot be undone.';
  }

  @override
  String get removeSourceKept =>
      'Nothing will be deleted from the account itself.';

  @override
  String removeSourceWaiting(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString changes not sent yet will be lost.',
      one: '1 change not sent yet will be lost.',
    );
    return '$_temp0';
  }

  @override
  String get connecting => 'Connecting and downloading the calendars…';

  @override
  String get alreadyConnected => 'This account is already connected.';

  @override
  String get alreadySubscribed => 'You are already subscribed to this calendar';

  @override
  String get insecureUrlWarning =>
      'With “http://”, other people can read your password. Use an “https://” address.';

  @override
  String get conflictsTitle => 'Changes to check';

  @override
  String get conflictsNone => 'Nothing to check';

  @override
  String get conflictsHelp =>
      'These events changed both on this device and on the server. Choose the version to keep.';

  @override
  String get conflictBothChanged => 'Changed on this device and on the server';

  @override
  String get conflictMineDeleted =>
      'Deleted on this device, changed on the server';

  @override
  String get conflictTheirsDeleted =>
      'Changed on this device, deleted on the server';

  @override
  String get conflictKeepMine => 'Keep my version';

  @override
  String get conflictKeepTheirs => 'Keep the server\'s';

  @override
  String get conflictDeleteAnyway => 'Delete anyway';

  @override
  String get conflictAcceptDeletion => 'Accept the deletion';

  @override
  String bannerConflicts(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString changes to check',
      one: '1 change to check',
    );
    return '$_temp0';
  }

  @override
  String get bannerCheck => 'Check';

  @override
  String bannerPassword(String account) {
    return '$account: password refused';
  }

  @override
  String get bannerFix => 'Fix';

  @override
  String bannerWaiting(num count) {
    final intl.NumberFormat countNumberFormat = intl.NumberFormat.compact(
      locale: localeName,
    );
    final String countString = countNumberFormat.format(count);

    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$countString changes waiting to be sent',
      one: '1 change waiting to be sent',
    );
    return '$_temp0';
  }

  @override
  String get bannerRetry => 'Try again';

  @override
  String get welcomeTitle => 'Welcome to TimeFix';

  @override
  String get welcomeText =>
      'Find your calendars on all your devices with your own server, or keep them on this phone only.';

  @override
  String get welcomeConnect => 'Connect to my TimeFix server';

  @override
  String get welcomeWithoutAccount => 'Use without an account';

  @override
  String get welcomeLater =>
      'You can add other accounts later: Google, another server, an iCal link.';

  @override
  String get errorDetails => 'Details';

  @override
  String get errorOffline =>
      'Unable to connect. Check your internet access and the server address.';

  @override
  String get errorTimeout =>
      'The server is taking too long to answer. Try again later.';

  @override
  String get errorCertificate =>
      'The connection is not safe: the certificate of the server is not valid.';

  @override
  String get errorInsecure =>
      'This address is not protected. Use an address that starts with https://.';

  @override
  String get errorForbidden =>
      'The server refused: you do not have the necessary rights.';

  @override
  String get errorNotFound =>
      'Not found on the server. It may have been deleted or moved.';

  @override
  String get errorTooLarge => 'This event is too large for the server.';

  @override
  String get errorTooManyRequests =>
      'Too many attempts. Wait a few minutes before trying again.';

  @override
  String get errorStorageFull => 'There is no space left on the server.';

  @override
  String get errorServer => 'The server ran into a problem. Try again later.';

  @override
  String get errorRejected => 'The server refused the request.';

  @override
  String get errorNotACalendar => 'No calendar found at this address.';

  @override
  String get errorReadOnly => 'This calendar is read only.';

  @override
  String get errorSeriesCannotFollow =>
      'The whole series cannot move to this date. Change only this event, or change how it repeats.';

  @override
  String get errorGoogleUnavailable =>
      'The connection to Google did not work. Try again later.';

  @override
  String get errorCancelled => 'Cancelled';

  @override
  String get errorUnknown => 'Something went wrong. Try again.';

  @override
  String get errorSavedPassword =>
      'Password refused by the server. Update the saved password.';

  @override
  String get colorRadicchio => 'Radicchio';

  @override
  String get colorCherryBlossom => 'Cherry blossom';

  @override
  String get colorPumpkin => 'Pumpkin';

  @override
  String get colorMango => 'Mango';

  @override
  String get colorCitron => 'Citron';

  @override
  String get colorAvocado => 'Avocado';

  @override
  String get colorPistachio => 'Pistachio';

  @override
  String get colorEucalyptus => 'Eucalyptus';

  @override
  String get colorCobalt => 'Cobalt';

  @override
  String get colorWisteria => 'Wisteria';

  @override
  String get colorAmethyst => 'Amethyst';

  @override
  String get colorCocoa => 'Cocoa';

  @override
  String get colorBirch => 'Birch';

  @override
  String get colorCustom => 'Custom';

  @override
  String get alarmMissed => 'Missed reminder';

  @override
  String get alarmsMissed => 'Missed reminders';

  @override
  String get channelMissed => 'Missed reminders';

  @override
  String get channelMissedDescription =>
      'Reminders that stopped ringing without an answer';

  @override
  String get reminderDetailsHidden => 'Reminder';

  @override
  String get lockScreenDetails => 'Details on the lock screen';

  @override
  String get lockScreenDetailsHint =>
      'Shows the event\'s title and location. Otherwise, only \"Reminder\" and the time.';

  @override
  String get backgroundRefresh => 'Refresh while the app is closed';

  @override
  String get backgroundRefreshHint =>
      'Updates your calendars and reminders from time to time. Otherwise, changes made on another device arrive when you open the app.';

  @override
  String get remindersBlockedBanner =>
      'Your reminders cannot be shown: TimeFix is not allowed to send notifications.';

  @override
  String get remindersFullScreenBanner =>
      'Your alarms cannot be shown on the lock screen without your permission.';

  @override
  String get remindersExactBanner =>
      'Your reminders may arrive late without the \"Alarms & reminders\" permission.';

  @override
  String get notNow => 'Not now';

  @override
  String get fileWithoutEvent => 'This file contains no readable event.';

  @override
  String get fileWithSeveralEvents =>
      'This file contains several events: only the first one is opened.';

  @override
  String get viewDay => 'Day';

  @override
  String get viewThreeDays => '3 days';

  @override
  String get chooseDate => 'Choose a date';

  @override
  String get undo => 'Undo';

  @override
  String eventMoved(String when) {
    return 'Moved: $when';
  }

  @override
  String get notSynced => 'Not synced yet';

  @override
  String get declinedEvent => 'Declined';

  @override
  String dayOfEvent(String title, int day, int total) {
    return '$title (day $day/$total)';
  }

  @override
  String todayWithDate(String date) {
    return '$date, today';
  }

  @override
  String eventCount(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count events',
      one: '1 event',
      zero: 'no events',
    );
    return '$_temp0';
  }

  @override
  String createEventOn(String date) {
    return 'Create an event on $date';
  }

  @override
  String createAllDayEventOn(String date) {
    return 'Create an all-day event on $date';
  }

  @override
  String get showMoreAllDay => 'Show all all-day events';

  @override
  String get showLessAllDay => 'Show fewer all-day events';

  @override
  String get conflictBothGone =>
      'Moved on this device, moved or deleted on the server';
}
