import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../state/clock.dart';
import '../../state/providers.dart';
import '../../state/settings.dart';
import '../format.dart';
import '../navigation.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Searches events by title, location or description. Results start with
/// today's and the next ones, then the past ones, latest first.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

typedef _Results = ({List<EventOccurrence> upcoming, List<EventOccurrence> past});

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _controller = TextEditingController();
  Timer? _debounce;
  _Results? _results;

  /// Number of the last search: the answers of the previous ones are ignored.
  int _request = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String query) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), _search);
  }

  Future<void> _search() async {
    final request = ++_request;
    final query = _controller.text;
    if (query.trim().isEmpty) {
      setState(() => _results = null);
      return;
    }
    final calendars = await ref.read(calendarsProvider.future);
    if (!mounted) return;
    final visible = {for (final c in calendars) if (c.visible) c.id: c};
    final events = await ref.read(repositoryProvider).searchEvents(query, visible.keys.toSet());
    if (!mounted || request != _request) return;
    final today = dateOnly(ref.read(clockProvider)());
    final showDeclined = ref.read(settingsProvider).showDeclined;
    final upcoming = <EventOccurrence>[], past = <EventOccurrence>[];
    for (final e in events) {
      if (e.isDeclined && !showDeclined) continue;
      if (_next(e, visible, today) case final next?) {
        upcoming.add(next);
      } else if (_last(e, visible, today) case final last?) {
        past.add(last);
      }
    }
    upcoming.sort(compareOccurrences);
    past.sort((a, b) => compareOccurrences(b, a));
    setState(() => _results = (upcoming: upcoming, past: past));
  }

  /// First occurrence from [today] on. Most series repeat at least once a
  /// year; the others are looked for further away.
  static EventOccurrence? _next(CalendarEvent e, Map<String, CalendarInfo> calendars, DateTime today) {
    for (final years in const [1, 11]) {
      final to = DateTime(today.year + years, today.month, today.day + 1);
      // A single event is found wherever it is.
      final range = DateRange(today, !e.isRecurring && e.end.isAfter(to) ? addDays(e.end, 1) : to);
      if (expandEvents([e], calendars, range).firstOrNull case final next?) return next;
    }
    return null;
  }

  /// Last occurrence before [today]. Looked for from the end: only so many
  /// occurrences of a series are computed at once.
  static EventOccurrence? _last(CalendarEvent e, Map<String, CalendarInfo> calendars, DateTime today) {
    for (var to = today; to.isAfter(e.start);) {
      final from = DateTime(to.year - 5, to.month, to.day);
      if (expandEvents([e], calendars, DateRange(from, to)).lastOrNull case final last?) return last;
      to = from;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // An event opened from the results may have been changed or deleted.
    ref.listen(dataRevisionProvider, (_, _) => _search());
    final results = _results;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(hintText: l10n.searchHint, border: InputBorder.none),
        ),
      ),
      body: results == null
          ? const SizedBox.shrink()
          : results.upcoming.isEmpty && results.past.isEmpty
              ? Center(
                  child: Text(l10n.noResults,
                      style: TextStyle(color: Theme.of(context).colorScheme.mutedText)))
              : CustomScrollView(
                  slivers: [
                    const SliverToBoxAdapter(child: SizedBox(height: 8)),
                    _OccurrenceList(results.upcoming),
                    if (results.past.isNotEmpty) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
                          child: Text(
                            l10n.searchPast,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(color: Theme.of(context).colorScheme.primary),
                          ),
                        ),
                      ),
                      _OccurrenceList(results.past),
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 24)),
                  ],
                ),
    );
  }
}

/// Occurrences with the date above the first one of each day.
class _OccurrenceList extends StatelessWidget {
  const _OccurrenceList(this.occurrences);

  final List<EventOccurrence> occurrences;

  @override
  Widget build(BuildContext context) => SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        sliver: SliverList.builder(
          itemCount: occurrences.length,
          itemBuilder: (context, i) {
            final o = occurrences[i];
            final showDate = i == 0 || !isSameDay(occurrences[i - 1].start, o.start);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (showDate)
                  Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 6),
                    child: Text(formatLongDate(context, o.start),
                        style: Theme.of(context).textTheme.titleSmall),
                  ),
                EventCard(occurrence: o, onTap: () => openEventDetails(context, o)),
              ],
            );
          },
        ),
      );
}
