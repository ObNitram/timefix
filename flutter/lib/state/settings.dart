import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The main views, in the order of Google Calendar's menu. Stored by name:
/// the order can change.
enum CalendarViewMode { schedule, day, threeDays, week, month }

class AppSettings {
  const AppSettings({
    this.firstWeekday,
    this.themeMode = ThemeMode.system,
    this.defaultDurationMinutes = 60,
    this.viewMode = CalendarViewMode.schedule,
    this.hourHeight = 52,
    this.defaultCalendarId,
    this.dynamicColor = true,
    this.showDeclined = true,
    this.onboardingDone = false,
  });

  /// [DateTime.monday]..[DateTime.sunday], or null to follow the locale.
  final int? firstWeekday;
  final ThemeMode themeMode;
  final int defaultDurationMinutes;
  final CalendarViewMode viewMode;

  /// Height of one hour in the week view (pinch to zoom).
  final double hourHeight;

  /// Calendar new events are created in, or null to let the app choose (see
  /// `defaultCalendarProvider`).
  final String? defaultCalendarId;

  /// Follow the colors of the device's wallpaper (Android 12+).
  final bool dynamicColor;

  /// Show the events whose invitation was declined.
  final bool showDeclined;

  /// The first-launch screen (connect to a server, or use the app without an
  /// account) was answered.
  final bool onboardingDone;

  AppSettings copyWith({
    int? firstWeekday,
    bool clearFirstWeekday = false,
    ThemeMode? themeMode,
    int? defaultDurationMinutes,
    CalendarViewMode? viewMode,
    double? hourHeight,
    String? defaultCalendarId,
    bool clearDefaultCalendar = false,
    bool? dynamicColor,
    bool? showDeclined,
    bool? onboardingDone,
  }) =>
      AppSettings(
        firstWeekday: clearFirstWeekday ? null : (firstWeekday ?? this.firstWeekday),
        themeMode: themeMode ?? this.themeMode,
        defaultDurationMinutes: defaultDurationMinutes ?? this.defaultDurationMinutes,
        viewMode: viewMode ?? this.viewMode,
        hourHeight: hourHeight ?? this.hourHeight,
        defaultCalendarId: clearDefaultCalendar ? null : (defaultCalendarId ?? this.defaultCalendarId),
        dynamicColor: dynamicColor ?? this.dynamicColor,
        showDeclined: showDeclined ?? this.showDeclined,
        onboardingDone: onboardingDone ?? this.onboardingDone,
      );
}

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('Overridden in main()'),
);

class SettingsNotifier extends Notifier<AppSettings> {
  static const _kFirstWeekday = 'firstWeekday';
  static const _kTheme = 'themeMode';
  static const _kDuration = 'defaultDuration';
  static const _kView = 'viewMode';
  static const _kHourHeight = 'hourHeight';
  static const _kDefaultCalendar = 'defaultCalendarId';
  static const _kDynamicColor = 'dynamicColor';
  static const _kShowDeclined = 'showDeclined';
  static const _kOnboardingDone = 'onboardingDone';

  SharedPreferences get _prefs => ref.read(sharedPreferencesProvider);

  @override
  AppSettings build() {
    final p = ref.watch(sharedPreferencesProvider);
    return AppSettings(
      firstWeekday: p.getInt(_kFirstWeekday),
      themeMode: ThemeMode.values.elementAtOrNull(p.getInt(_kTheme) ?? 0) ??
          ThemeMode.system,
      defaultDurationMinutes: p.getInt(_kDuration) ?? 60,
      viewMode: _readViewMode(p.get(_kView)),
      hourHeight: p.getDouble(_kHourHeight) ?? 52,
      defaultCalendarId: p.getString(_kDefaultCalendar),
      dynamicColor: p.getBool(_kDynamicColor) ?? true,
      showDeclined: p.getBool(_kShowDeclined) ?? true,
      onboardingDone: p.getBool(_kOnboardingDone) ?? false,
    );
  }

  /// The first versions stored the position in a list of three views.
  static CalendarViewMode _readViewMode(Object? stored) => switch (stored) {
        final String name => CalendarViewMode.values.asNameMap()[name] ?? CalendarViewMode.schedule,
        1 => CalendarViewMode.week,
        2 => CalendarViewMode.month,
        _ => CalendarViewMode.schedule,
      };

  void setFirstWeekday(int? weekday) {
    if (weekday == null) {
      _prefs.remove(_kFirstWeekday);
      state = state.copyWith(clearFirstWeekday: true);
    } else {
      _prefs.setInt(_kFirstWeekday, weekday);
      state = state.copyWith(firstWeekday: weekday);
    }
  }

  void setThemeMode(ThemeMode mode) {
    _prefs.setInt(_kTheme, mode.index);
    state = state.copyWith(themeMode: mode);
  }

  void setDefaultDuration(int minutes) {
    _prefs.setInt(_kDuration, minutes);
    state = state.copyWith(defaultDurationMinutes: minutes);
  }

  void setViewMode(CalendarViewMode mode) {
    _prefs.setString(_kView, mode.name);
    state = state.copyWith(viewMode: mode);
  }

  void setDefaultCalendar(String? calendarId) {
    if (calendarId == null) {
      _prefs.remove(_kDefaultCalendar);
      state = state.copyWith(clearDefaultCalendar: true);
    } else {
      _prefs.setString(_kDefaultCalendar, calendarId);
      state = state.copyWith(defaultCalendarId: calendarId);
    }
  }

  void setDynamicColor(bool value) {
    _prefs.setBool(_kDynamicColor, value);
    state = state.copyWith(dynamicColor: value);
  }

  void setShowDeclined(bool value) {
    _prefs.setBool(_kShowDeclined, value);
    state = state.copyWith(showDeclined: value);
  }

  void setOnboardingDone() {
    _prefs.setBool(_kOnboardingDone, true);
    state = state.copyWith(onboardingDone: true);
  }

  void setHourHeight(double height) {
    _prefs.setDouble(_kHourHeight, height);
    state = state.copyWith(hourHeight: height);
  }
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

/// Effective first day of the week ([DateTime.monday]..[DateTime.sunday]).
int resolveFirstWeekday(BuildContext context, AppSettings settings) =>
    firstWeekdayIn(MaterialLocalizations.of(context), settings);

/// Same, where there is no [BuildContext].
int firstWeekdayIn(MaterialLocalizations localizations, AppSettings settings) {
  if (settings.firstWeekday != null) return settings.firstWeekday!;
  final idx = localizations.firstDayOfWeekIndex; // 0 = Sunday
  return idx == 0 ? DateTime.sunday : idx;
}
