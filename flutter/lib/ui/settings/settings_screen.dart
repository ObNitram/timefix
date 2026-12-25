import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../../state/week_widget.dart';
import '../calendars/add_calendar_screen.dart';
import '../calendars/calendar_picker.dart';
import '../errors.dart';
import '../format.dart';
import 'app_version.dart';
import 'reminder_settings_screen.dart';
import 'source_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final sources = ref.watch(sourcesProvider).value ?? const [];
    final calendars = ref.watch(calendarsProvider).value ?? const [];
    final writable = ref.watch(writableCalendarsProvider);
    final chosenCalendar = writable.where((c) => c.id == settings.defaultCalendarId).firstOrNull;
    final version = ref.watch(appVersionProvider).value;
    final scheme = Theme.of(context).colorScheme;

    String weekdayLabel(int? wd) {
      if (wd == null) return l10n.localeDefault;
      // 2023-01-02 is a Monday.
      return capitalize(DateFormat.EEEE(context.localeName).format(DateTime(2023, 1, 1 + wd)));
    }

    String themeLabel(ThemeMode m) => switch (m) {
          ThemeMode.system => l10n.themeSystem,
          ThemeMode.light => l10n.themeLight,
          ThemeMode.dark => l10n.themeDark,
        };

    String defaultCalendarLabel() {
      if (chosenCalendar != null) return chosenCalendar.name;
      final automatic = ref.watch(defaultCalendarProvider);
      return automatic == null
          ? l10n.defaultCalendarAutomatic
          : l10n.defaultCalendarAutomaticNow(automatic.name);
    }

    Future<T?> choose<T>(String title, List<T> values, T current, String Function(T) label) {
      return showDialog<T>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(title),
          children: [
            for (final v in values)
              ListTile(
                leading: Icon(v == current ? Icons.radio_button_checked : Icons.radio_button_off,
                    color: v == current ? scheme.primary : null),
                title: Text(label(v)),
                onTap: () => Navigator.pop(context, v),
              ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: ListView(
        children: [
          _Header(l10n.general),
          ListTile(
            leading: const Icon(Icons.today_outlined),
            title: Text(l10n.firstDayOfWeek),
            subtitle: Text(weekdayLabel(settings.firstWeekday)),
            onTap: () async {
              // 0 stands for "locale default" in the dialog.
              final v = await choose<int>(
                l10n.firstDayOfWeek,
                const [0, DateTime.monday, DateTime.saturday, DateTime.sunday],
                settings.firstWeekday ?? 0,
                (v) => weekdayLabel(v == 0 ? null : v),
              );
              if (v != null) notifier.setFirstWeekday(v == 0 ? null : v);
            },
          ),
          ListTile(
            leading: const Icon(Icons.edit_calendar_outlined),
            title: Text(l10n.defaultCalendar),
            subtitle: Text(defaultCalendarLabel(), maxLines: 1, overflow: TextOverflow.ellipsis),
            enabled: writable.isNotEmpty,
            onTap: () async {
              final picked = await showCalendarPicker(
                context,
                calendars: writable,
                selected: chosenCalendar?.id,
                automatic: l10n.defaultCalendarAutomatic,
              );
              if (picked != null) notifier.setDefaultCalendar(picked.calendarId);
            },
          ),
          ListTile(
            leading: const Icon(Icons.timelapse),
            title: Text(l10n.defaultDuration),
            subtitle: Text(l10n.minutes(settings.defaultDurationMinutes)),
            onTap: () async {
              final v = await choose(l10n.defaultDuration, const [15, 30, 45, 60, 90, 120],
                  settings.defaultDurationMinutes, l10n.minutes);
              if (v != null) notifier.setDefaultDuration(v);
            },
          ),
          ListTile(
            leading: const Icon(Icons.notifications_outlined),
            title: Text(l10n.reminders),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => const ReminderSettingsScreen())),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.event_busy_outlined),
            title: Text(l10n.showDeclined),
            value: settings.showDeclined,
            onChanged: notifier.setShowDeclined,
          ),
          ListTile(
            leading: const Icon(Icons.dark_mode_outlined),
            title: Text(l10n.theme),
            subtitle: Text(themeLabel(settings.themeMode)),
            onTap: () async {
              final v = await choose(l10n.theme, ThemeMode.values, settings.themeMode, themeLabel);
              if (v != null) notifier.setThemeMode(v);
            },
          ),
          // Only Android gives the colors of the wallpaper.
          if (Theme.of(context).platform == TargetPlatform.android)
            SwitchListTile(
              secondary: const Icon(Icons.palette_outlined),
              title: Text(l10n.dynamicColor),
              subtitle: Text(l10n.dynamicColorSubtitle),
              value: settings.dynamicColor,
              onChanged: notifier.setDynamicColor,
            ),
          if (ref.watch(canPinWeekWidgetProvider).value ?? false)
            ListTile(
              leading: const Icon(Icons.widgets_outlined),
              title: Text(l10n.addWeekWidget),
              subtitle: Text(l10n.addWeekWidgetSubtitle),
              onTap: ref.read(weekWidgetPlatformProvider).pin,
            ),
          const Divider(),
          _Header(l10n.manageCalendars),
          for (final s in sources)
            ListTile(
              leading: Icon(switch (s.type) {
                SourceType.local => Icons.phone_android,
                SourceType.ical => Icons.link,
                SourceType.google => Icons.account_circle_outlined,
                SourceType.caldav => Icons.dns_outlined,
              }),
              title: Text(s.type == SourceType.local ? l10n.sourceTypeLocal : s.name),
              subtitle: Text(
                switch (s) {
                  CalendarSource(:final lastError?) => describeSyncError(context, lastError),
                  CalendarSource(type: SourceType.local) =>
                    l10n.calendarCount(calendars.where((c) => c.sourceId == s.id).length),
                  CalendarSource(:final lastSyncedAt?) =>
                    l10n.lastSync(_formatSync(context, lastSyncedAt, ref.read(clockProvider)())),
                  _ => l10n.neverSynced,
                },
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: s.lastError != null ? TextStyle(color: scheme.error) : null,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => SourceScreen(sourceId: s.id))),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: Text(l10n.addCalendar),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute<bool>(builder: (_) => const AddCalendarScreen())),
          ),
          const Divider(),
          _Header(l10n.about),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(l10n.appTitle),
            subtitle: version == null ? null : Text(l10n.appVersion(version)),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: Text(l10n.licenses),
            onTap: () => showLicensePage(
              context: context,
              applicationName: l10n.appTitle,
              applicationVersion: version,
            ),
          ),
        ],
      ),
    );
  }

  static String _formatSync(BuildContext context, DateTime d, DateTime now) {
    final time = formatTime(context, d);
    if (isSameDay(d, now)) return time;
    return '${DateFormat.MMMd(context.localeName).format(d)} $time';
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(text,
          style: TextStyle(
              color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w500)),
    );
  }
}
