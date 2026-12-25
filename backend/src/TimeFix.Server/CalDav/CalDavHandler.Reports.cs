using System.Globalization;
using System.Xml.Linq;
using Microsoft.EntityFrameworkCore;
using NodaTime;
using TimeFix.Server.Data;
using Calendar = TimeFix.Server.Data.Calendar;

namespace TimeFix.Server.CalDav;

/// <summary>REPORT: calendar-query, calendar-multiget, free-busy-query and sync-collection.</summary>
public partial class CalDavHandler
{
    private const int MaxMultigetHrefs = 5000;

    private async Task ReportAsync(HttpContext ctx, DavPath p)
    {
        var res = await ResolveAsync(p);
        var doc = await DavXml.ReadBodyAsync(ctx.Request, _aborted);
        var root = doc?.Root ?? throw new BadRequestException("Missing REPORT body");

        if (root.Name == Ns.CalDav + "calendar-multiget") await MultigetAsync(ctx, root);
        else if (root.Name == Ns.CalDav + "calendar-query" && res.Calendar is not null) await QueryAsync(ctx, res, root);
        else if (root.Name == Ns.CalDav + "free-busy-query" && res.Kind == DavResourceKind.Calendar)
            await FreeBusyAsync(ctx, res.Calendar!, root);
        else if (root.Name == Ns.Dav + "sync-collection" && res.Kind == DavResourceKind.Calendar)
            await SyncCollectionAsync(ctx, res.Calendar!, root);
        else throw new DavException(403, Ns.Dav + "supported-report");
    }

    // -------------------------------------------------------------------------
    // Zone of the dates that have none
    // -------------------------------------------------------------------------

    /// <summary>
    /// Zone of all-day dates and floating times (RFC 4791 §7.3): the one of the
    /// query, else the one a client set on the calendar, else unknown.
    /// </summary>
    private async Task<Func<int, DateTimeZone?>> FloatingZonesAsync(XElement report, IEnumerable<int> calendarIds)
    {
        var asked = ZoneOf(report.Element(Ns.CalDav + "timezone-id")) ?? ZoneOf(report.Element(Ns.CalDav + "timezone"));
        if (asked is not null) return _ => asked;
        var name = (Ns.CalDav + "calendar-timezone").ToString();
        var zones = (await db.CalendarProperties.AsNoTracking()
                .Where(p => p.Name == name && calendarIds.Contains(p.CalendarId)).ToListAsync(_aborted))
            .ToDictionary(p => p.CalendarId, p => ZoneOf(XElement.Parse(p.Xml)));
        return id => zones.GetValueOrDefault(id);
    }

    /// <summary>Reads a zone given by name, or as an iCalendar text with a VTIMEZONE.</summary>
    private static DateTimeZone? ZoneOf(XElement? element)
    {
        if (element is null) return null;
        if (element.Name.LocalName == "timezone-id") return IcsZones.Find(element.Value);
        try
        {
            var calendar = IcsComponent.Parse(element.Value.Trim());
            var tzid = calendar.Components.Find(c => c.Name == "VTIMEZONE")?.Property("TZID")?.Value.Trim();
            return tzid is null ? null : new IcsZones(calendar, null).Resolve(tzid);
        }
        catch (InvalidCalendarDataException)
        {
            return null;
        }
    }

    // -------------------------------------------------------------------------
    // calendar-query
    // -------------------------------------------------------------------------

    private async Task QueryAsync(HttpContext ctx, Res res, XElement root)
    {
        var cal = res.Calendar!;
        var filterElement = root.Element(Ns.CalDav + "filter") ?? throw new BadRequestException("Missing CALDAV:filter");
        var filter = CalendarFilter.Parse(filterElement);
        var zones = await FloatingZonesAsync(root, [cal.Id]);
        var request = PropRequest.Parse(root) with { FloatingZone = zones };

        var query = filter.Prefilter(ObjectsOf(cal));
        if (res.Object is not null) query = query.Where(o => o.Id == res.Object.Id);
        var candidates = (await Infos(query.OrderBy(o => o.Id), withData: false).ToListAsync(_aborted))
            .ConvertAll(o => ObjectRes(cal, o));

        async IAsyncEnumerable<XElement> Responses()
        {
            await foreach (var r in LoadedAsync(candidates, withData: filter.NeedsData || request.CalendarData is not null))
            {
                if (r.Object is null || (filter.NeedsData && !Matches(filter, r, zones(cal.Id)))) continue;
                yield return BuildResponse(r, request);
            }
        }
        await DavXml.WriteMultistatusAsync(ctx.Response, Responses());
    }

    /// <summary>One object that cannot be read must not make the whole report fail.</summary>
    private bool Matches(CalendarFilter filter, Res r, DateTimeZone? floating)
    {
        try
        {
            var calendar = IcsComponent.Parse(r.Object!.Data!);
            _recurrences.Start();
            return filter.Matches(calendar, new OccurrenceFinder(calendar, floating, _recurrences));
        }
        catch (Exception e)
        {
            logger.LogWarning(e, "Cannot evaluate a filter on {Href}", r.Href);
            return false;
        }
        finally
        {
            _recurrences.Stop();
        }
    }

    // -------------------------------------------------------------------------
    // calendar-multiget
    // -------------------------------------------------------------------------

    private async Task MultigetAsync(HttpContext ctx, XElement root)
    {
        var request = PropRequest.Parse(root);
        var hrefs = root.Elements(Ns.Dav + "href").Select(e => e.Value.Trim()).Distinct().ToList();
        if (hrefs.Count > MaxMultigetHrefs) throw new BadRequestException("Too many hrefs");

        var paths = hrefs.ConvertAll(h =>
            DavPath.ParseHref(h, _base) is { Kind: DavResourceKind.Object } p && p.User == _user.Username ? p : null);
        var slugs = paths.OfType<DavPath>().Select(p => p.Calendar!).Distinct().ToList();
        var calendars = await Calendars.Where(c => slugs.Contains(c.Slug)).ToDictionaryAsync(c => c.Slug, _aborted);
        var found = new Dictionary<(string Calendar, string Name), Res>();
        foreach (var (slug, cal) in calendars)
        {
            var names = paths.OfType<DavPath>().Where(p => p.Calendar == slug).Select(p => p.Object!).Distinct();
            foreach (var chunk in names.Chunk(500))
            {
                var infos = Infos(ObjectsOf(cal).Where(o => chunk.Contains(o.Name)), withData: false);
                foreach (var o in await infos.ToListAsync(_aborted)) found[(slug, o.Name)] = ObjectRes(cal, o);
            }
        }

        // A missing object is answered with the href exactly as the client wrote it.
        var resources = paths.Select((p, i) =>
            p is not null && found.TryGetValue((p.Calendar!, p.Object!), out var r)
                ? r
                : new Res(hrefs[i], DavResourceKind.Object));
        var zones = await FloatingZonesAsync(root, calendars.Values.Select(c => c.Id));
        await DavXml.WriteMultistatusAsync(ctx.Response, ResponsesAsync(resources, request with { FloatingZone = zones }));
    }

    // -------------------------------------------------------------------------
    // free-busy-query
    // -------------------------------------------------------------------------

    private async Task FreeBusyAsync(HttpContext ctx, Calendar cal, XElement root)
    {
        var rangeElement = root.Element(Ns.CalDav + "time-range") ?? throw new BadRequestException("Missing CALDAV:time-range");
        var range = TimeRange.Parse(rangeElement, requireBoth: true);
        var zone = (await FloatingZonesAsync(root, [cal.Id]))(cal.Id);
        var candidates = await Infos(ObjectsOf(cal).Where(o => o.ComponentType == "VEVENT" &&
            (o.FirstStartMs == null || o.FirstStartMs < range.To) &&
            (o.LastEndMs == null || o.LastEndMs > range.From)), withData: false).ToListAsync(_aborted);

        var result = new FreeBusy(range);
        await foreach (var r in LoadedAsync(candidates.Select(o => ObjectRes(cal, o)), withData: true))
        {
            if (r.Object is null) continue;
            try
            {
                var calendar = IcsComponent.Parse(r.Object.Data!);
                _recurrences.Start();
                result.Add(calendar, zone, _recurrences);
            }
            catch (Exception e)
            {
                // Without the time to read the others, busy hours would be announced as free.
                if (_recurrences.IsSpent) throw new DavException(507, Ns.Dav + "number-of-matches-within-limits");
                logger.LogWarning(e, "Left {Href} out of the busy times", r.Href);
            }
            finally
            {
                _recurrences.Stop();
            }
        }
        ctx.Response.ContentType = "text/calendar; charset=utf-8";
        await ctx.Response.WriteAsync(result.ToCalendar(DateTime.UtcNow), _aborted);
    }

    // -------------------------------------------------------------------------
    // sync-collection (RFC 6578)
    // -------------------------------------------------------------------------

    private async Task SyncCollectionAsync(HttpContext ctx, Calendar cal, XElement root)
    {
        var request = PropRequest.Parse(root);
        var limit = Limit(root.Element(Ns.Dav + "limit"));
        var text = root.Element(Ns.Dav + "sync-token")?.Value.Trim() ?? "";
        // The revision was read before the objects: a change made meanwhile is
        // part of the next answer.
        var since = 0L;
        var changes = new List<(long Revision, Res Resource)>();
        if (text.Length > 0)
        {
            if (SyncToken.Parse(text) is not { } token || !await WasIssuedAsync(token, cal))
                throw new DavException(403, Ns.Dav + "valid-sync-token");
            since = token.Since;
            var deletions = await db.CalendarChanges.AsNoTracking()
                .Where(c => c.CalendarId == cal.Id && c.Revision > since && c.Revision <= cal.CTag && c.DeletedName != null)
                // A name used again is a modified object, not a deleted one.
                .Where(c => !db.CalendarObjects.Any(o => o.CalendarId == cal.Id && o.Name == c.DeletedName))
                .ToListAsync(_aborted);
            changes.AddRange(deletions.GroupBy(c => c.DeletedName!).Select(g =>
                (g.Max(c => c.Revision), new Res(ObjectHref(cal, g.Key), DavResourceKind.Object))));
        }
        var objects = await Infos(ObjectsOf(cal).Where(o => o.Revision > since && o.Revision <= cal.CTag), withData: false)
            .ToListAsync(_aborted);
        changes.AddRange(objects.Select(o => (o.Revision, ObjectRes(cal, o))));
        changes = [.. changes.OrderBy(c => c.Revision)];

        var next = CurrentToken(cal);
        IEnumerable<Res> resources = changes.Select(c => c.Resource);
        if (limit < changes.Count)
        {
            // Cut between two revisions, never inside one: the client asks for the rest with the token.
            var count = limit.Value;
            while (count < changes.Count && changes[count].Revision == changes[count - 1].Revision) count++;
            next = next with { Since = changes[count - 1].Revision };
            resources = resources.Take(count);
        }
        var truncated = next.Since != next.Issued;

        async IAsyncEnumerable<XElement> Responses()
        {
            await foreach (var r in ResponsesAsync(resources, request)) yield return r;
            if (truncated) yield return DavXml.StatusResponse(CalendarHref(cal), 507, Ns.Dav + "number-of-matches-within-limits");
        }
        await DavXml.WriteMultistatusAsync(ctx.Response, Responses(), next.ToString());
    }

    private static int? Limit(XElement? limit)
    {
        if (limit is null) return null;
        return int.TryParse(limit.Element(Ns.Dav + "nresults")?.Value.Trim(), NumberStyles.None, CultureInfo.InvariantCulture,
            out var count) && count > 0
            ? count
            : throw new BadRequestException("Invalid DAV:nresults");
    }

    /// <summary>
    /// A token is only good if this database gave it out: after a restored
    /// backup, a token from the lost period would hide what was lost.
    /// </summary>
    private async Task<bool> WasIssuedAsync(SyncToken token, Calendar cal)
    {
        if (token.CalendarId != cal.Id) return false;
        if (token.Issued == cal.CTag) return true;
        var oldest = DateTimeOffset.UtcNow - SyncToken.Retention;
        if (token.Issued < oldest.ToUnixTimeMilliseconds()) return false;
        return token.Issued == cal.FirstRevision ||
               await db.CalendarChanges.AnyAsync(c => c.CalendarId == cal.Id && c.Revision == token.Issued, _aborted);
    }
}
