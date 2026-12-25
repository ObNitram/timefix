using System.Text;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Joins the objects of a calendar into one .ics file, piece by piece. Each
/// time zone is written once, before the first event that uses it.
/// </summary>
public sealed class CalendarExport(string calendarName, int firstYear, int currentYear)
{
    private readonly HashSet<string> _zones = [];

    public string Start()
    {
        var sb = new StringBuilder("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//TimeFix//Server//EN\r\n");
        IcsComponent.WriteLine(sb, "X-WR-CALNAME:" + IcsText.Escape(calendarName));
        return sb.ToString();
    }

    public string Add(string data)
    {
        var calendar = IcsComponent.Parse(data);
        var sb = new StringBuilder();
        // The definition that comes with an event may only be right for the years
        // of this event: it is only used for an unknown zone. Its name is a text
        // ("Berlin\, Rome") here and a parameter ("Berlin, Rome") in the dates.
        foreach (var zone in calendar.Components.Where(c => c.Name == "VTIMEZONE"))
        {
            var tzid = IcsText.Unescape(zone.Property("TZID")?.Value ?? "").Trim().Trim('"');
            if (IcsZones.Find(tzid) is null && _zones.Add(tzid)) zone.WriteTo(sb);
        }
        var components = calendar.Components.Where(c => c.Name != "VTIMEZONE").ToList();
        foreach (var tzid in components.SelectMany(TimeZoneIds).Distinct())
        {
            if (!_zones.Contains(tzid) && IcsZones.Find(tzid) is { } zone)
            {
                VTimeZoneBuilder.Build(tzid, zone, firstYear, currentYear).WriteTo(sb);
                _zones.Add(tzid);
            }
        }
        foreach (var c in components) c.WriteTo(sb);
        return sb.ToString();
    }

    public string End() => "END:VCALENDAR\r\n";

    private static IEnumerable<string> TimeZoneIds(IcsComponent c) =>
        c.Properties.Select(p => p.Parameter("TZID")).OfType<string>().Concat(c.Components.SelectMany(TimeZoneIds));
}
