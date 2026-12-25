import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/reminders/background_refresh.dart';
import '../data/reminders/reminder_platform.dart';
import '../data/reminders/reminder_service.dart';
import 'clock.dart';
import 'providers.dart';
import 'reminder_settings.dart';
import 'settings.dart';

/// Device notification system (overridden in main() with the real one).
final reminderPlatformProvider = Provider<ReminderPlatform>((ref) => FakeReminderPlatform());

final reminderServiceProvider = Provider<ReminderService>((ref) => ReminderService(
      platform: ref.watch(reminderPlatformProvider),
      repository: ref.watch(repositoryProvider),
      prefs: ref.watch(sharedPreferencesProvider),
      settings: () => ref.read(reminderSettingsProvider),
      clock: ref.watch(clockProvider),
    ));

/// Work done while the app is closed (overridden in main()).
final backgroundRefreshProvider = Provider<BackgroundRefresh>((ref) => NoBackgroundRefresh());

/// Permission the user does not want to be reminded of until the app is
/// started again.
class PostponedPermission extends Notifier<ReminderPermission?> {
  @override
  ReminderPermission? build() => null;

  void postpone(ReminderPermission permission) => state = permission;
}

final postponedPermissionProvider =
    NotifierProvider<PostponedPermission, ReminderPermission?>(PostponedPermission.new);

/// Permission states, refreshed with `ref.invalidate`.
final reminderPermissionsProvider =
    FutureProvider<Map<ReminderPermission, PermissionState>>((ref) {
  return ref.watch(reminderPlatformProvider).permissions();
}, isAutoDispose: true);
