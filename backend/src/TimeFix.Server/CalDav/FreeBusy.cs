using System.Globalization;
using System.Text;
using NodaTime;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Collects the busy periods of a calendar for a free-busy-query (RFC 4791
/// §7.10). Nothing but the times leaves the server.
/// </summary>
public sealed class FreeBusy(TimeRange range)
{
    private readonly List<(long From, long To)> _busy = [];
    private readonly List<(long From, long To)> _tentative = [];

    /// <exception cref="RecurrenceNotSupportedException"/>
    public void Add(IcsComponent calendar, DateTimeZone? floating, RecurrenceBudget budget)
    {
        var finder = new OccurrenceFinder(calendar, floating, budget);
        foreach (var c in calendar.Components.Where(c => c.Name == "VEVENT"))
        {
            var status = c.Property("STATUS")?.Value.Trim().ToUpperInvariant();
            if (status == "CANCELLED" || c.Property("TRANSP")?.Value.Trim().ToUpperInvariant() == "TRANSPARENT") continue;
            var periods = status == "TENTATIVE" ? _tentative : _busy;
            foreach (var o in finder.Find(c, range.From, range.To))
            {
                var (from, to) = (Math.Max(o.Start.Ms, range.From), Math.Min(o.End.Ms, range.To));
                if (from < to) periods.Add((from, to));
            }
        }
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
