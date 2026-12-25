import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../format.dart';
import '../widgets/sync_banner.dart';
import '../reminders/reminder_permission_banner.dart';
import '../navigation.dart';
import '../search/search_screen.dart';
import '../views/month/month_view.dart';
import '../views/schedule/schedule_view.dart';
import '../views/week/grid_block.dart';
import '../views/week/week_view.dart';
import 'app_drawer.dart';
import 'mini_month.dart';

/// Smallest window with a side pane instead of the drawer: a tablet, but not a
/// phone in landscape, which has no height to spare.
const _wideWindow = Size(840, 480);

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// The month calendar under the title is open.
  bool _miniCalendarOpen = false;

  /// The side pane of wide windows is shown.
  bool _paneOpen = true;

  /// Keep the state of the views (scroll position) when the layout around
  /// them changes: rotation, foldable phone, side pane.
  final _viewKeys = {for (final mode in CalendarViewMode.values) mode: GlobalKey()};

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Timers do not run while the phone sleeps: the day may have changed.
    _lifecycle = AppLifecycleListener(onResume: () {
      ref.read(todayProvider.notifier).refresh();
      ref.invalidate(currentMinuteProvider);
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _jumpTo(DateTime date) {
    setState(() => _miniCalendarOpen = false);
    ref.read(jumpProvider.notifier).jumpTo(date);
  }

  Future<void> _createEvent() async {
    final block = ref.read(gridBlockProvider);
    if (block != null && block.isNew) {
      await openEventEditor(context, start: block.start, end: block.end);
      if (mounted) ref.read(gridBlockProvider.notifier).clear();
      return;
    }
    await openEventEditor(context,
        start: defaultEventStart(ref.read(focusedDateProvider), ref.read(clockProvider)()));
  }

  /// "Back" undoes the last thing opened over the main view, one at a time.
  void _onBack() {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else if (_miniCalendarOpen) {
      setState(() => _miniCalendarOpen = false);
    } else if (ref.read(gridBlockProvider) != null) {
      ref.read(gridBlockProvider.notifier).clear();
    } else {
      ref.read(activeViewProvider.notifier).back();
    }
  }

  Widget _view(CalendarViewMode mode) {
    final key = _viewKeys[mode];
    return switch (mode) {
      CalendarViewMode.schedule => ScheduleView(key: key),
      CalendarViewMode.day => WeekView(key: key, dayCount: 1),
      CalendarViewMode.threeDays => WeekView(key: key, dayCount: 3),
      CalendarViewMode.week => WeekView(key: key),
      CalendarViewMode.month => MonthView(key: key),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = ref.watch(activeViewProvider);
    final chosenMode = ref.watch(settingsProvider.select((s) => s.viewMode));
    final focused = ref.watch(focusedDateProvider);
    final today = ref.watch(todayProvider);
    final syncing = ref.watch(syncControllerProvider.select((s) => s.running));
    final hasBlock = ref.watch(gridBlockProvider.select((b) => b != null));
    final window = MediaQuery.sizeOf(context);
    final wide = window.width >= _wideWindow.width && window.height >= _wideWindow.height;
    // The pane has its own month calendar.
    final titleOpensCalendar = !wide || !_paneOpen;
    final miniCalendarOpen = _miniCalendarOpen && titleOpensCalendar;

    ref.listen(syncControllerProvider, (prev, next) {
      final report = next.lastReport;
      if (prev?.running != true || next.running || report == null) return;
      // Nobody sees the syncs of a hidden app, and their messages would all wait
      // for its return. It syncs again then.
      if (report.hasErrors && WidgetsBinding.instance.framesEnabled) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.syncFailed(report.errors.length))),
        );
      }
    });

    return PopScope(
      canPop: mode == chosenMode && !hasBlock && !miniCalendarOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        key: _scaffoldKey,
        drawer: wide ? null : const AppDrawer(),
        appBar: AppBar(
          titleSpacing: 0,
          leading: IconButton(
            tooltip: l10n.openMenu,
            icon: const Icon(Icons.menu),
            onPressed: () => wide
                ? setState(() => _paneOpen = !_paneOpen)
                : _scaffoldKey.currentState!.openDrawer(),
          ),
          title: _MonthTitle(
            date: focused,
            open: miniCalendarOpen,
            onTap: titleOpensCalendar
                ? () => setState(() => _miniCalendarOpen = !_miniCalendarOpen)
                : null,
          ),
          actions: [
            if (wide) ...[
              _ViewSwitcher(selected: mode),
              const SizedBox(width: 8),
            ],
            IconButton(
              tooltip: l10n.search,
              icon: const Icon(Icons.search),
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute<void>(builder: (_) => const SearchScreen())),
            ),
            IconButton(
              tooltip: l10n.goToToday,
              onPressed: () => _jumpTo(today),
              icon: _TodayIcon(day: today.day),
            ),
            const SizedBox(width: 4),
          ],
          bottom: syncing
              ? const PreferredSize(
                  preferredSize: Size.fromHeight(2),
                  child: LinearProgressIndicator(minHeight: 2),
                )
              : null,
        ),
        body: SafeArea(
          // The views draw behind the navigation bar, and leave room for it at
          // the end of their content.
          top: false,
          bottom: false,
          child: Column(
            children: [
              const SyncBanner(),
              const ReminderPermissionBanner(),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (wide && _paneOpen) _SidePane(selected: focused, onDateSelected: _jumpTo),
                    Expanded(
                      child: _WithMiniCalendar(
                        open: miniCalendarOpen,
                        selected: focused,
                        onSelected: _jumpTo,
                        onDismiss: () => setState(() => _miniCalendarOpen = false),
                        child: _view(mode),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton(
          tooltip: l10n.newEvent,
          onPressed: _createEvent,
          child: const Icon(Icons.add, size: 30),
        ),
      ),
    );
  }
}

/// Month of the view. Opens the month calendar when [onTap] is given.
class _MonthTitle extends StatelessWidget {
  const _MonthTitle({required this.date, required this.open, required this.onTap});

  final DateTime date;
  final bool open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final text = Text(formatMonthTitle(context, date), overflow: TextOverflow.ellipsis);
    if (onTap == null) {
      return Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: text);
    }
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        button: true,
        expanded: open,
        hint: context.l10n.chooseDate,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
            padding: const EdgeInsets.only(left: 12, right: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: text),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: const Icon(Icons.arrow_drop_down),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The month calendar above the view, which moves down, or over it when there
/// is not enough height for both (phone in landscape).
class _WithMiniCalendar extends StatelessWidget {
  const _WithMiniCalendar({
    required this.open,
    required this.selected,
    required this.onSelected,
    required this.onDismiss,
    required this.child,
  });

  final bool open;
  final DateTime selected;
  final ValueChanged<DateTime> onSelected;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final over = constraints.maxHeight < 520;
        final calendar = AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: open
              ? Padding(
                  padding: EdgeInsets.only(top: over ? 12 : 0, bottom: 8),
                  child: MiniMonthPicker(selected: selected, onSelected: onSelected),
                )
              : const SizedBox(width: double.infinity),
        );
        return Stack(
          children: [
            Column(
              children: [
                if (!over) calendar,
                Expanded(child: child),
              ],
            ),
            if (over && open)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: onDismiss,
                ),
              ),
            if (over)
              Positioned(
                top: 0,
                left: 0,
                width: 400,
                child: Material(
                  elevation: open ? 3 : 0,
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(20)),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(primary: false, child: calendar),
                ),
              ),
          ],
        );
      });
}

/// Wide windows: the month calendar and the calendars stay beside the view.
class _SidePane extends StatelessWidget {
  const _SidePane({required this.selected, required this.onDateSelected});

  final DateTime selected;
  final ValueChanged<DateTime> onDateSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 312,
        child: ListView(
          primary: false,
          children: [
            const SizedBox(height: 8),
            MiniMonthPicker(selected: selected, onSelected: onDateSelected),
            const SizedBox(height: 16),
            const MenuItems(),
          ],
        ),
      );
}

/// The views as buttons of the app bar.
class _ViewSwitcher extends ConsumerWidget {
  const _ViewSwitcher({required this.selected});
  final CalendarViewMode selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: SegmentedButton<CalendarViewMode>(
          showSelectedIcon: false,
          segments: [
            for (final view in viewChoices(context.l10n))
              ButtonSegment(value: view.mode, label: Text(view.label)),
          ],
          selected: {selected},
          onSelectionChanged: (modes) =>
              ref.read(activeViewProvider.notifier).select(modes.single),
        ),
      );
}

/// Calendar-shaped icon showing today's day number.
class _TodayIcon extends StatelessWidget {
  const _TodayIcon({required this.day});
  final int day;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return SizedBox(
      width: 24,
      height: 24,
      child: ExcludeSemantics(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Icon(Icons.calendar_today_outlined, color: color),
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                '$day',
                // Part of the icon, which keeps its size.
                textScaler: TextScaler.noScaling,
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
