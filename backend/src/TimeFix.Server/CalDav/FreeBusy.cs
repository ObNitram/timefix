using System.Globalization;
using System.Text;
using NodaTime;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Collects the busy periods of a calendar for a free-busy-query (RFC 4791
/// §7.10). Nothing but the times leaves the server. Hours that may be busy, for
/// example in an unknown time zone, are tentative: they must not look free. Days
/// and times without a zone are in UTC when neither the query nor the calendar
/// gives one, as §7.3 allows.
/// </summary>
public sealed class FreeBusy(TimeRange range)
{
    private readonly List<(long From, long To)> _busy = [];
    private readonly List<(long From, long To)> _tentative = [];

    /// <exception cref="RecurrenceNotSupportedException">The time budget is spent.</exception>
    public void Add(IcsComponent calendar, DateTimeZone? floating, RecurrenceBudget budget)
    {
        var finder = new OccurrenceFinder(calendar, floating, budget);
        foreach (var c in calendar.Components.Where(c => c.Name == "VEVENT"))
        {
            var status = c.Property("STATUS")?.Value.Trim().ToUpperInvariant();
            if (status == "CANCELLED" || c.Property("TRANSP")?.Value.Trim().ToUpperInvariant() == "TRANSPARENT") continue;
            var isCertain = finder.Zones.FindUnknown(c) is null;
            var periods = status == "TENTATIVE" || !isCertain ? _tentative : _busy;
            try
            {
                foreach (var o in finder.Find(c, range.From, range.To))
                    Add(periods, isCertain ? o.Start.Ms : o.Start.EarliestMs, isCertain ? o.End.Ms : o.End.LatestMs);
            }
            catch (RecurrenceNotSupportedException) when (!budget.IsSpent)
            {
                // The series may be anywhere after its first event.
                Add(_tentative, finder.Zones.Time(c.Property("DTSTART"))?.EarliestMs ?? range.From, range.To);
            }
        }
    }

    private void Add(List<(long From, long To)> periods, long from, long to)
    {
        (from, to) = (Math.Max(from, range.From), Math.Min(to, range.To));
        if (from < to) periods.Add((from, to));
    }

    public string ToCalendar(DateTime now)
    {
        var sb = new StringBuilder("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//TimeFix//Server//EN\r\nBEGIN:VFREEBUSY\r\n");
        sb.Append(CultureInfo.InvariantCulture, $"DTSTAMP:{now:yyyyMMdd'T'HHmmss'Z'}\r\n");
        sb.Append("DTSTART:").Append(Time(range.From)).Append("\r\nDTEND:").Append(Time(range.To)).Append("\r\n");
        foreach (var (type, periods) in new[] { ("BUSY", _busy), ("BUSY-TENTATIVE", _tentative) })
        {
            foreach (var (from, to) in Merge(periods)) sb.Append($"FREEBUSY;FBTYPE={type}:{Time(from)}/{Time(to)}\r\n");
        }
        return sb.Append("END:VFREEBUSY\r\nEND:VCALENDAR\r\n").ToString();
    }

    private static List<(long From, long To)> Merge(List<(long From, long To)> periods)
    {
        var merged = new List<(long From, long To)>();
        foreach (var p in periods.Order())
        {
            if (merged.Count > 0 && p.From <= merged[^1].To) merged[^1] = (merged[^1].From, Math.Max(merged[^1].To, p.To));
            else merged.Add(p);
        }
        return merged;
    }

    private static string Time(long ms) => IcsTime.FromMs(ms).ToUtcValue();
}
