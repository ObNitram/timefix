import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/colors.dart';
import '../../domain/models.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../calendars/add_calendar_screen.dart';
import '../errors.dart';
import '../format.dart';
import '../settings/settings_screen.dart';

/// Labels and icons of the views, in the order of Google Calendar's menu.
List<({CalendarViewMode mode, String label, IconData icon, IconData selectedIcon})> viewChoices(
        AppLocalizations l10n) =>
    [
      (
        mode: CalendarViewMode.schedule,
        label: l10n.viewSchedule,
        icon: Icons.view_agenda_outlined,
        selectedIcon: Icons.view_agenda,
      ),
      (
        mode: CalendarViewMode.day,
        label: l10n.viewDay,
        icon: Icons.calendar_view_day_outlined,
        selectedIcon: Icons.calendar_view_day,
      ),
      (
        mode: CalendarViewMode.threeDays,
        label: l10n.viewThreeDays,
        icon: Icons.view_column_outlined,
        selectedIcon: Icons.view_column,
      ),
      (
        mode: CalendarViewMode.week,
        label: l10n.viewWeek,
        icon: Icons.view_week_outlined,
        selectedIcon: Icons.view_week,
      ),
      (
        mode: CalendarViewMode.month,
        label: l10n.viewMonth,
        icon: Icons.calendar_view_month_outlined,
        selectedIcon: Icons.calendar_view_month,
      ),
    ];

/// The menu of a phone: the views, then [MenuItems].
class AppDrawer extends ConsumerWidget {
  const AppDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final views = viewChoices(l10n);
    final active = ref.watch(activeViewProvider);
    return NavigationDrawer(
      selectedIndex: views.indexWhere((v) => v.mode == active),
      onDestinationSelected: (i) {
        ref.read(activeViewProvider.notifier).select(views[i].mode);
        Navigator.pop(context);
      },
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 16, 12),
          child: Row(
            children: [
              const _Logo(),
              const SizedBox(width: 12),
              Expanded(
                child: Text(l10n.appTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 22, color: Theme.of(context).colorScheme.onSurface)),
              ),
            ],
          ),
        ),
        for (final view in views)
          NavigationDrawerDestination(
            icon: Icon(view.icon),
            selectedIcon: Icon(view.selectedIcon),
            label: Text(view.label),
          ),
        const _MenuDivider(),
        MenuItems(beforeAction: () => Navigator.pop(context)),
      ],
    );
  }
}

/// The calendars with their checkboxes, and the links to the other screens.
/// In the drawer, or beside the view on wide screens.
class MenuItems extends ConsumerWidget {
  const MenuItems({super.key, this.beforeAction});

  /// Closes the drawer.
  final VoidCallback? beforeAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final sources = ref.watch(sourcesProvider).value ?? const [];
    final calendars = ref.watch(calendarsProvider).value ?? const [];
    final syncing = ref.watch(syncControllerProvider).running;
    final scheme = Theme.of(context).colorScheme;
    void open(Widget screen) {
      final navigator = Navigator.of(context);
      beforeAction?.call();
      navigator.push(MaterialPageRoute<void>(builder: (_) => screen));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DrawerTile(
          icon: Icons.refresh,
          label: l10n.refresh,
          trailing: syncing
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : null,
          onTap: () {
            beforeAction?.call();
            ref.read(syncControllerProvider.notifier).syncAll(interactive: true);
          },
        ),
        for (final source in sources) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 16, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    source.type == SourceType.local ? l10n.sourceTypeLocal : source.name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500, color: scheme.onSurfaceVariant),
                  ),
                ),
                if (source.lastError != null)
                  Tooltip(
                    message: describeSyncError(context, source.lastError!),
                    child: Icon(Icons.sync_problem, size: 18, color: scheme.error),
                  ),
              ],
            ),
          ),
          for (final cal in calendars.where((c) => c.sourceId == source.id))
            _CalendarToggle(calendar: cal),
        ],
        const _MenuDivider(),
        _DrawerTile(
          icon: Icons.add,
          label: l10n.addCalendar,
          onTap: () => open(const AddCalendarScreen()),
        ),
        _DrawerTile(
          icon: Icons.settings_outlined,
          label: l10n.settings,
          onTap: () => open(const SettingsScreen()),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _MenuDivider extends StatelessWidget {
  const _MenuDivider();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.symmetric(horizontal: 28, vertical: 8),
        child: Divider(),
      );
}

class _DrawerTile extends StatelessWidget {
  const _DrawerTile({required this.icon, required this.label, required this.onTap, this.trailing});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ListTile(
        shape: const StadiumBorder(),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
        horizontalTitleGap: 12,
        leading: Icon(icon),
        // As the views above, which are destinations of the drawer.
        titleTextStyle: Theme.of(context).textTheme.labelLarge,
        title: Text(label),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}

class _CalendarToggle extends ConsumerWidget {
  const _CalendarToggle({required this.calendar});
  final CalendarInfo calendar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> toggle() async {
      await ref
          .read(repositoryProvider)
          .upsertCalendar(calendar.copyWith(visible: !calendar.visible));
      ref.read(dataRevisionProvider.notifier).bump();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      // The box alone does not say which calendar it is for.
      child: MergeSemantics(
        child: ListTile(
          shape: const StadiumBorder(),
          contentPadding: const EdgeInsets.only(left: 4, right: 16),
          horizontalTitleGap: 0,
          minLeadingWidth: 0,
          leading: Checkbox(
            value: calendar.visible,
            activeColor: calendar.color,
            side: BorderSide(color: calendar.color, width: 2),
            onChanged: (_) => toggle(),
          ),
          titleTextStyle: Theme.of(context).textTheme.labelLarge,
          title: Text(calendar.name, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: toggle,
        ),
      ),
    );
  }
}

class _Logo extends ConsumerWidget {
  const _Logo();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(todayProvider).day;
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: googleBlue, width: 2),
      ),
      alignment: Alignment.center,
      child: Text('$day',
          textScaler: TextScaler.noScaling,
          style: const TextStyle(color: googleBlue, fontWeight: FontWeight.w700, fontSize: 14)),
    );
  }
}
