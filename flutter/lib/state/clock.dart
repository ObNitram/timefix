import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/date_utils.dart';

/// The current time. Overridden in tests, so that they do not depend on the
/// day they run.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Today's date (local midnight). Changes at midnight while the app is open;
/// [refresh] is called when it comes back to the foreground, because timers
/// do not run while the device sleeps.
class Today extends Notifier<DateTime> {
  Timer? _timer;

  @override
  DateTime build() {
    ref.onDispose(() => _timer?.cancel());
    final now = ref.watch(clockProvider)();
    _arm(now);
    return dateOnly(now);
  }

  void refresh() {
    final now = ref.read(clockProvider)();
    _arm(now);
    final today = dateOnly(now);
    if (today != state) state = today;
  }

  void _arm(DateTime now) {
    _timer?.cancel();
    // The next local midnight is not always 24 hours away (DST).
    final wait = addDays(dateOnly(now), 1).difference(now);
    _timer = Timer(wait + const Duration(seconds: 1), refresh);
  }
}

final todayProvider = NotifierProvider<Today, DateTime>(Today.new);

/// The current time, renewed at every minute ("now" line, past events).
class CurrentMinute extends Notifier<DateTime> {
  Timer? _timer;

  @override
  DateTime build() {
    ref.onDispose(() => _timer?.cancel());
    return _read(ref.watch(clockProvider));
  }

  DateTime _read(DateTime Function() clock) {
    final now = clock();
    _timer = Timer(Duration(seconds: 60 - now.second), () => state = _read(clock));
    return DateTime(now.year, now.month, now.day, now.hour, now.minute);
  }
}

final currentMinuteProvider =
    NotifierProvider<CurrentMinute, DateTime>(CurrentMinute.new, isAutoDispose: true);
