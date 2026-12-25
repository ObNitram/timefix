using System.Text.RegularExpressions;

namespace TimeFix.Server.CalDav;

/// <summary>
/// The data is not a calendar object the server can store. When
/// <paramref name="breaksObjectRules"/> is set the iCalendar text is correct but
/// not allowed in a CalDAV collection (RFC 4791 §4.1).
/// </summary>
public class InvalidCalendarDataException(string message, bool breaksObjectRules = false) : Exception(message)
{
    public bool BreaksObjectRules => breaksObjectRules;
}

/// <summary>Information extracted from a calendar object resource.</summary>
public sealed record IcsSummary(string Uid, string ComponentType, long? FirstStartMs, long? LastEndMs);

/// <summary>
/// Validates a calendar object resource (RFC 4791 §4.1) and computes the
/// conservative time bounds stored with it.
///
/// Bounds are a superset of the real occurrence range: times are widened by 14
/// hours (the largest UTC offset), and whatever is open-ended or cannot be
/// computed is unbounded. They only select candidates in the database;
/// <see cref="CalendarFilter"/> then looks at the real occurrences.
/// </summary>
public static partial class IcsInspector
{
    private const long DayMs = 86_400_000;
    private static readonly string[] SupportedComponents = ["VEVENT", "VTODO", "VJOURNAL"];

    [GeneratedRegex("(?:^|;)UNTIL=([^;]*)", RegexOptions.IgnoreCase)]
    private static partial Regex Until();

    public static IcsSummary Inspect(string data)
    {
        var calendar = IcsComponent.Parse(data);
        if (calendar.Has("METHOD"))
            throw new InvalidCalendarDataException("METHOD is not allowed in a stored object", breaksObjectRules: true);

        var components = calendar.Components.Where(c => c.Name != "VTIMEZONE").ToList();
        if (components.Count == 0) throw new InvalidCalendarDataException("No VEVENT, VTODO or VJOURNAL component");
        if (components.Find(c => !SupportedComponents.Contains(c.Name)) is { } unsupported)
            throw new InvalidCalendarDataException($"Unsupported component {unsupported.Name}", breaksObjectRules: true);
        var type = components[0].Name;
        if (components.Any(c => c.Name != type))
            throw new InvalidCalendarDataException("A resource must contain a single component type", breaksObjectRules: true);

        var uids = components.Select(Uid).Distinct().ToList();
        if (uids.Contains("")) throw new InvalidCalendarDataException("UID is required");
        if (uids.Count != 1)
            throw new InvalidCalendarDataException("All components must share one UID", breaksObjectRules: true);
        if (type == "VEVENT" && components.Any(c => Time(c.Property("DTSTART")) is null))
            throw new InvalidCalendarDataException("A VEVENT needs a DTSTART with a valid date");

        long? first = long.MaxValue, last = long.MinValue;
        foreach (var c in components)
        {
            var (start, end) = Bounds(c);
            first = first is null || start is null ? null : Math.Min(first.Value, start.Value);
            last = last is null || end is null ? null : Math.Max(last.Value, end.Value);
        }
        return new IcsSummary(uids[0], type, first, last);
    }

    private static string Uid(IcsComponent c) => IcsText.Unescape(c.Property("UID")?.Value.Trim() ?? "");

    private static (long? Start, long? End) Bounds(IcsComponent c)
    {
        // Extra dates can be anywhere, before DTSTART as well as after UNTIL. So
        // can the occurrences moved by a change to one of them and the next ones.
        if (c.Has("RDATE") || OccurrenceFinder.ChangesFollowing(c)) return (null, null);

        var start = Time(c.Property("DTSTART"));
        long? end;
        if ((c.Property("DTEND") ?? c.Property("DUE")) is { } endProperty)
        {
            end = Time(endProperty)?.Ms;
            // A task may have only a due date.
            if (!c.Has("DTSTART")) start = Time(endProperty);
        }
        else if (c.Property("DURATION") is { } duration) end = start?.Ms + IcsDuration.Parse(duration.Value)?.TotalMs;
        else end = start is { IsDate: true } ? start.Value.Ms + DayMs : start?.Ms;

        if (start is null) return (null, null); // e.g. a task without dates: matches any range
        var startMs = start.Value.Ms;
        // An all-day event lasts at least its first day, whatever its DTEND says.
        long? length = end is null ? null : Math.Max(start.Value.IsDate ? DayMs : 0, end.Value - startMs);

        var last = startMs + length;
        foreach (var rule in c.Properties.Where(p => p.Name == "RRULE"))
        {
            var until = Until().Match(rule.Value) is { Success: true } m ? IcsTime.Parse(m.Groups[1].Value, null) : null;
            // COUNT or no end: unbounded.
            last = until is null || last is null ? null : Math.Max(last.Value, until.Value.Ms + DayMs + length!.Value);
        }
        return (Math.Min(startMs, end ?? startMs) - IcsTime.SlackMs, last + IcsTime.SlackMs);
    }

    /// <summary>Zones do not matter here: the bounds already allow for any UTC offset.</summary>
    private static IcsTime? Time(IcsProperty? property) =>
        property is null ? null : IcsTime.Parse(property.Value, null);
}
