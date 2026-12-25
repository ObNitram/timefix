using System.Xml.Linq;
using NodaTime;

namespace TimeFix.Server.CalDav;

/// <summary>
/// What a client asks for in CALDAV:calendar-data (RFC 4791 §9.6): the whole
/// object, some of its components and properties, or its occurrences.
/// </summary>
public sealed class CalendarDataRequest
{
    private const int MaxOccurrences = 5000;

    /// <summary>Each occurrence is a copy of the event: its text, or a photo, counts as many times.</summary>
    private const int MaxExpandedLength = 10_000_000;

    private static readonly string[] RecurrenceProperties = ["RRULE", "RDATE", "EXDATE", "EXRULE"];
    private static readonly string[] EndProperties = ["DTEND", "DUE", "DURATION"];

    private readonly TimeRange? _expand;
    private readonly TimeRange? _limit;
    private readonly XElement? _comp;

    private CalendarDataRequest(TimeRange? expand, TimeRange? limit, XElement? comp) =>
        (_expand, _limit, _comp) = (expand, limit, comp);

    public static CalendarDataRequest Parse(XElement element)
    {
        var type = element.Attribute("content-type")?.Value ?? "text/calendar";
        var version = element.Attribute("version")?.Value ?? "2.0";
        if (!type.Equals("text/calendar", StringComparison.OrdinalIgnoreCase) || version != "2.0")
            throw new DavException(403, Ns.CalDav + "supported-calendar-data");

        TimeRange? Range(string name) =>
            element.Element(Ns.CalDav + name) is { } e ? TimeRange.Parse(e, requireBoth: true) : null;
        // limit-freebusy-set needs nothing: this server stores no VFREEBUSY.
        return new CalendarDataRequest(Range("expand"), Range("limit-recurrence-set"), element.Element(Ns.CalDav + "comp"));
    }

    /// <summary>
    /// Text to send for an object. When it cannot be transformed (unknown time
    /// zone, too many occurrences…) the client gets the whole object, which it
    /// can expand itself.
    /// </summary>
    public string Render(string data, DateTimeZone? floating, RecurrenceBudget budget, ILogger logger)
    {
        if (_expand is null && _limit is null && _comp is null) return data;
        try
        {
            var calendar = IcsComponent.Parse(data);
            budget.Start();
            var finder = new OccurrenceFinder(calendar, floating, budget);
            if (_expand is { } expand) calendar = Expand(calendar, finder, expand);
            else if (_limit is { } limit) calendar = Limit(calendar, finder, limit);
            if (_comp is not null) calendar = Select(calendar, _comp);
            return calendar.ToString();
        }
        catch (Exception e)
        {
            // Whatever is wrong with one object, the others must still be sent.
            logger.LogInformation("Sending a calendar object as it is stored: {Message}", e.Message);
            return data;
        }
        finally
        {
            budget.Stop();
        }
    }

    /// <summary>
    /// Replaces a series by its occurrences in the range, in UTC. Clients that
    /// ask for this know neither recurrence rules nor time zones.
    /// </summary>
    private static IcsComponent Expand(IcsComponent calendar, OccurrenceFinder finder, TimeRange range)
    {
        var result = new IcsComponent(calendar.Name);
        result.Properties.AddRange(calendar.Properties);
        long length = 0;
        foreach (var c in calendar.Components.Where(c => c.Name != "VTIMEZONE"))
        {
            if (!c.Has("DTSTART"))
            {
                result.Components.Add(c); // a task without dates
                continue;
            }
            if (c.Has("EXRULE") || c.Property("RECURRENCE-ID")?.Parameter("RANGE") is not null)
                throw new RecurrenceNotSupportedException("EXRULE and RANGE cannot be expanded");
            if (finder.Zones.FindUnknown(c) is { } tzid)
                throw new RecurrenceNotSupportedException($"Unknown time zone '{tzid}'");
            var occurrences = finder.Find(c, range.From, range.To).Take(MaxOccurrences + 1).OrderBy(o => o.Start.Ms).ToList();
            length += (long)occurrences.Count * c.Length;
            if (occurrences.Count > MaxOccurrences || length > MaxExpandedLength)
                throw new RecurrenceNotSupportedException("Too many occurrences");
            result.Components.AddRange(occurrences.Select(o => Occurrence(c, o)));
        }
        return result;
    }

    private static IcsComponent Occurrence(IcsComponent source, IcsOccurrence occurrence)
    {
        var result = new IcsComponent(source.Name);
        result.Components.AddRange(source.Components);
        foreach (var p in source.Properties)
        {
            if (RecurrenceProperties.Contains(p.Name) || EndProperties.Contains(p.Name) || p.Name == "RECURRENCE-ID") continue;
            if (p.Name != "DTSTART")
            {
                result.Properties.Add(p);
                continue;
            }
            result.Properties.Add(TimeProperty("DTSTART", occurrence.Start));
            if (EndProperties.Any(source.Has))
                result.Properties.Add(TimeProperty(source.Name == "VTODO" ? "DUE" : "DTEND", occurrence.End));
            if (occurrence.Slot is { } slot) result.Properties.Add(TimeProperty("RECURRENCE-ID", slot));
        }
        return result;
    }

    private static IcsProperty TimeProperty(string name, IcsTime time) =>
        new($"{name}{(time.IsDate ? ";VALUE=DATE" : "")}:{time.ToUtcValue()}");

    /// <summary>Drops the modified occurrences that neither are nor were in the range.</summary>
    private static IcsComponent Limit(IcsComponent calendar, OccurrenceFinder finder, TimeRange range)
    {
        var result = new IcsComponent(calendar.Name);
        result.Properties.AddRange(calendar.Properties);
        result.Components.AddRange(calendar.Components.Where(c =>
            c.Property("RECURRENCE-ID") is not { } id || id.Parameter("RANGE") is not null ||
            finder.Zones.Time(id) is not { } slot || new IcsOccurrence(slot, slot).Overlaps(range.From, range.To) ||
            finder.Find(c, range.From, range.To).Any()));
        return result;
    }

    /// <summary>Keeps the components and properties named by a CALDAV:comp element.</summary>
    private static IcsComponent Select(IcsComponent component, XElement comp)
    {
        // RFC 4791 §7.8.1 asks for whole time zones with an empty element.
        if (!comp.HasElements) return component;
        var result = new IcsComponent(component.Name);

        var props = comp.Elements(Ns.CalDav + "prop").ToLookup(
            p => p.Attribute("name")?.Value.ToUpperInvariant(), p => p.Attribute("novalue")?.Value == "yes");
        foreach (var p in component.Properties)
        {
            if (comp.Element(Ns.CalDav + "allprop") is not null) result.Properties.Add(p);
            else if (props.Contains(p.Name))
                result.Properties.Add(props[p.Name].First() ? new IcsProperty(p.Line[..^p.Value.Length]) : p);
        }

        foreach (var c in component.Components)
        {
            var wanted = comp.Elements(Ns.CalDav + "comp")
                .FirstOrDefault(e => c.Name.Equals(e.Attribute("name")?.Value, StringComparison.OrdinalIgnoreCase));
            if (wanted is not null) result.Components.Add(Select(c, wanted));
            else if (comp.Element(Ns.CalDav + "allcomp") is not null) result.Components.Add(c);
        }
        return result;
    }
}
