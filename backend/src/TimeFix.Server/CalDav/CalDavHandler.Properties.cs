using System.Xml.Linq;
using Microsoft.EntityFrameworkCore;
using NodaTime;
using TimeFix.Server.Data;

namespace TimeFix.Server.CalDav;

/// <summary>Properties of the resources: PROPFIND and PROPPATCH.</summary>
public partial class CalDavHandler
{
    /// <summary>Properties returned by "allprop", with those set by the clients.</summary>
    private static readonly XName[] AllProps =
    [
        Ns.Dav + "resourcetype", Ns.Dav + "displayname", Ns.Dav + "getetag", Ns.Dav + "getcontenttype",
        Ns.Dav + "getcontentlength", Ns.Dav + "getlastmodified", Ns.CalServer + "getctag",
        Ns.Apple + "calendar-color", Ns.CalDav + "calendar-description",
        Ns.CalDav + "supported-calendar-component-set",
    ];

    /// <summary>Properties computed by the server, that a client cannot set.</summary>
    private static readonly HashSet<XName> ProtectedProps =
    [
        Ns.Dav + "resourcetype", Ns.Dav + "getetag", Ns.Dav + "getcontenttype", Ns.Dav + "getcontentlength",
        Ns.Dav + "getlastmodified", Ns.Dav + "creationdate", Ns.Dav + "lockdiscovery", Ns.Dav + "supportedlock",
        Ns.Dav + "current-user-principal", Ns.Dav + "principal-URL", Ns.Dav + "principal-collection-set",
        Ns.Dav + "owner", Ns.Dav + "group", Ns.Dav + "acl", Ns.Dav + "acl-restrictions", Ns.Dav + "inherited-acl-set",
        Ns.Dav + "supported-privilege-set", Ns.Dav + "current-user-privilege-set",
        Ns.Dav + "supported-report-set", Ns.Dav + "sync-token",
        Ns.CalServer + "getctag", Ns.CalDav + "calendar-home-set", Ns.CalDav + "calendar-data",
        Ns.CalDav + "supported-calendar-component-set", Ns.CalDav + "supported-calendar-data",
        Ns.CalDav + "supported-collation-set", Ns.CalDav + "max-resource-size",
    ];

    private static readonly XName[] CalendarReports =
    [
        Ns.CalDav + "calendar-query", Ns.CalDav + "calendar-multiget", Ns.CalDav + "free-busy-query",
        Ns.Dav + "sync-collection",
    ];

    private static XElement Href(string href) => new(Ns.Dav + "href", href);

    /// <summary>Returns the property value, or null when the resource does not have it.</summary>
    private XElement? GetProperty(Res r, XName name, PropRequest request)
    {
        if (name == Ns.Dav + "resourcetype")
        {
            var e = new XElement(name);
            if (r.Kind != DavResourceKind.Object) e.Add(new XElement(Ns.Dav + "collection"));
            if (r.Kind == DavResourceKind.Principal) e.Add(new XElement(Ns.Dav + "principal"));
            if (r.Kind == DavResourceKind.Calendar) e.Add(new XElement(Ns.CalDav + "calendar"));
            return e;
        }
        if (name == Ns.Dav + "displayname")
        {
            return r.Kind switch
            {
                DavResourceKind.Root => new XElement(name, "TimeFix"),
                DavResourceKind.Principal or DavResourceKind.CalendarHome => new XElement(name, _user.Username),
                DavResourceKind.Calendar => new XElement(name, r.Calendar!.DisplayName),
                _ => null,
            };
        }
        if (name == Ns.Dav + "current-user-principal") return new XElement(name, Href(PrincipalHref));
        if (name == Ns.Dav + "principal-collection-set")
            return new XElement(name, Href(_base + DavPath.Prefix + "/principals/"));
        if (name == Ns.Dav + "supported-privilege-set") return SupportedPrivilegeSet();
        if (name == Ns.Dav + "current-user-privilege-set")
        {
            XName[] privileges =
            [
                Ns.Dav + "read", Ns.CalDav + "read-free-busy", Ns.Dav + "read-acl",
                Ns.Dav + "read-current-user-privilege-set", Ns.Dav + "write", Ns.Dav + "write-properties",
                Ns.Dav + "write-content", Ns.Dav + "bind", Ns.Dav + "unbind",
            ];
            return new XElement(name, privileges.Select(Privilege));
        }
        if (name == Ns.Dav + "principal-URL" && r.Kind == DavResourceKind.Principal)
            return new XElement(name, Href(PrincipalHref));
        if (name == Ns.CalDav + "calendar-home-set" && r.Kind == DavResourceKind.Principal)
            return new XElement(name, Href(HomeHref));
        if (r.Kind is DavResourceKind.CalendarHome or DavResourceKind.Calendar or DavResourceKind.Object)
        {
            if (name == Ns.Dav + "owner") return new XElement(name, Href(PrincipalHref));
            if (name == Ns.Dav + "acl") return Acl();
        }
        if (name == Ns.Dav + "supported-report-set" && r.Kind is DavResourceKind.Calendar or DavResourceKind.Object)
        {
            return new XElement(name, CalendarReports.Take(r.Kind == DavResourceKind.Calendar ? 4 : 2).Select(report =>
                new XElement(Ns.Dav + "supported-report", new XElement(Ns.Dav + "report", new XElement(report)))));
        }
        return r.Kind switch
        {
            DavResourceKind.Calendar => GetCalendarProperty(r, name),
            DavResourceKind.Object => GetObjectProperty(r.Calendar!, r.Object!, name, request),
            _ => null,
        };
    }

    private XElement? GetCalendarProperty(Res r, XName name)
    {
        var cal = r.Calendar!;
        if (name == Ns.CalServer + "getctag") return new XElement(name, CTagValue(cal));
        if (name == Ns.Dav + "getetag") return new XElement(name, CalendarEtag(cal));
        if (name == Ns.Dav + "sync-token") return new XElement(name, CurrentToken(cal).ToString());
        if (name == Ns.CalDav + "calendar-description")
            return cal.Description is null ? null : new XElement(name, cal.Description);
        if (name == Ns.Apple + "calendar-color") return cal.Color is null ? null : new XElement(name, cal.Color);
        if (name == Ns.CalDav + "supported-calendar-component-set")
            return new XElement(name, cal.Components.Split(',')
                .Select(c => new XElement(Ns.CalDav + "comp", new XAttribute("name", c))));
        if (name == Ns.CalDav + "supported-calendar-data")
            return new XElement(name, new XElement(Ns.CalDav + "calendar-data",
                new XAttribute("content-type", "text/calendar"), new XAttribute("version", "2.0")));
        if (name == Ns.CalDav + "supported-collation-set")
            return new XElement(name, new XElement(Ns.CalDav + "supported-collation", "i;ascii-casemap"),
                new XElement(Ns.CalDav + "supported-collation", "i;octet"));
        if (name == Ns.CalDav + "max-resource-size") return new XElement(name, _options.MaxResourceSize);
        return r.DeadProperties.TryGetValue(name, out var xml) ? XElement.Parse(xml) : null;
    }

    private XElement? GetObjectProperty(Calendar cal, ObjectInfo obj, XName name, PropRequest request)
    {
        if (name == Ns.Dav + "getetag") return new XElement(name, obj.ETag);
        if (name == Ns.Dav + "getcontenttype")
            return new XElement(name, $"text/calendar; charset=utf-8; component={obj.ComponentType.ToLowerInvariant()}");
        if (name == Ns.Dav + "getcontentlength") return new XElement(name, obj.Size);
        if (name == Ns.Dav + "getlastmodified") return new XElement(name, obj.LastModified.ToString("R"));
        if (name == Ns.CalDav + "calendar-data" && obj.Data is not null)
        {
            var data = IcsText.RemoveInvalidCharacters(obj.Data);
            return new XElement(name, request.CalendarData!.Render(data, request.FloatingZone(cal.Id), _recurrences, logger));
        }
        return null;
    }

    private readonly RecurrenceBudget _recurrences = new(time);

    private static string CTagValue(Calendar c) => $"ctag-{c.Id}-{c.CTag}";
    private static string CalendarEtag(Calendar c) => $"\"{CTagValue(c)}\"";
    private static SyncToken CurrentToken(Calendar c) => new(c.Id, c.CTag, c.CTag);

    // -------------------------------------------------------------------------
    // Access control (RFC 3744), read-only: owners can do everything
    // -------------------------------------------------------------------------

    private static XElement Privilege(XName name) => new(Ns.Dav + "privilege", new XElement(name));

    private XElement Acl() => new(Ns.Dav + "acl", new XElement(Ns.Dav + "ace",
        new XElement(Ns.Dav + "principal", Href(PrincipalHref)),
        new XElement(Ns.Dav + "grant", Privilege(Ns.Dav + "all")),
        new XElement(Ns.Dav + "protected")));

    private static XElement SupportedPrivilegeSet()
    {
        static XElement Supported(XName name, string description, params XElement[] parts) =>
            new(Ns.Dav + "supported-privilege", Privilege(name),
                new XElement(Ns.Dav + "description", new XAttribute(XNamespace.Xml + "lang", "en"), description), parts);

        return new XElement(Ns.Dav + "supported-privilege-set",
            Supported(Ns.Dav + "all", "Any operation",
                Supported(Ns.Dav + "read", "Read", Supported(Ns.CalDav + "read-free-busy", "Read busy times")),
                Supported(Ns.Dav + "read-acl", "Read the access rights"),
                Supported(Ns.Dav + "read-current-user-privilege-set", "Read own privileges"),
                Supported(Ns.Dav + "write", "Write",
                    Supported(Ns.Dav + "write-properties", "Change properties"),
                    Supported(Ns.Dav + "write-content", "Change content"),
                    Supported(Ns.Dav + "bind", "Add to a collection"),
                    Supported(Ns.Dav + "unbind", "Remove from a collection"))));
    }

    // -------------------------------------------------------------------------
    // Requested properties
    // -------------------------------------------------------------------------

    /// <summary>More than any client asks for; each one is repeated for each object of a calendar.</summary>
    private const int MaxRequestedProps = 100;

    private enum PropMode { Prop, AllProp, PropName }

    /// <summary>The properties a request asks for.</summary>
    private sealed record PropRequest(PropMode Mode, IReadOnlyList<XName> Names, CalendarDataRequest? CalendarData)
    {
        /// <summary>Zone of the dates without a zone, by calendar.</summary>
        public Func<int, DateTimeZone?> FloatingZone { get; init; } = _ => null;

        public static PropRequest Parse(XElement? container)
        {
            if (container?.Element(Ns.Dav + "propname") is not null) return new(PropMode.PropName, [], null);
            var allProp = container?.Element(Ns.Dav + "prop") is null;
            var wanted = container?.Element(Ns.Dav + (allProp ? "include" : "prop"))?.Elements().ToList() ?? [];
            var names = wanted.Select(e => e.Name).Distinct().ToList();
            if (names.Count > MaxRequestedProps) throw new BadRequestException("Too many properties");
            var data = wanted.Find(e => e.Name == Ns.CalDav + "calendar-data");
            return new(allProp ? PropMode.AllProp : PropMode.Prop, names, data is null ? null : CalendarDataRequest.Parse(data));
        }
    }

    private XElement BuildResponse(Res r, PropRequest request)
    {
        var props = new List<(XElement, int)>();
        if (request.Mode != PropMode.Prop)
        {
            foreach (var n in AllProps.Concat(r.DeadProperties.Keys).Except(request.Names))
            {
                if (GetProperty(r, n, request) is { } value)
                    props.Add((request.Mode == PropMode.PropName ? new XElement(n) : value, 200));
            }
        }
        foreach (var n in request.Names)
        {
            var value = GetProperty(r, n, request);
            props.Add(value is null ? (new XElement(n), 404) : (value, 200));
        }
        return DavXml.Response(r.Href, props);
    }

    /// <summary>Adds to calendars the properties set by clients.</summary>
    private async Task<List<Res>> WithDeadPropertiesAsync(List<Res> resources)
    {
        var ids = resources.Where(r => r.Kind == DavResourceKind.Calendar).Select(r => r.Calendar!.Id).ToList();
        if (ids.Count == 0) return resources;
        var all = (await db.CalendarProperties.AsNoTracking().Where(p => ids.Contains(p.CalendarId)).ToListAsync(_aborted))
            .ToLookup(p => p.CalendarId);
        return resources.ConvertAll(r => r.Kind != DavResourceKind.Calendar ? r : r with
        {
            DeadProperties = all[r.Calendar!.Id].ToDictionary(p => XName.Get(p.Name), p => p.Xml),
        });
    }

    // -------------------------------------------------------------------------
    // PROPFIND
    // -------------------------------------------------------------------------

    private async Task PropfindAsync(HttpContext ctx, DavPath p)
    {
        var res = await ResolveAsync(p);
        var doc = await DavXml.ReadBodyAsync(ctx.Request, _aborted);
        if (doc?.Root is { } root && root.Name != Ns.Dav + "propfind")
            throw new BadRequestException("Expected DAV:propfind");
        var request = PropRequest.Parse(doc?.Root);

        var resources = new List<Res> { res };
        if (ctx.Request.Headers["Depth"] != "0") resources.AddRange(await ChildrenAsync(res));
        await DavXml.WriteMultistatusAsync(ctx.Response, ResponsesAsync(await WithDeadPropertiesAsync(resources), request));
    }

    /// <summary>
    /// One response per resource. Resources of kind Object without an object no
    /// longer exist and are answered with a 404.
    /// </summary>
    private async IAsyncEnumerable<XElement> ResponsesAsync(IEnumerable<Res> resources, PropRequest request)
    {
        await foreach (var r in LoadedAsync(resources, withData: request.CalendarData is not null))
        {
            yield return r is { Kind: DavResourceKind.Object, Object: null }
                ? DavXml.StatusResponse(r.Href, 404)
                : BuildResponse(r, request);
        }
    }

    // -------------------------------------------------------------------------
    // PROPPATCH (calendar collections)
    // -------------------------------------------------------------------------

    private async Task ProppatchAsync(HttpContext ctx, DavPath p)
    {
        var res = await ResolveAsync(p);
        var doc = await DavXml.ReadBodyAsync(ctx.Request, _aborted);
        if (doc?.Root is not { } root || root.Name != Ns.Dav + "propertyupdate")
            throw new BadRequestException("Expected DAV:propertyupdate");

        var updates = new List<(XElement Prop, bool Remove)>();
        foreach (var op in root.Elements())
        {
            var remove = op.Name == Ns.Dav + "remove";
            if (!remove && op.Name != Ns.Dav + "set") continue;
            foreach (var prop in op.Elements(Ns.Dav + "prop").Elements()) updates.Add((prop, remove));
        }
        if (updates.Count == 0) throw new BadRequestException("No property to change");

        var errors = updates.ConvertAll(u => res.Kind == DavResourceKind.Calendar ? PropertyError(u.Prop, u.Remove) : 403);
        if (errors.All(e => e is null))
        {
            await InTransactionAsync(async () =>
            {
                var cal = (await LockCalendarAsync(p.Calendar!) ?? throw DavException.NotFound()).Calendar;
                await ApplyPropertiesAsync(cal, updates);
                return cal;
            });
        }
        // All or nothing: one refused property makes the others fail.
        var failed = errors.Any(e => e is not null);
        var statuses = updates.Zip(errors, (u, error) => (new XElement(u.Prop.Name), error ?? (failed ? 424 : 200)));
        await DavXml.WriteMultistatusAsync(ctx.Response, DavXml.Response(res.Href, statuses));
    }
}
