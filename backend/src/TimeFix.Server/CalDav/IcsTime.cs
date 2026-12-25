using System.Globalization;
using System.Text.RegularExpressions;
using NodaTime;
using NodaTime.TimeZones;

namespace TimeFix.Server.CalDav;

/// <summary>
/// A DATE or DATE-TIME value. <paramref name="Zone"/> is null for a floating
/// time, an all-day date or an unknown TZID: the instant is then only known
/// within 14 hours, the largest UTC offset.
/// </summary>
public readonly record struct IcsTime(DateTime Wall, bool IsDate, DateTimeZone? Zone)
{
    public const long SlackMs = 14 * 3600 * 1000L;

    private static readonly string[] Formats =
        ["yyyyMMdd'T'HHmmss'Z'", "yyyyMMdd'T'HHmmss", "yyyyMMdd'T'HHmm", "yyyyMMdd"];

    /// <summary>
    /// Unix milliseconds. The wall clock is read as UTC when the zone is not
    /// known, and in the first and last years, where an offset could overflow.
    /// </summary>
    public long Ms => Zone is null || Zone == DateTimeZone.Utc || Wall.Year is 1 or 9999
        ? ToMs(Wall)
        : LocalDateTime.FromDateTime(Wall).InZoneLeniently(Zone).ToInstant().ToUnixTimeMilliseconds();

    public long EarliestMs => Zone is null ? Ms - SlackMs : Ms;
    public long LatestMs => Zone is null ? Ms + SlackMs : Ms;

    /// <summary>Returns null when the value is not a date.</summary>
    public static IcsTime? Parse(string value, DateTimeZone? zone)
    {
        var v = value.Trim();
        if (!DateTime.TryParseExact(v, Formats, CultureInfo.InvariantCulture, DateTimeStyles.None, out var wall))
            return null;
        return new IcsTime(DateTime.SpecifyKind(wall, DateTimeKind.Unspecified), v.Length == 8,
            v.EndsWith('Z') ? DateTimeZone.Utc : zone);
    }

    public static IcsTime FromMs(long ms) =>
        new(DateTime.SpecifyKind(DateTime.UnixEpoch.AddMilliseconds(ms), DateTimeKind.Unspecified), false, DateTimeZone.Utc);

    /// <summary>Adds nominal days (same wall clock), then an exact time.</summary>
    public IcsTime Add(IcsDuration duration)
    {
        var moved = this with { Wall = Wall.AddDays(duration.Days) };
        if (duration.Seconds == 0) return moved;
        return Zone is null
            ? moved with { Wall = moved.Wall.AddSeconds(duration.Seconds), IsDate = false }
            : FromMs(moved.Ms + duration.Seconds * 1000);
    }

    /// <summary>The value of a property: a date, a UTC time, or a floating time.</summary>
    public string ToUtcValue()
    {
        if (IsDate) return Wall.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
        return Zone is null
            ? Wall.ToString("yyyyMMdd'T'HHmmss", CultureInfo.InvariantCulture)
            : FromMs(Ms).Wall.ToString("yyyyMMdd'T'HHmmss'Z'", CultureInfo.InvariantCulture);
    }

    private static long ToMs(DateTime d) => (d.Ticks - DateTime.UnixEpoch.Ticks) / TimeSpan.TicksPerMillisecond;
}

/// <summary>A DURATION: days follow the calendar, the rest is an exact time.</summary>
public readonly partial record struct IcsDuration(long Days, long Seconds)
{
    /// <summary>Ten thousand years: more than any date can hold.</summary>
    private const long MaxSeconds = 10_000L * 366 * 86400;

    [GeneratedRegex("^([+-])?P(?:([0-9]+)W)?(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+)S)?)?$")]
    private static partial Regex Syntax();

    public long TotalMs => (Days * 86400 + Seconds) * 1000;

    /// <summary>Returns null when the value is malformed or too large to be meant.</summary>
    public static IcsDuration? Parse(string value)
    {
        var m = Syntax().Match(value.Trim());
        if (!m.Success) return null;
        long total = 0, days = 0, seconds = 0;
        foreach (var (group, unit) in new[] { (2, 7 * 86400), (3, 86400), (4, 3600), (5, 60), (6, 1) })
        {
            if (!m.Groups[group].Success) continue;
            if (!long.TryParse(m.Groups[group].ValueSpan, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ||
                n > MaxSeconds / unit || (total += n * unit) > MaxSeconds) return null;
            if (unit >= 86400) days += n * (unit / 86400);
            else seconds += n * unit;
        }
        var sign = m.Groups[1].Value == "-" ? -1 : 1;
        return new IcsDuration(sign * days, sign * seconds);
    }
}

/// <summary>
/// Finds the time zone of the TZIDs used in one calendar object.
/// <paramref name="floating"/> is the zone of dates and times without a TZID,
/// when the client or the calendar gives one.
/// </summary>
public sealed class IcsZones(IcsComponent? calendar, DateTimeZone? floating)
{
    private static readonly Dictionary<string, string> Ids = KnownIds();
    private readonly Dictionary<string, DateTimeZone?> _resolved = [];

    public IcsTime? Time(IcsProperty? property) =>
        property is null ? null : IcsTime.Parse(property.Value, Zone(property));

    public DateTimeZone? Zone(IcsProperty property) =>
        property.Parameter("TZID") is { } tzid ? Resolve(tzid) : floating;

    public DateTimeZone? Resolve(string tzid)
    {
        if (_resolved.TryGetValue(tzid, out var zone)) return zone;
        zone = Find(tzid);
        if (zone is null)
        {
            var location = calendar?.Components
                .FirstOrDefault(c => c.Name == "VTIMEZONE" && c.Property("TZID")?.Value.Trim() == tzid)
                ?.Property("X-LIC-LOCATION")?.Value.Trim();
            if (location is not null) zone = Find(location);
        }
        return _resolved[tzid] = zone;
    }

    /// <summary>First TZID of the dates of a component that is not a known zone, or null.</summary>
    public string? FindUnknown(IcsComponent component) => component.Properties
        .Where(p => p.Name is "DTSTART" or "DTEND" or "DUE" or "RECURRENCE-ID" or "RDATE" or "EXDATE")
        .Select(p => p.Parameter("TZID")).FirstOrDefault(tzid => tzid is not null && Resolve(tzid) is null);

    /// <summary>
    /// Zone of an IANA name, of a Windows name, or of a name with a vendor
    /// prefix such as "/freeassociation.sourceforge.net/Europe/Paris".
    /// </summary>
    public static DateTimeZone? Find(string tzid)
    {
        for (var name = tzid.Trim(); ;)
        {
            if (Ids.TryGetValue(name, out var id)) return DateTimeZoneProviders.Tzdb[id];
            var slash = name.IndexOf('/');
            if (slash < 0) return null;
            name = name[(slash + 1)..];
        }
    }

    private static Dictionary<string, string> KnownIds()
    {
        var ids = new Dictionary<string, string>(TzdbDateTimeZoneSource.Default.WindowsMapping.PrimaryMapping,
            StringComparer.OrdinalIgnoreCase);
        foreach (var id in DateTimeZoneProviders.Tzdb.Ids) ids[id] = id;
        return ids;
    }
}
