using System.Text.RegularExpressions;
using Ical.Net;
using Ical.Net.DataTypes;
using Ical.Net.Evaluation;
using NodaTime;

namespace TimeFix.Server.CalDav;

/// <summary>
/// The occurrences of a component cannot be computed: unknown rule, or too
/// much work. Callers fall back to an answer that hides nothing.
/// </summary>
public class RecurrenceNotSupportedException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>
/// Time one request may spend on recurrences, over all its objects. It only runs
/// between <see cref="Start"/> and <see cref="Stop"/>: a client with a slow
/// connection must get the same answer as the others.
/// </summary>
public sealed class RecurrenceBudget(TimeProvider time)
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(5);
    private TimeSpan _before;
    private long? _start;

    public bool IsSpent => Elapsed > Limit;

    private TimeSpan Elapsed => _start is { } start ? _before + time.GetElapsedTime(start) : _before;

    public void Start() => _start = time.GetTimestamp();

    public void Stop() => (_before, _start) = (Elapsed, null);
}

/// <summary>
/// One occurrence. <paramref name="Slot"/> is its place in the series, which
/// becomes its RECURRENCE-ID; null outside a series.
/// </summary>
public readonly record struct IcsOccurrence(IcsTime Start, IcsTime End, IcsTime? Slot = null)
{
    /// <summary>
    /// RFC 4791 §9.9: an occurrence without duration counts when it is inside
    /// the range, start included.
    /// </summary>
    public bool Overlaps(long from, long to)
    {
        var (start, end) = (Start.EarliestMs, End.LatestMs);
        return start < to && (end > from || (end == from && start == end));
    }
}

/// <summary>
/// Finds the occurrences of the components of one calendar object.
///
/// Recurrence rules are evaluated by Ical.Net on the wall clock of DTSTART.
/// Zones, extra dates, exceptions and modified occurrences are handled here,
/// because they may be written in another zone than DTSTART.
/// </summary>
public sealed partial class OccurrenceFinder(IcsComponent calendar, DateTimeZone? floating, RecurrenceBudget budget)
{
    /// <summary>Steps one rule may take: an hourly series can run for 20 years.</summary>
    private const int MaxSteps = 200_000;

    private const int MaxRuleLength = 2000;

    /// <summary>An occurrence on 29 February can be eight years after the previous one (e.g. around 2100).</summary>
    private static readonly EvaluationOptions Options = new() { MaxUnmatchedIncrementsLimit = 3000 };

    private const long DayMs = 86_400_000;
    private static readonly DateTime MinWall = new(2, 1, 1);
    private static readonly DateTime MaxWall = new(9998, 12, 31, 23, 59, 59);

    [GeneratedRegex("(?:^|;)UNTIL=([^;]*)", RegexOptions.IgnoreCase)]
    private static partial Regex Until();

    public IcsZones Zones { get; } = new(calendar, floating);

    /// <summary>True for the main component of a series, false for its modified occurrences.</summary>
    public static bool IsSeries(IcsComponent c) => !c.Has("RECURRENCE-ID") && (c.Has("RRULE") || c.Has("RDATE"));

    /// <summary>A modified occurrence that also changes those after it (RFC 5545 §3.2.13).</summary>
    public static bool ChangesFollowing(IcsComponent c) => c.Property("RECURRENCE-ID")?.Parameter("RANGE") is not null;

    /// <summary>
    /// Occurrences of <paramref name="component"/> that may overlap [from, to),
    /// not sorted. Dates without a known zone match within 14 hours.
    /// </summary>
    /// <exception cref="RecurrenceNotSupportedException"/>
    public IEnumerable<IcsOccurrence> Find(IcsComponent component, long from, long to)
    {
        if (Zones.Time(component.Property("DTSTART")) is not { } start) yield break;
        var length = Length(component, start);
        if (!IsSeries(component))
        {
            var single = new IcsOccurrence(start, Guard(() => start.Add(length)),
                Zones.Time(component.Property("RECURRENCE-ID")));
            if (single.Overlaps(from, to)) yield return single;
            yield break;
        }
        // It moves all the occurrences that follow, not only its own place.
        if (Calendar.Components.Any(c => c.Name == component.Name && ChangesFollowing(c)))
            throw new RecurrenceNotSupportedException("RANGE is not supported");

        var excluded = new Exclusions(this, component);
        var seen = new HashSet<long>();
        foreach (var (slot, end) in Slots(component, start, length, from, to))
        {
            if (budget.IsSpent) throw new RecurrenceNotSupportedException("Too much time spent on recurrences");
            if (!seen.Add(slot.Ms) || excluded.Contains(slot)) continue;
            var occurrence = new IcsOccurrence(slot, end ?? Guard(() => slot.Add(length)), slot);
            if (occurrence.Overlaps(from, to)) yield return occurrence;
        }
    }

    /// <summary>Places of a series before exceptions: DTSTART, then RDATE, then RRULE.</summary>
    private IEnumerable<(IcsTime Slot, IcsTime? End)> Slots(
        IcsComponent component, IcsTime start, IcsDuration length, long from, long to)
    {
        yield return (start, null);
        foreach (var property in component.Properties.Where(p => p.Name == "RDATE"))
        {
            var zone = Zones.Zone(property);
            foreach (var value in property.Value.Split(','))
            {
                // A period is "start/end" or "start/duration".
                var parts = value.Split('/');
                if (IcsTime.Parse(parts[0], zone) is not { } slot) continue;
                IcsTime? end = parts.Length < 2 ? null
                    : IcsDuration.Parse(parts[1]) is { } d ? Guard(() => slot.Add(d))
                    : IcsTime.Parse(parts[1], zone);
                yield return (slot, end);
            }
        }
        foreach (var property in component.Properties.Where(p => p.Name == "RRULE"))
        {
            foreach (var wall in RuleTimes(property.Value, start, length, from, to))
            {
                var slot = start with { Wall = wall };
                if (slot.EarliestMs >= to) break;
                yield return (slot, null);
            }
        }
    }

    private IEnumerable<DateTime> RuleTimes(string text, IcsTime start, IcsDuration length, long from, long to)
    {
        var rule = Guard(() => ParseRule(text, start));

        // The evaluator works on the wall clock: 26 hours cover any UTC offset
        // and the change of duration of a day with a clock change.
        var firstWall = Wall(Subtract(from, Math.Max(0, length.TotalMs) + 26 * 3600 * 1000L));
        var lastWall = Wall(to == long.MaxValue ? to : to + DayMs);
        CheckCost(rule, start.Wall, firstWall, lastWall);

        using var periods = Guard(() => new RecurrencePatternEvaluator(rule)
            .Evaluate(new CalDateTime(start.Wall, null, !start.IsDate),
                firstWall > start.Wall ? new CalDateTime(firstWall, null) : null, Options)
            .GetEnumerator());
        for (var steps = 0; Guard(periods.MoveNext); steps++)
        {
            if (steps > MaxSteps) throw new RecurrenceNotSupportedException("Too many occurrences");
            yield return periods.Current.StartTime.Value;
        }
    }

    private RecurrenceRule ParseRule(string text, IcsTime start)
    {
        if (text.Length > MaxRuleLength) throw new RecurrenceNotSupportedException("Rule too long");
        var rule = new RecurrenceRule(Until().Replace(text.Trim(), "").TrimStart(';'));
        if (Until().Match(text) is not { Success: true } m) return rule;

        var until = IcsTime.Parse(m.Groups[1].Value.Trim(), start.Zone) ??
                    throw new RecurrenceNotSupportedException("Invalid UNTIL");
        // UNTIL is in UTC, the evaluator is not. A date means that whole day.
        // "Never" is sometimes written as the last day that exists.
        var wall = until.IsDate ? until.Wall.AddSeconds(86_399)
            : until.Zone is null || start.Zone is null ? until.Wall
            : LocalDateTime.FromDateTime(Wall(until.Ms)).InUtc().WithZone(start.Zone).ToDateTimeUnspecified();
        rule.Until = new CalDateTime(wall < MaxWall ? wall : MaxWall, null, !start.IsDate);
        return rule;
    }

    /// <summary>
    /// Refuses the rules that would keep a processor busy, such as one
    /// occurrence per second for years.
    /// </summary>
    private static void CheckCost(RecurrenceRule rule, DateTime start, DateTime from, DateTime to)
    {
        var step = rule.Interval * rule.Frequency switch
        {
            FrequencyType.Secondly => 1.0,
            FrequencyType.Minutely => 60,
            FrequencyType.Hourly => 3600,
            _ => 86400,
        };
        // With no upper bound, at least the way to the first match counts.
        var end = to < MaxWall ? to : from > start ? from : start;
        var perDay = Math.Max(1, rule.ByHour.Count) * Math.Max(1, rule.ByMinute.Count) * Math.Max(1, rule.BySecond.Count);
        if ((end - start).TotalSeconds / step > MaxSteps || perDay > 24 * 12)
            throw new RecurrenceNotSupportedException("Rule too expensive");
    }

    private IcsDuration Length(IcsComponent component, IcsTime start)
    {
        if (Zones.Time(component.Property("DTEND") ?? component.Property("DUE")) is { } end)
        {
            if (start.IsDate && end.IsDate) return new IcsDuration(Math.Max(1, (end.Wall - start.Wall).Days), 0);
            // Two floating times are compared on the wall clock, like two known instants.
            return new IcsDuration(0, Math.Max(0, end.Ms - start.Ms) / 1000);
        }
        if (component.Property("DURATION") is { } duration)
            return IcsDuration.Parse(duration.Value) is { TotalMs: > 0 } d ? d : default;
        return start.IsDate ? new IcsDuration(1, 0) : default;
    }

    private static long Subtract(long ms, long delta) => ms < long.MinValue + delta ? long.MinValue : ms - delta;

    private static DateTime Wall(long ms)
    {
        if (ms <= IcsMs(MinWall)) return MinWall;
        return ms >= IcsMs(MaxWall) ? MaxWall : IcsTime.FromMs(ms).Wall;
        static long IcsMs(DateTime d) => new IcsTime(d, false, null).Ms;
    }

    /// <summary>Turns the many ways a rule or a date can fail into one exception.</summary>
    private static T Guard<T>(Func<T> action)
    {
        try
        {
            return action();
        }
        catch (Exception e) when (e is not RecurrenceNotSupportedException)
        {
            throw new RecurrenceNotSupportedException(e.Message, e);
        }
    }

    /// <summary>Places of a series that are deleted (EXDATE) or replaced by a modified occurrence.</summary>
    private sealed class Exclusions
    {
        private readonly HashSet<long> _instants = [];
        private readonly HashSet<DateTime> _days = [];

        public Exclusions(OccurrenceFinder finder, IcsComponent series)
        {
            foreach (var property in series.Properties.Where(p => p.Name == "EXDATE"))
            {
                var zone = finder.Zones.Zone(property);
                foreach (var value in property.Value.Split(',')) Add(IcsTime.Parse(value, zone));
            }
            foreach (var other in finder.Calendar.Components.Where(c => c.Name == series.Name))
                Add(finder.Zones.Time(other.Property("RECURRENCE-ID")));
        }

        private void Add(IcsTime? slot)
        {
            // A date excludes the whole day, also for a series with a time.
            if (slot is { IsDate: true }) _days.Add(slot.Value.Wall);
            else if (slot is not null) _instants.Add(slot.Value.Ms);
        }

        public bool Contains(IcsTime slot) => _days.Contains(slot.Wall.Date) || _instants.Contains(slot.Ms);
    }

    private IcsComponent Calendar => calendar;
}
