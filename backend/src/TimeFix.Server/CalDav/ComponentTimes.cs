namespace TimeFix.Server.CalDav;

/// <summary>
/// When a component is inside a time range (RFC 4791 §9.9). What cannot be
/// computed is inside: a client must never miss an event because of us.
/// </summary>
public static class ComponentTimes
{
    private const int MaxAlarmRepeats = 100;

    public static bool InRange(OccurrenceFinder occurrences, IcsComponent c, TimeRange range)
    {
        try
        {
            return c.Name switch
            {
                "VTODO" when !OccurrenceFinder.IsSeries(c) => TaskInRange(occurrences.Zones, c, range),
                "VTODO" when !c.Has("DTSTART") => true,
                _ => occurrences.Find(c, range.From, range.To).Any(),
            };
        }
        catch (Exception e) when (e is RecurrenceNotSupportedException or ArgumentOutOfRangeException)
        {
            return true;
        }
    }

    /// <summary>A task depends on which of its dates are present.</summary>
    private static bool TaskInRange(IcsZones zones, IcsComponent c, TimeRange range)
    {
        var (from, to) = range;
        var start = zones.Time(c.Property("DTSTART"));
        var due = zones.Time(c.Property("DUE"));
        if (start is not null && due is null && c.Property("DURATION") is { } duration)
        {
            if (IcsDuration.Parse(duration.Value) is not { } length) return true;
            var (first, last) = (start.Value, start.Value.Add(length));
            return from <= last.LatestMs && (to > first.EarliestMs || to >= last.EarliestMs);
        }
        if (start is not null && due is not null)
        {
            return (from < due.Value.LatestMs || from <= start.Value.LatestMs) &&
                   (to > start.Value.EarliestMs || to >= due.Value.EarliestMs);
        }
        if (start is not null) return from <= start.Value.LatestMs && to > start.Value.EarliestMs;
        if (due is not null) return from < due.Value.LatestMs && to >= due.Value.EarliestMs;

        var completed = zones.Time(c.Property("COMPLETED"));
        var created = zones.Time(c.Property("CREATED"));
        if (completed is not null)
        {
            return (from <= completed.Value.LatestMs || from <= created?.LatestMs) &&
                   (to >= completed.Value.EarliestMs || to >= created?.EarliestMs);
        }
        return created is null || to > created.Value.EarliestMs;
    }

    /// <summary>True when the alarm rings inside the range, for any occurrence of its event or task.</summary>
    public static bool AlarmInRange(OccurrenceFinder occurrences, IcsComponent parent, IcsComponent alarm, TimeRange range)
    {
        if (alarm.Property("TRIGGER") is not { } trigger) return false;
        var repeat = int.TryParse(alarm.Property("REPEAT")?.Value, out var n) ? Math.Clamp(n, 0, MaxAlarmRepeats) : 0;
        var interval = alarm.Property("DURATION") is { } d ? IcsDuration.Parse(d.Value)?.TotalMs ?? 0 : 0;

        bool Rings(long earliest, long latest) => Enumerable.Range(0, repeat + 1)
            .Any(i => latest + i * interval >= range.From && earliest + i * interval < range.To);

        if (occurrences.Zones.Time(trigger) is { } fixedTime) return Rings(fixedTime.EarliestMs, fixedTime.LatestMs);
        if (IcsDuration.Parse(trigger.Value)?.TotalMs is not { } offset) return false;

        // Occurrences far enough around the range for the alarm to ring inside it.
        var margin = Math.Abs(offset) + repeat * Math.Abs(interval);
        var from = range.From < long.MinValue + margin ? long.MinValue : range.From - margin;
        var to = range.To > long.MaxValue - margin ? long.MaxValue : range.To + margin;
        var fromEnd = trigger.Parameter("RELATED")?.Equals("END", StringComparison.OrdinalIgnoreCase) == true;
        try
        {
            return occurrences.Find(parent, from, to).Any(o =>
            {
                var time = fromEnd ? o.End : o.Start;
                return Rings(time.EarliestMs + offset, time.LatestMs + offset);
            });
        }
        catch (RecurrenceNotSupportedException)
        {
            return true;
        }
    }
}
