import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_utils.dart';
import '../data/platform/week_widget.dart';
import '../l10n/generated/app_localizations.dart';
import '../ui/home_widget/week_snapshot.dart';
import 'clock.dart';
import 'providers.dart';
import 'settings.dart';

final weekWidgetPlatformProvider = Provider<WeekWidgetPlatform>((ref) => const WeekWidgetPlatform());

/// Whether the settings can offer to add the widget to the home screen.
final canPinWeekWidgetProvider =
    FutureProvider<bool>((ref) => ref.watch(weekWidgetPlatformProvider).canPin());

final weekWidgetProvider = Provider<WeekWidget>(WeekWidget.new);

/// Keeps the home-screen widget up to date with the events and the settings.
class WeekWidget {
  WeekWidget(this._ref);

  final Ref _ref;
  Future<void> _last = Future.value();

  /// Updates follow one another, so that the last one asked for, which has the
  /// latest events, is the last one written.
  ///
  /// [locale] is that of the app. Without a screen to read it from, it is
  /// found out in the same way.
  Future<void> update({Locale? locale}) {
    final update = _last.then((_) => _write(
        locale ??
            basicLocaleListResolution(
                WidgetsBinding.instance.platformDispatcher.locales, AppLocalizations.supportedLocales)));
    _last = update.then((_) {}, onError: (_) {});
    return update;
  }

  Future<void> _write(Locale locale) async {
    if (!_ref.mounted) return;
    final repository = _ref.read(repositoryProvider);
    final settings = _ref.read(settingsProvider);
    final platform = _ref.read(weekWidgetPlatformProvider);
    final today = dateOnly(_ref.read(clockProvider)());
    final firstWeekday =
        firstWeekdayIn(await GlobalMaterialLocalizations.delegate.load(locale), settings);
    final occurrences = await visibleOccurrences(repository, await repository.getCalendars(),
        weekWidgetRange(today, firstWeekday), showDeclined: settings.showDeclined);
    await platform.update(jsonEncode(weekWidgetSnapshot(
      today: today,
      firstWeekday: firstWeekday,
      occurrences: occurrences,
      noTitle: lookupAppLocalizations(locale).noTitle,
    )));
  }
}
