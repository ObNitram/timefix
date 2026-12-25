using System.Xml.Linq;
using NodaTime;
using TimeFix.Server.Data;

namespace TimeFix.Server.CalDav;

/// <summary>A time range in Unix milliseconds; an absent bound is unlimited.</summary>
public readonly record struct TimeRange(long From, long To)
{
    /// <summary>Parses the start and end attributes of a time-range, expand… element.</summary>
    public static TimeRange Parse(XElement element, bool requireBoth = false)
    {
        var from = Bound(element.Attribute("start")?.Value);
        var to = Bound(element.Attribute("end")?.Value);
        if (requireBoth ? from is null || to is null : from is null && to is null)
            throw new BadRequestException($"Missing start or end in {element.Name.LocalName}");
        var range = new TimeRange(from ?? long.MinValue, to ?? long.MaxValue);
        if (range.From >= range.To) throw new BadRequestException($"{element.Name.LocalName} must end after its start");
        return range;
    }

    private static long? Bound(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return null;
        return IcsTime.Parse(value, null)?.Ms ?? throw new BadRequestException($"Invalid time-range value '{value}'");
    }
}

/// <summary>
/// The CALDAV:filter of a calendar-query (RFC 4791 §9.7). The database first
/// selects candidates by component type and stored bounds, then the whole
/// filter is evaluated on the parsed objects.
/// </summary>
public sealed class CalendarFilter
{
    private static readonly string[] ObjectTypes = ["VEVENT", "VTODO", "VJOURNAL"];

    private readonly CompFilter _root;

    private CalendarFilter(CompFilter root) => _root = root;

    /// <exception cref="DavException">The filter is invalid or uses something this server does not support.</exception>
    public static CalendarFilter Parse(XElement filter)
    {
        if (filter.Elements().ToList() is not [var only] || only.Name != Ns.CalDav + "comp-filter")
            throw new DavException(403, Ns.CalDav + "valid-filter");
        var root = CompFilter.Parse(only, null);
        if (root.Name != "VCALENDAR") throw new DavException(403, Ns.CalDav + "valid-filter");
        return new CalendarFilter(root);
    }

    /// <summary>True when the component type and the stored bounds are not enough to decide.</summary>
    public bool NeedsData => _root.NotDefined || _root.Props.Count > 0 || _root.Comps.Any(c =>
        !ObjectTypes.Contains(c.Name) || c.Range is not null || c.Props.Count > 0 || c.Comps.Count > 0);

    /// <summary>Keeps every object that may match, and as few others as possible.</summary>
    public IQueryable<CalendarObject> Prefilter(IQueryable<CalendarObject> query)
    {
        if (_root.NotDefined) return query;
        foreach (var comp in _root.Comps.Where(c => ObjectTypes.Contains(c.Name)))
        {
            var type = comp.Name;
            if (comp.NotDefined)
            {
                query = query.Where(o => o.ComponentType != type);
                continue;
            }
            query = query.Where(o => o.ComponentType == type);
            if (comp.Range is not { } range) continue;
            if (range.To != long.MaxValue) query = query.Where(o => o.FirstStartMs == null || o.FirstStartMs < range.To);
            if (range.From != long.MinValue) query = query.Where(o => o.LastEndMs == null || o.LastEndMs > range.From);
        }
        return query;
    }

    public bool Matches(IcsComponent calendar, OccurrenceFinder occurrences) => _root.Matches([calendar], occurrences, null);

    private sealed record CompFilter(
        string Name, bool NotDefined, TimeRange? Range, List<PropFilter> Props, List<CompFilter> Comps)
    {
        public static CompFilter Parse(XElement e, string? parent)
        {
            var name = NameOf(e);
            RejectAnyOf(e);
            // A nested component must be one that its parent can hold.
            if (parent is null != (name == "VCALENDAR") || (ObjectTypes.Contains(name) && parent != "VCALENDAR"))
                throw new DavException(403, Ns.CalDav + "valid-filter");

            var filter = new CompFilter(name, IsNotDefined(e), null, [], []);
            foreach (var child in Conditions(e))
            {
                if (child.Name == Ns.CalDav + "time-range")
                {
                    if (!ObjectTypes.Contains(name) && name != "VALARM") throw new DavException(403, Ns.CalDav + "valid-filter");
                    filter = filter with { Range = TimeRange.Parse(child) };
                }
                else if (child.Name == Ns.CalDav + "prop-filter") filter.Props.Add(PropFilter.Parse(child));
                else if (child.Name == Ns.CalDav + "comp-filter") filter.Comps.Add(Parse(child, name));
                else throw Unsupported(child);
            }
            return filter;
        }

        /// <summary>One component of this type must meet all the conditions.</summary>
        public bool Matches(IEnumerable<IcsComponent> siblings, OccurrenceFinder occurrences, IcsComponent? parent)
        {
            var candidates = siblings.Where(c => c.Name == Name);
            if (NotDefined) return !candidates.Any();
            return candidates.Any(c =>
                Props.All(p => p.Matches(c, occurrences.Zones)) &&
                Comps.All(f => f.Matches(c.Components, occurrences, c)) &&
                (Range is not { } range || (Name == "VALARM"
                    ? ComponentTimes.AlarmInRange(occurrences, parent!, c, range)
                    : ComponentTimes.InRange(occurrences, c, range))));
        }
    }

    private sealed record PropFilter(
        string Name, bool NotDefined, TimeRange? Range, TextMatch? Text, List<ParamFilter> Params)
    {
        public static PropFilter Parse(XElement e)
        {
            RejectAnyOf(e);
            var filter = new PropFilter(NameOf(e), IsNotDefined(e), null, null, []);
            foreach (var child in Conditions(e))
            {
                if (child.Name == Ns.CalDav + "time-range") filter = filter with { Range = TimeRange.Parse(child) };
                else if (child.Name == Ns.CalDav + "text-match") filter = filter with { Text = TextMatch.Parse(child) };
                else if (child.Name == Ns.CalDav + "param-filter") filter.Params.Add(ParamFilter.Parse(child));
                else throw Unsupported(child);
            }
            return filter;
        }

        public bool Matches(IcsComponent component, IcsZones zones)
        {
            var candidates = component.Properties.Where(p => p.Name == Name);
            if (NotDefined) return !candidates.Any();
            return candidates.Any(p =>
                (Text is null || Text.Matches(IcsText.Unescape(p.Value))) &&
                Params.All(f => f.Matches(p)) &&
                (Range is not { } range || InRange(zones.Time(p), range)));
        }

        private static bool InRange(IcsTime? value, TimeRange range) =>
            value is { } time && new IcsOccurrence(time, time.IsDate ? time.Add(new IcsDuration(1, 0)) : time)
                .Overlaps(range.From, range.To);
    }

    private sealed record ParamFilter(string Name, bool NotDefined, TextMatch? Text)
    {
        public static ParamFilter Parse(XElement e)
        {
            var filter = new ParamFilter(NameOf(e), IsNotDefined(e), null);
            foreach (var child in Conditions(e))
            {
                if (child.Name != Ns.CalDav + "text-match") throw Unsupported(child);
                filter = filter with { Text = TextMatch.Parse(child) };
            }
            return filter;
        }

        public bool Matches(IcsProperty property)
        {
            var values = property.Parameters().Where(p => p.Name == Name).Select(p => p.Value);
            return NotDefined ? !values.Any() : values.Any(v => Text is null || Text.Matches(v));
        }
    }

    /// <summary>Looks for a text inside a value; ASCII letters ignore case unless the client asks otherwise.</summary>
    private sealed record TextMatch(string Text, bool IgnoreCase, bool Negate)
    {
        public static TextMatch Parse(XElement e) => new(
            e.Value,
            e.Attribute("collation")?.Value switch
            {
                null or "default" or "i;ascii-casemap" => true,
                "i;octet" => false,
                _ => throw new DavException(403, Ns.CalDav + "supported-collation"),
            },
            e.Attribute("negate-condition")?.Value == "yes");

        public bool Matches(string value) =>
            (IgnoreCase ? FoldAscii(value).Contains(FoldAscii(Text), StringComparison.Ordinal)
                : value.Contains(Text, StringComparison.Ordinal)) != Negate;

        private static string FoldAscii(string s) => string.Create(s.Length, s, (span, text) =>
        {
            for (var i = 0; i < span.Length; i++)
                span[i] = char.IsAsciiLetterUpper(text[i]) ? (char)(text[i] | 0x20) : text[i];
        });
    }

    private static string NameOf(XElement e) =>
        e.Attribute("name")?.Value.Trim().ToUpperInvariant() is { Length: > 0 } name
            ? name
            : throw new DavException(403, Ns.CalDav + "valid-filter");

    private static bool IsNotDefined(XElement e) => e.Element(Ns.CalDav + "is-not-defined") is not null;

    /// <summary>Conditions of a filter. "is-defined", from a draft of the RFC, is what a filter means anyway.</summary>
    private static IEnumerable<XElement> Conditions(XElement e) =>
        e.Elements().Where(c => c.Name != Ns.CalDav + "is-defined" && c.Name != Ns.CalDav + "is-not-defined");

    /// <summary>All the conditions of a CalDAV filter must be met. "anyof" belongs to other protocols.</summary>
    private static void RejectAnyOf(XElement e)
    {
        if (e.Attribute("test") is { Value: not "allof" }) throw Unsupported(e);
    }

    private static DavException Unsupported(XElement element) =>
        new(403, Ns.CalDav + "supported-filter",
            new XElement(element.Name, element.Attributes().Where(a => !a.IsNamespaceDeclaration)));
}
