using System.Globalization;
using NodaTime;
using NodaTime.TimeZones;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Describes an IANA time zone as a VTIMEZONE, for the programs that do not
/// know the zone by its name.
/// </summary>
public static class VTimeZoneBuilder
{
    private const int YearsAhead = 20;

    /// <summary>A yearly rule must hold this long before we trust it for the years to come.</summary>
    private const int MinRuleYears = 3;

    /// <summary>One change of UTC offset, with its wall clock time before the change.</summary>
    private sealed record Change(LocalDateTime At, Offset From, Offset To, string Name, bool IsDaylight);

    /// <param name="tzid">Name to give to the zone, as used by the events.</param>
    /// <param name="zone">The zone.</param>
    /// <param name="firstYear">First year that must be right.</param>
    /// <param name="currentYear">The rules are checked over the 20 next years.</param>
    public static IcsComponent Build(string tzid, DateTimeZone zone, int firstYear, int currentYear)
    {
        var result = new IcsComponent("VTIMEZONE");
        result.Properties.Add(new IcsProperty($"TZID:{tzid}"));
        var lastYear = currentYear + YearsAhead;
        foreach (var kind in Changes(zone, firstYear, lastYear).GroupBy(c => (c.From, c.To, c.Name, c.IsDaylight)))
        {
            var changes = kind.ToList();
            var (rule, ruled) = YearlyRule(changes, lastYear);
            if (ruled > 0) result.Components.Add(Observance(changes[^ruled], $"RRULE:{rule}"));
            changes.RemoveRange(changes.Count - ruled, ruled);
            if (changes.Count == 0) continue;
            result.Components.Add(Observance(changes[0], changes.Count == 1
                ? null
                : "RDATE:" + string.Join(',', changes.Skip(1).Select(c => Format(c.At)))));
        }
        return result;
    }

    private static IEnumerable<Change> Changes(DateTimeZone zone, int firstYear, int lastYear)
    {
        ZoneInterval? previous = null;
        foreach (var interval in zone.GetZoneIntervals(
                     Instant.FromUtc(firstYear, 1, 1, 0, 0), Instant.FromUtc(lastYear, 12, 31, 0, 0)))
        {
            // The offset in force when the period begins has no change to describe.
            var at = previous is null
                ? new LocalDateTime(firstYear, 1, 1, 0, 0)
                : interval.Start.WithOffset(previous.WallOffset).LocalDateTime;
            yield return new Change(at, previous?.WallOffset ?? interval.WallOffset, interval.WallOffset,
                interval.Name, interval.Savings > Offset.Zero);
            previous = interval;
        }
    }

    /// <summary>
    /// Finds the rule ("last Sunday of March") that the last changes follow
    /// every year, and how many of them it covers; 0 when there is none.
    /// </summary>
    private static (string? Rule, int Count) YearlyRule(List<Change> changes, int lastYear)
    {
        var last = changes[^1].At;
        // A zone that has left daylight saving time has no rule for the future.
        if (last.Year != lastYear) return (null, 0);
        var best = (Rule: (string?)null, Count: 0);
        foreach (var week in new[] { -1, (last.Day - 1) / 7 + 1 })
        {
            var count = 0;
            while (count < changes.Count && changes[^(count + 1)].At is var at && at.Year == lastYear - count &&
                   at.TimeOfDay == last.TimeOfDay && at.Month == last.Month && at.DayOfWeek == last.DayOfWeek &&
                   (week == -1 ? at.Day + 7 > at.Calendar.GetDaysInMonth(at.Year, at.Month) : (at.Day - 1) / 7 + 1 == week))
            {
                count++;
            }
            var day = last.DayOfWeek.ToString()[..2].ToUpperInvariant();
            if (count > best.Count) best = ($"FREQ=YEARLY;BYMONTH={last.Month};BYDAY={week}{day}", count);
        }
        return best.Count >= MinRuleYears ? best : (null, 0);
    }

    private static IcsComponent Observance(Change change, string? recurrence)
    {
        var result = new IcsComponent(change.IsDaylight ? "DAYLIGHT" : "STANDARD");
        result.Properties.Add(new IcsProperty($"DTSTART:{Format(change.At)}"));
        if (recurrence is not null) result.Properties.Add(new IcsProperty(recurrence));
        result.Properties.Add(new IcsProperty($"TZOFFSETFROM:{Format(change.From)}"));
        result.Properties.Add(new IcsProperty($"TZOFFSETTO:{Format(change.To)}"));
        result.Properties.Add(new IcsProperty($"TZNAME:{change.Name}"));
        return result;
    }

    private static string Format(LocalDateTime d) => d.ToString("yyyyMMdd'T'HHmmss", CultureInfo.InvariantCulture);

    private static string Format(Offset o) =>
        o.ToString(o.Seconds % 60 == 0 ? "+HHmm" : "+HHmmss", CultureInfo.InvariantCulture);
}
