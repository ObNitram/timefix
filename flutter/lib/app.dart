import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/date_utils.dart';
import 'core/time_zone.dart';
import 'data/platform/launch_intents.dart';
import 'data/reminders/refresh_handshake.dart';
import 'data/reminders/reminder_platform.dart';
import 'data/reminders/reminder_service.dart';
import 'domain/models.dart';
import 'domain/recurrence.dart';
import 'domain/reminders.dart';
import 'l10n/generated/app_localizations.dart';
import 'state/clock.dart';
import 'state/providers.dart';
import 'state/reminder_providers.dart';
import 'state/reminder_settings.dart';
import 'state/settings.dart';
import 'state/week_widget.dart';
import 'ui/event/event_details_screen.dart';
import 'ui/event/event_editor_screen.dart';
import 'ui/home/home_screen.dart';
import 'ui/onboarding/start_screen.dart';
import 'ui/reminders/alarm_ring_screen.dart';
import 'ui/theme.dart';

/// Used to open screens from notification callbacks.
final appNavigatorKey = GlobalKey<NavigatorState>();

class TimefixApp extends ConsumerWidget {
  const TimefixApp({super.key, this.syncOnStart = true});

  /// Disabled in widget tests.
  final bool syncOnStart;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(settingsProvider.select((s) => s.themeMode));
    final dynamicColor = ref.watch(settingsProvider.select((s) => s.dynamicColor));
    final wallpaper = dynamicColor ? ref.watch(wallpaperSchemesProvider).value : null;
    return MaterialApp(
      navigatorKey: appNavigatorKey,
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, wallpaper: wallpaper?.light),
      darkTheme: buildTheme(Brightness.dark, wallpaper: wallpaper?.dark),
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: _Bootstrap(syncOnStart: syncOnStart, child: const StartScreen(child: HomeScreen())),
    );
  }
}

/// Gives the app a calendar when it has none (with a localized name), starts a
/// background synchronisation of remote sources, keeps the device's reminders
/// scheduled and its home-screen widget up to date.
class _Bootstrap extends ConsumerStatefulWidget {
  const _Bootstrap({required this.child, required this.syncOnStart});

  final Widget child;
  final bool syncOnStart;

  @override
  ConsumerState<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends ConsumerState<_Bootstrap> with WidgetsBindingObserver {
  bool _started = false;
  Timer? _rescheduleDebounce;
  Timer? _foregroundRing;
  Timer? _widgetUpdate;

  /// Language of the home-screen widget: that of the app.
  Locale? _locale;
  ReminderService? _service;
  late final RefreshHandshake _presence;
  final _launchIntents = LaunchIntents();

  /// Alerts whose ringing screen is open (several can be stacked).
  final Set<int> _ringingIds = {};

  /// Alarms already answered, should the system still report them.
  final Set<String> _answered = {};
  (String, DateTime)? _lastResponse;
  bool _lastFromOutside = false;

  /// An alert opened the app from the lock screen or another app, where the
  /// user goes back once it is answered.
  bool _ringLaunchedByAlert = false;
  bool _ringOpenedEvent = false;

  /// Hides the app from the end of an alarm until it has left the lock screen.
  OverlayEntry? _cover;
  Timer? _coverTimeout;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // While the app runs, the background refresh asks it to do the work.
    _presence = RefreshHandshake.listen(RefreshHandshake.app, (message) async {
      final [sync as bool, language as String] = message! as List<Object?>;
      // Android does not tell a hidden app that the language has changed.
      _locale = Locale(language);
      // The phone may have changed time zone since the app left the screen.
      final moved = await refreshDeviceTimeZone();
      if (!mounted) return;
      // Without a sync to do: a background task may just have ended one.
      if (moved || !sync) ref.read(dataRevisionProvider.notifier).bump();
      if (sync) await ref.read(syncControllerProvider.notifier).syncAll();
      await ref.read(reminderServiceProvider).reschedule();
      // Now: the system may suspend the app as soon as the work is done.
      if (mounted) await _updateWidget();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _presence.close();
    _launchIntents.dispose();
    _service?.upcomingRingingListenable.removeListener(_onUpcomingRingingChanged);
    _rescheduleDebounce?.cancel();
    _foregroundRing?.cancel();
    _widgetUpdate?.cancel();
    _coverTimeout?.cancel();
    super.dispose();
  }

  /// Android pauses a resumed activity ("inactive") to deliver a
  /// notification tap, and a pulled-down shade is "inactive" too: both are
  /// the foreground. Null: not reported yet (app starting).
  static bool _isForeground(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;

  void _onUpcomingRingingChanged() {
    if (mounted && _isForeground(WidgetsBinding.instance.lifecycleState)) _armForegroundRing();
  }

  /// While the app is open, shows the ringing screen when the next
  /// full-screen / alarm reminders fire (several may fire together).
  void _armForegroundRing() {
    _foregroundRing?.cancel();
    final now = ref.read(clockProvider)();
    final upcoming = ref.read(reminderServiceProvider).upcomingRinging.where((a) => a.fireAt.isAfter(now));
    if (upcoming.isEmpty) return;
    final at = upcoming.first.fireAt;
    final next = upcoming.where((a) => a.fireAt == at).toList();
    final delay = at.difference(now);
    // Far away: look again later (the app may stay open, as a wall calendar).
    if (delay > const Duration(hours: 12)) {
      _foregroundRing = Timer(const Duration(hours: 12), _armForegroundRing);
      return;
    }
    _foregroundRing = Timer(delay, () {
      if (!mounted) return;
      // The first one ends up on top.
      for (final alert in next.reversed) {
        _showRingScreen(alert);
      }
      // Let the system notification appear first, then look further.
      Timer(const Duration(seconds: 2), () {
        if (mounted) _scheduleReminders();
      });
    });
  }

  void _scheduleReminders() {
    _rescheduleDebounce?.cancel();
    _rescheduleDebounce = Timer(const Duration(milliseconds: 800), () async {
      if (!mounted) return;
      await _waitForBackgroundRefresh();
      if (!mounted) return;
      // The foreground ring is armed again when the upcoming alerts change.
      await ref.read(reminderServiceProvider).reschedule();
    });
  }

  void _updateWidgetSoon() {
    _widgetUpdate?.cancel();
    _widgetUpdate = Timer(const Duration(seconds: 1), _updateWidget);
  }

  Future<void> _updateWidget() async {
    _widgetUpdate?.cancel();
    _widgetUpdate = null;
    try {
      await ref.read(weekWidgetProvider).update(locale: _locale);
    } catch (e, stack) {
      // The app itself works without its widget.
      FlutterError.reportError(FlutterErrorDetails(exception: e, stack: stack, library: 'timefix'));
    }
  }

  /// A background refresh was at work when the app opened: lets it finish
  /// rather than doing the same at the same time, then shows its result.
  Future<void> _waitForBackgroundRefresh() async {
    var worked = true;
    try {
      worked =
          await RefreshHandshake.ask(RefreshHandshake.job, timeout: const Duration(seconds: 45));
    } catch (_) {
      // Stopped, or still at work: it may have saved a part.
    }
    if (worked && mounted) ref.read(dataRevisionProvider.notifier).bump();
  }

  Future<void> _startReminders() async {
    final platform = ref.read(reminderPlatformProvider);
    await platform.initialize(texts: ReminderService.texts(), onResponse: _onReminderResponse);
    final launch = await platform.takeLaunchResponse();
    if (launch != null) await _onReminderResponse(launch, launchedByAlert: true);
    await _showRingingAlarms();
    await _waitForBackgroundRefresh();
    if (!mounted) return;
    await ref.read(reminderServiceProvider).reschedule();
  }

  Future<void> _onReminderResponse(ReminderResponse response, {bool? launchedByAlert}) async {
    // Opened from the lock screen / another app: go back there afterwards.
    final background = launchedByAlert ?? !_isForeground(WidgetsBinding.instance.lifecycleState);
    final repeated = _isRepeated(response);
    // The first copy of a response may seem to come from the open app.
    _lastFromOutside = background || repeated && _lastFromOutside;
    if (repeated) {
      if (_lastFromOutside && _ringingIds.contains(response.alert.id)) _ringLaunchedByAlert = true;
      return;
    }
    final service = ref.read(reminderServiceProvider);
    final alert = await service.verify(response.alert);
    if (alert == null || !mounted) return;
    switch (response.action) {
      case ReminderAction.stop:
        await service.stop(alert);
      case ReminderAction.snooze:
        await service.snooze(alert);
      case ReminderAction.open:
        // A notification opened long after it fired has nothing to stop.
        final rings = alert.type != ReminderType.push &&
            (service.isRecent(alert) ||
                alert.type == ReminderType.alarm &&
                    await ref.read(reminderPlatformProvider).isRinging(alert.id) == true);
        if (rings) {
          if (_lastFromOutside) _ringLaunchedByAlert = true;
          _showRingScreen(alert);
        } else {
          await service.stop(alert);
          await _openEvent(alert);
        }
    }
  }

  static String _ringKey(ReminderAlert a) => '${a.id}@${a.fireAt.millisecondsSinceEpoch}';

  /// The response that launched the app may be delivered twice: as the launch
  /// response and by the callback.
  bool _isRepeated(ReminderResponse response) {
    final key = '${_ringKey(response.alert)} ${response.action.name}';
    final now = DateTime.now();
    final last = _lastResponse;
    _lastResponse = (key, now);
    return last != null && last.$1 == key && now.difference(last.$2) < const Duration(seconds: 2);
  }

  /// Opens the ringing screen of the alarms that ring without one: several
  /// went off together on a locked phone, or the app was opened from its icon.
  Future<void> _showRingingAlarms() async {
    if (!mounted) return;
    final ringing = await ref.read(reminderPlatformProvider).ringingAlerts();
    if (!mounted) return;
    if (ringing.isEmpty) _answered.clear();
    for (final alert in ringing.reversed) {
      if (_ringingIds.contains(alert.id) || _answered.contains(_ringKey(alert))) continue;
      _showRingScreen(alert);
    }
  }

  void _showRingScreen(ReminderAlert alert) {
    final navigator = appNavigatorKey.currentState;
    final platform = ref.read(reminderPlatformProvider);
    if (navigator == null) return;
    _uncover();
    if (_ringingIds.contains(alert.id)) {
      // Already displayed (opened in the app, then the notification tapped).
      platform.enterRing();
      return;
    }
    _ringingIds.add(alert.id);
    final settings = ref.read(reminderSettingsProvider);
    final service = ref.read(reminderServiceProvider);
    navigator
        .push(AlarmRingRoute(
          builder: (_) => AlarmRingScreen(
            reminder: RingingReminder(
              notificationId: alert.id,
              type: alert.type,
              title: alert.title,
              start: alert.start,
              end: alert.end,
              allDay: alert.allDay,
              location: alert.location,
              eventId: alert.eventId,
            ),
            snoozeMinutes: settings.snoozeMinutes,
            autoStop: Duration(minutes: settings.autoStopMinutes),
            onStop: () => service.stop(alert),
            onSnooze: () => service.snooze(alert),
            // A full-screen reminder just stays in the notification shade.
            onUnanswered: alert.type == ReminderType.alarm ? () => service.expire(alert) : null,
            onOpenEvent: alert.eventId == 'test'
                ? null
                : () async {
                    await _openEvent(alert);
                    await _showRingingAlarms();
                  },
            isStillRinging:
                alert.type == ReminderType.alarm ? () => platform.isRinging(alert.id) : null,
            isLocked: settings.lockScreenDetails ? null : platform.isDeviceLocked,
            onShown: platform.enterRing,
          ),
        ))
        .then((result) async {
      _ringingIds.remove(alert.id);
      _answered.add(_ringKey(alert));
      if (_ringingIds.isEmpty) _hideBehindCover(navigator);
      if (result == AlarmRingScreen.openedEvent) {
        _ringOpenedEvent = true;
      } else if (_ringingIds.isEmpty) {
        await _showRingingAlarms();
      }
      if (_ringingIds.isNotEmpty) return;
      // Back to the lock screen / previous app, unless the user went on to
      // the event.
      final background = _ringLaunchedByAlert && !_ringOpenedEvent;
      _ringLaunchedByAlert = false;
      _ringOpenedEvent = false;
      await platform.leaveRing(background: background);
      // An iPhone app cannot send itself to the background: it is shown again.
      if (background && await platform.isDeviceLocked()) {
        _coverTimeout = Timer(const Duration(seconds: 2), _uncoverIfUnlocked);
      } else {
        await _uncoverIfUnlocked();
      }
    });
  }

  void _hideBehindCover(NavigatorState navigator) {
    if (_cover != null) return;
    final cover = OverlayEntry(builder: (_) => const ColoredBox(color: AlarmRingScreen.background));
    navigator.overlay?.insert(cover);
    _cover = cover;
  }

  void _uncover() {
    _coverTimeout?.cancel();
    _cover?.remove();
    _cover?.dispose();
    _cover = null;
  }

  /// The app stays in front when the user opens the event, or when Android
  /// did not send it back. Otherwise it is uncovered when it is opened again.
  Future<void> _uncoverIfUnlocked() async {
    if (!mounted || !_isForeground(WidgetsBinding.instance.lifecycleState)) return;
    if (!await ref.read(reminderPlatformProvider).isDeviceLocked()) _uncover();
  }

  void _openLaunchRequest(LaunchRequest request) {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) return;
    // An alarm that rings comes first, except before what another app gave.
    if (_ringingIds.isNotEmpty && request is! NewEventRequest) return;
    switch (request) {
      case NewEventRequest():
        _openNewEvent(navigator, request);
      case OpenDayRequest():
        _backToCalendar(navigator);
        _showDay(request.day, week: request.week);
      case OpenEventRequest():
        _backToCalendar(navigator);
        unawaited(_showEvent(request.eventId, request.start, request.end, day: request.day).then((shown) {
          final day = request.day;
          if (!shown && day != null && mounted) _showDay(day);
        }));
    }
  }

  void _showDay(DateTime day, {bool week = false}) {
    final view = ref.read(activeViewProvider.notifier);
    week ? view.openWeek(day) : view.openDay(day);
  }

  /// Closes what was opened over the calendar, the menu included, except an
  /// unsaved event.
  void _backToCalendar(NavigatorState navigator) => navigator.popUntil((route) => route.isFirst
      ? !route.willHandlePopInternally
      : route.popDisposition == RoutePopDisposition.doNotPop);

  /// Opens the editor for an event proposed by another app or a file.
  void _openNewEvent(NavigatorState navigator, NewEventRequest request) {
    final l10n = AppLocalizations.of(navigator.context);
    final draft = request.draft;
    if (draft != null) {
      navigator.push(MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => EventEditorScreen(draft: draft),
      ));
    }
    if (draft == null || request.severalEvents) {
      ScaffoldMessenger.of(navigator.context).showSnackBar(
          SnackBar(content: Text(draft == null ? l10n.fileWithoutEvent : l10n.fileWithSeveralEvents)));
    }
  }

  Future<void> _openEvent(ReminderAlert alert) =>
      _showEvent(alert.eventId, alert.start, alert.end);

  /// Opens the details of an occurrence. False when its event does not exist
  /// any more. [day] is a day of the occurrence.
  Future<bool> _showEvent(String eventId, DateTime start, DateTime end, {DateTime? day}) async {
    final event = await ref.read(repositoryProvider).getEvent(eventId);
    final navigator = appNavigatorKey.currentState;
    if (event == null || navigator == null) return false;
    // The widget may have been written in another time zone, where the same days
    // start at another moment, or before a change of the event.
    if (event.allDay && !event.isRecurring) {
      (start, end) = (event.start, event.end);
    } else if (event.allDay && day != null) {
      int distance((DateTime, DateTime) times) => times.$1.difference(start).inMinutes.abs();
      final times = [...const RecurrenceExpander().occurrences(event, dayRange(day))]
        ..sort((a, b) => distance(a).compareTo(distance(b)));
      if (times.isNotEmpty) {
        (start, end) = times.first;
      } else if (start != dateOnly(start)) {
        (start, end) = (dateOnly(day), dayFrom(day, 1));
      }
    }
    final calendar = (await ref.read(calendarsProvider.future)).where((c) => c.id == event.calendarId).firstOrNull;
    final occurrence = EventOccurrence(
      event: event,
      start: start,
      end: end,
      color: event.color ?? calendar?.color ?? Colors.blue,
    );
    unawaited(navigator
        .push(MaterialPageRoute<void>(builder: (_) => EventDetailsScreen(occurrence: occurrence))));
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (locale != _locale) {
      _locale = locale;
      _updateWidgetSoon();
    }
    if (_started) return;
    _started = true;
    final name = AppLocalizations.of(context).myCalendar;
    // Any change to events, calendars or reminder settings reschedules alerts.
    ref.listenManual(dataRevisionProvider, (_, _) {
      _scheduleReminders();
      _updateWidgetSoon();
    });
    ref.listenManual(settingsProvider.select((s) => (s.firstWeekday, s.showDeclined)),
        (_, _) => _updateWidgetSoon());
    ref.listenManual(todayProvider, (_, _) => _updateWidgetSoon());
    ref.listenManual(reminderSettingsProvider, (_, _) => _scheduleReminders());
    ref.listenManual(reminderSettingsProvider.select((s) => s.backgroundRefresh),
        (_, enabled) => ref.read(backgroundRefreshProvider).setEnabled(enabled), fireImmediately: true);
    final service = ref.read(reminderServiceProvider);
    service.upcomingRingingListenable.addListener(_onUpcomingRingingChanged);
    _service = service;
    Future(() async {
      // On first launch, the user chooses first: see [StartScreen].
      if (ref.read(settingsProvider).onboardingDone &&
          (await ref.read(repositoryProvider).getSources()).isEmpty) {
        await ref.read(syncServiceProvider).ensureLocalCalendar(name);
        ref.read(dataRevisionProvider.notifier).bump();
      }
      unawaited(_launchIntents.listen(_openLaunchRequest));
      try {
        await _startReminders();
      } catch (e, stack) {
        // The accounts are synchronised all the same.
        FlutterError.reportError(FlutterErrorDetails(exception: e, stack: stack, library: 'timefix'));
      }
      if (!mounted) return;
      if (widget.syncOnStart) {
        await ref.read(syncControllerProvider.notifier).syncAll();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _foregroundRing?.cancel();
      // The home screen is what the user looks at next.
      if (_widgetUpdate != null) unawaited(_updateWidget());
    }
    if (state == AppLifecycleState.resumed) {
      _uncover();
      _onResumed();
    }
  }

  /// Back in the foreground: the phone may have changed time zone or
  /// permissions, and remote calendars their events.
  Future<void> _onResumed() async {
    ref.invalidate(reminderPermissionsProvider);
    final moved = await refreshDeviceTimeZone();
    if (!mounted) return;
    if (moved) ref.read(dataRevisionProvider.notifier).bump();
    await _showRingingAlarms();
    if (!mounted) return;
    _scheduleReminders();
    if (!widget.syncOnStart) return;
    await _waitForBackgroundRefresh();
    if (mounted) await ref.read(syncControllerProvider.notifier).syncAll();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
