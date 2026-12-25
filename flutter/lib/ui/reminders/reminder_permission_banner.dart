import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/reminders/reminder_platform.dart';
import '../../state/reminder_providers.dart';
import '../format.dart';
import 'reminder_permissions.dart';

/// Says, above the calendar, that reminders cannot be delivered. Events
/// received from an account bring reminders the user never confirmed on this
/// phone: nothing else would tell that they are silent.
class ReminderPermissionBanner extends ConsumerWidget {
  const ReminderPermissionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(reminderPermissionsProvider).value ?? const {};
    final postponed = ref.watch(postponedPermissionProvider);
    return ValueListenableBuilder(
      valueListenable: ref.watch(reminderServiceProvider).plannedTypesListenable,
      builder: (context, types, _) {
        final missing = missingReminderPermission(types, permissions);
        if (missing == null || missing == postponed) return const SizedBox.shrink();
        final l10n = context.l10n;
        final scheme = Theme.of(context).colorScheme;
        return MaterialBanner(
          backgroundColor: scheme.secondaryContainer,
          contentTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
          leading: Icon(Icons.notifications_off_outlined, color: scheme.onSecondaryContainer),
          content: Text(switch (missing) {
            ReminderPermission.fullScreen => l10n.remindersFullScreenBanner,
            ReminderPermission.exactAlarms => l10n.remindersExactBanner,
            _ => l10n.remindersBlockedBanner,
          }),
          actions: [
            TextButton(
              onPressed: () => ref.read(postponedPermissionProvider.notifier).postpone(missing),
              child: Text(l10n.notNow),
            ),
            TextButton(
              onPressed: () =>
                  grantReminderPermission(ProviderScope.containerOf(context, listen: false), missing),
              child: Text(l10n.grant),
            ),
          ],
        );
      },
    );
  }
}
