import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../domain/reminders.dart';
import '../format.dart';

/// Information shown on the ringing / full-screen reminder screen.
class RingingReminder {
  const RingingReminder({
    required this.notificationId,
    required this.type,
    required this.title,
    required this.start,
    required this.end,
    required this.allDay,
    this.location,
    this.eventId,
  });

  final int notificationId;
  final ReminderType type;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String? location;
  final String? eventId;
}

/// Opens [AlarmRingScreen] without animation: once it is drawn, the native
/// side uncovers the app over the lock screen, and the calendar must not show
/// behind a page that is still sliding in.
class AlarmRingRoute extends MaterialPageRoute<String> {
  AlarmRingRoute({required super.builder}) : super(fullscreenDialog: true);

  @override
  Duration get transitionDuration => Duration.zero;
}

/// Full-screen page shown for alarm and full-screen reminders, over the lock
/// screen. Alarms keep ringing until "Stop" (or the auto-stop delay).
class AlarmRingScreen extends StatefulWidget {
  const AlarmRingScreen({
    super.key,
    required this.reminder,
    required this.snoozeMinutes,
    required this.autoStop,
    required this.onStop,
    required this.onSnooze,
    this.onUnanswered,
    this.onOpenEvent,
    this.isStillRinging,
    this.isLocked,
    this.onShown,
  });

  final RingingReminder reminder;
  final int snoozeMinutes;
  final Duration autoStop;
  final Future<void> Function() onStop;
  final Future<void> Function() onSnooze;

  /// Called when nobody answered within [autoStop], before the screen closes.
  final Future<void> Function()? onUnanswered;
  final Future<void> Function()? onOpenEvent;

  /// Polled every second. Once it has returned true, a false means the alarm
  /// was stopped elsewhere (notification, watch, auto-stop) and the screen
  /// closes by itself. Null means "unknown".
  final Future<bool?> Function()? isStillRinging;

  /// Given when the event must not be readable on the lock screen: its title
  /// and location stay hidden as long as this returns true.
  final Future<bool> Function()? isLocked;

  /// Called once the screen is displayed.
  final VoidCallback? onShown;

  static const background = Color(0xFF0B1F3A);

  /// Route result when the user chose to open the event.
  static const openedEvent = 'open';

  @override
  State<AlarmRingScreen> createState() => _AlarmRingScreenState();
}

class _AlarmRingScreenState extends State<AlarmRingScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900))..repeat(reverse: true);
  Timer? _clock;
  Timer? _autoStop;
  bool _closing = false;
  bool _seenRinging = false;
  late bool _hidden = widget.isLocked != null;

  bool get _isAlarm => widget.reminder.type == ReminderType.alarm;

  @override
  void initState() {
    super.initState();
    _checkLocked();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      setState(() {});
      _checkLocked();
      final check = widget.isStillRinging;
      if (check == null || _closing) return;
      // The system notification may be posted slightly after this screen
      // opens: only a ringing alarm that stopped closes the screen.
      final ringing = await check();
      if (ringing == true) {
        _seenRinging = true;
      } else if (ringing == false && _seenRinging && mounted) {
        _close(() async {});
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onShown?.call());
    _autoStop = Timer(widget.autoStop, () => _close(widget.onUnanswered ?? () async {}));
    if (_isAlarm) HapticFeedback.heavyImpact();
  }

  Future<void> _checkLocked() async {
    final check = widget.isLocked;
    if (check == null) return;
    final locked = await check();
    if (mounted && locked != _hidden) setState(() => _hidden = locked);
  }

  @override
  void dispose() {
    _clock?.cancel();
    _autoStop?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  /// Runs [action], closes this screen (returning [result] to the route),
  /// then runs [after] (which may push another route).
  Future<void> _close(Future<void> Function() action,
      {Future<void> Function()? after, String? result}) async {
    if (_closing) return;
    _closing = true;
    try {
      await action();
    } finally {
      if (mounted) _removeOwnRoute(result);
    }
    if (after != null) await after();
  }

  /// Removes this screen's route, even when another route (a second ringing
  /// screen, an event opened from a notification) is above it.
  void _removeOwnRoute(String? result) {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      if (navigator.canPop()) navigator.pop(result);
    } else {
      navigator.removeRoute(route, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AlarmRingScreen.background,
        body: SafeArea(
          // In landscape and with large text, what does not fit scrolls: the
          // buttons that stop the noise always stay visible.
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxHeight < 480;
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: 24, vertical: compact ? 12 : 32),
                child: Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, space) => SingleChildScrollView(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(minHeight: space.maxHeight, minWidth: space.maxWidth),
                            child: _information(context, compact: compact),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _buttons(context),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  static const _foreground = Colors.white;

  Widget _information(BuildContext context, {required bool compact}) {
    final l10n = context.l10n;
    final r = widget.reminder;
    final now = DateTime.now();
    final time = r.allDay
        ? l10n.allDay
        : '${formatTime(context, r.start)} – ${formatTime(context, r.end)}';
    final title = _hidden
        ? l10n.reminderDetailsHidden
        : r.title.trim().isEmpty
            ? l10n.noTitle
            : r.title;
    return Column(
      mainAxisAlignment: compact ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween,
      children: [
        Column(
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                formatTime(context, now),
                style: TextStyle(color: _foreground, fontSize: compact ? 36 : 64, fontWeight: FontWeight.w300),
              ),
            ),
            Text(
              capitalize(DateFormat.MMMMEEEEd(context.localeName).format(now)),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 16),
            ),
          ],
        ),
        if (!compact)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: ScaleTransition(
              scale: Tween(begin: 0.92, end: 1.08)
                  .animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
              child: Container(
                width: 112,
                height: 112,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.12),
                ),
                child: Icon(_isAlarm ? Icons.alarm : Icons.event, color: _foreground, size: 56),
              ),
            ),
          )
        else
          const SizedBox(height: 12),
        Column(
          children: [
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _foreground, fontSize: 28, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 8),
            Text(time,
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 18)),
            if (!_hidden && (r.location?.isNotEmpty ?? false)) ...[
              const SizedBox(height: 4),
              Text(r.location!,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 16)),
            ],
          ],
        ),
      ],
    );
  }

  /// "Snooze", "Stop" and "Open event". Their text grows less than the rest
  /// with the text size of the phone, so that they always fit.
  Widget _buttons(BuildContext context) {
    final l10n = context.l10n;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.4,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _foreground,
                    side: const BorderSide(color: Colors.white54),
                    padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 8),
                  ),
                  icon: const Icon(Icons.snooze),
                  label: Text(l10n.alarmSnooze(widget.snoozeMinutes), textAlign: TextAlign.center),
                  onPressed: () => _close(widget.onSnooze),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: _foreground,
                    foregroundColor: AlarmRingScreen.background,
                    padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 8),
                  ),
                  icon: Icon(_isAlarm ? Icons.alarm_off : Icons.close),
                  label: Text(_isAlarm ? l10n.alarmStop : l10n.alarmDismiss),
                  onPressed: () => _close(widget.onStop),
                ),
              ),
            ],
          ),
          if (widget.onOpenEvent != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton(
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                onPressed: () =>
                    _close(widget.onStop, after: widget.onOpenEvent, result: AlarmRingScreen.openedEvent),
                child: Text(l10n.openEvent),
              ),
            ),
        ],
      ),
    );
  }
}
