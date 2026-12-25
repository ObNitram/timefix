using System.Xml.Linq;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;
using TimeFix.Server.Auth;
using TimeFix.Server.Data;

namespace TimeFix.Server.CalDav;

/// <summary>
/// CalDAV server (RFC 4791 over WebDAV RFC 4918, with the sync-collection
/// report of RFC 6578).
///
/// Layout:
///   /dav/principals/{user}/             principal (calendar-home-set)
///   /dav/calendars/{user}/              calendar home (list of calendars)
///   /dav/calendars/{user}/{calendar}/   calendar collection
///   /dav/calendars/{user}/{calendar}/{name}.ics   calendar object
/// Users only see their own resources.
///
/// This file finds the resources and dispatches the requests; the others hold
/// the properties, the collections, the objects and the reports.
/// </summary>
public partial class CalDavHandler(TimeFixDbContext db, ILogger<CalDavHandler> logger, IOptions<CalDavOptions> options)
{
    public static readonly string[] Methods =
        ["PROPFIND", "PROPPATCH", "MKCALENDAR", "REPORT", "GET", "HEAD", "PUT", "DELETE", "COPY", "MOVE"];

    public const string AllowHeader =
        "OPTIONS, GET, HEAD, PUT, DELETE, COPY, MOVE, PROPFIND, PROPPATCH, MKCALENDAR, REPORT";

    public const string DavHeader = "1, 3, calendar-access";

    /// <summary>What a request needs to know about an object. The text is only there when it was asked for.</summary>
    private sealed record ObjectInfo(int Id, string Name, string ComponentType, string ETag, int Size, long Revision,
        DateTime LastModified, long? FirstStartMs, long? LastEndMs, string? Data);

    private sealed record Res(string Href, DavResourceKind Kind, Calendar? Calendar = null, ObjectInfo? Object = null)
    {
        /// <summary>Properties of the calendar set by clients, by name.</summary>
        public IReadOnlyDictionary<XName, string> DeadProperties { get; init; } = new Dictionary<XName, string>();
    }

    private readonly CalDavOptions _options = options.Value;
    private User _user = null!;
    private string _base = "";
    private CancellationToken _aborted;

    public static Task Options(HttpContext ctx)
    {
        ctx.Response.Headers.Allow = AllowHeader;
        ctx.Response.Headers["DAV"] = DavHeader;
        ctx.Response.StatusCode = StatusCodes.Status200OK;
        return Task.CompletedTask;
    }

    public async Task HandleAsync(HttpContext ctx, string? path)
    {
        var user = await db.Users.FindAsync(ctx.User.UserId());
        if (user is null)
        {
            ctx.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return;
        }
        _user = user;
        _base = ctx.Request.PathBase.Value ?? "";
        _aborted = ctx.RequestAborted;
        ctx.Response.Headers["DAV"] = DavHeader;
        // Everything here was written by clients: a browser must not guess its type.
        ctx.Response.Headers.XContentTypeOptions = "nosniff";

        var p = DavPath.Parse(path);
        if (p.Kind == DavResourceKind.Unknown || (p.User is not null && p.User != user.Username))
        {
            ctx.Response.StatusCode = StatusCodes.Status404NotFound;
            return;
        }

        try
        {
            await DispatchAsync(ctx, p);
        }
        catch (BadRequestException e)
        {
            ctx.Response.StatusCode = StatusCodes.Status400BadRequest;
            ctx.Response.ContentType = "text/plain; charset=utf-8";
            await ctx.Response.WriteAsync(e.Message);
        }
        catch (DavException e)
        {
            if (e.Status == StatusCodes.Status405MethodNotAllowed) ctx.Response.Headers.Allow = AllowHeader;
            if (e.Error is { } error) await DavXml.WriteAsync(ctx.Response, e.Status, error);
            else ctx.Response.StatusCode = e.Status;
        }
    }

    private Task DispatchAsync(HttpContext ctx, DavPath p) => ctx.Request.Method switch
    {
        "PROPFIND" => PropfindAsync(ctx, p),
        "PROPPATCH" => ProppatchAsync(ctx, p),
        "MKCALENDAR" => MkcalendarAsync(ctx, p),
        "REPORT" => ReportAsync(ctx, p),
        "GET" or "HEAD" => GetAsync(ctx, p),
        "PUT" => PutAsync(ctx, p),
        "DELETE" => DeleteAsync(ctx, p),
        "COPY" => CopyOrMoveAsync(ctx, p, move: false),
        "MOVE" => CopyOrMoveAsync(ctx, p, move: true),
        _ => throw DavException.NotAllowed(),
    };

    // -------------------------------------------------------------------------
    // Reading
    // -------------------------------------------------------------------------

    private string PrincipalHref => DavPath.PrincipalHref(_base, _user.Username);
    private string HomeHref => DavPath.HomeHref(_base, _user.Username);
    private string CalendarHref(Calendar c) => DavPath.CalendarHref(_base, _user.Username, c.Slug);
    private string ObjectHref(Calendar c, string name) => DavPath.ObjectHref(_base, _user.Username, c.Slug, name);

    private IQueryable<Calendar> Calendars => db.Calendars.AsNoTracking().Where(c => c.OwnerId == _user.Id);

    private IQueryable<CalendarObject> ObjectsOf(Calendar cal) =>
        db.CalendarObjects.AsNoTracking().Where(o => o.CalendarId == cal.Id);

    private static IQueryable<ObjectInfo> Infos(IQueryable<CalendarObject> objects, bool withData) =>
        objects.Select(o => new ObjectInfo(o.Id, o.Name, o.ComponentType, o.ETag, o.Size, o.Revision,
            o.LastModified, o.FirstStartMs, o.LastEndMs, withData ? o.Data : null));

    private Res CalendarRes(Calendar cal) => new(CalendarHref(cal), DavResourceKind.Calendar, cal);

    private Res ObjectRes(Calendar cal, ObjectInfo info) =>
        new(ObjectHref(cal, info.Name), DavResourceKind.Object, cal, info);

    /// <summary>Finds the resource of a URL, without the text of objects.</summary>
    /// <exception cref="DavException">404 when it does not exist.</exception>
    private async Task<Res> ResolveAsync(DavPath p)
    {
        switch (p.Kind)
        {
            case DavResourceKind.Root: return new Res(_base + DavPath.Prefix + "/", p.Kind);
            case DavResourceKind.Principals: return new Res(_base + DavPath.Prefix + "/principals/", p.Kind);
            case DavResourceKind.Calendars: return new Res(_base + DavPath.Prefix + "/calendars/", p.Kind);
            case DavResourceKind.Principal: return new Res(PrincipalHref, p.Kind);
            case DavResourceKind.CalendarHome: return new Res(HomeHref, p.Kind);
        }
        var cal = await Calendars.FirstOrDefaultAsync(c => c.Slug == p.Calendar, _aborted) ?? throw DavException.NotFound();
        if (p.Kind == DavResourceKind.Calendar) return CalendarRes(cal);
        var info = await Infos(ObjectsOf(cal).Where(o => o.Name == p.Object), withData: false).FirstOrDefaultAsync(_aborted);
        return info is null ? throw DavException.NotFound() : ObjectRes(cal, info);
    }

    private async Task<List<Res>> ChildrenAsync(Res r)
    {
        switch (r.Kind)
        {
            case DavResourceKind.Root:
                return [new Res(PrincipalHref, DavResourceKind.Principal), new Res(HomeHref, DavResourceKind.CalendarHome)];
            case DavResourceKind.Principals:
                return [new Res(PrincipalHref, DavResourceKind.Principal)];
            case DavResourceKind.Calendars:
                return [new Res(HomeHref, DavResourceKind.CalendarHome)];
            case DavResourceKind.CalendarHome:
                return (await Calendars.OrderBy(c => c.Id).ToListAsync(_aborted)).ConvertAll(CalendarRes);
            case DavResourceKind.Calendar:
                var infos = await Infos(ObjectsOf(r.Calendar!).OrderBy(o => o.Id), withData: false).ToListAsync(_aborted);
                return infos.ConvertAll(o => ObjectRes(r.Calendar!, o));
            default:
                return [];
        }
    }

    /// <summary>Objects read at once: enough for speed, little enough for the memory.</summary>
    private const int MaxBatchCount = 200;
    private const int MaxBatchBytes = 4_000_000;

    /// <summary>
    /// Adds the text to objects, by small batches so that a large calendar is
    /// never in memory as a whole. Objects are read again with it, hence an ETag
    /// that always goes with the text; one deleted meanwhile comes without
    /// <see cref="Res.Object"/>. Resources of other kinds pass through.
    /// </summary>
    private async IAsyncEnumerable<Res> LoadedAsync(IEnumerable<Res> resources, bool withData)
    {
        var batch = new List<Res>();
        long bytes = 0;
        foreach (var r in resources)
        {
            if (!withData)
            {
                yield return r;
                continue;
            }
            batch.Add(r);
            bytes += r.Object?.Size ?? 0;
            if (batch.Count < MaxBatchCount && bytes < MaxBatchBytes) continue;
            foreach (var loaded in await LoadBatchAsync(batch)) yield return loaded;
            batch.Clear();
            bytes = 0;
        }
        foreach (var loaded in await LoadBatchAsync(batch)) yield return loaded;
    }

    private async Task<List<Res>> LoadBatchAsync(List<Res> batch)
    {
        var ids = batch.Where(r => r.Object is not null).Select(r => r.Object!.Id).ToList();
        if (ids.Count == 0) return [.. batch];
        var infos = await Infos(db.CalendarObjects.AsNoTracking().Where(o => ids.Contains(o.Id)), withData: true)
            .ToDictionaryAsync(o => o.Id, _aborted);
        return batch.ConvertAll(r => r.Object is null ? r : r with { Object = infos.GetValueOrDefault(r.Object.Id) });
    }

    // -------------------------------------------------------------------------
    // Writing
    // -------------------------------------------------------------------------

    /// <summary>
    /// A calendar locked for a change. <paramref name="Change"/> is the entry
    /// that this change adds to its history.
    /// </summary>
    private sealed record CalendarWrite(Calendar Calendar, CalendarChange Change);

    /// <summary>
    /// Runs a change as a whole or not at all: an exception, for example a
    /// failed precondition, leaves nothing behind.
    /// </summary>
    private Task<T> InTransactionAsync<T>(Func<Task<T>> change) =>
        db.Database.CreateExecutionStrategy().ExecuteAsync(async () =>
        {
            db.ChangeTracker.Clear();
            await using var transaction = await db.Database.BeginTransactionAsync();
            var result = await change();
            await db.SaveChangesAsync();
            await transaction.CommitAsync();
            return result;
        });

    /// <summary>
    /// Gives a calendar its next revision. This must come first in the
    /// transaction: it makes the other writers of the calendar wait, so what is
    /// read and compared afterwards (ETags, UIDs, quotas) cannot change before
    /// the commit. Returns null when the calendar does not exist.
    /// </summary>
    private async Task<CalendarWrite?> LockCalendarAsync(string slug)
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var found = await db.Calendars.Where(c => c.OwnerId == _user.Id && c.Slug == slug)
            .ExecuteUpdateAsync(s => s.SetProperty(c => c.CTag, c => c.CTag >= now ? c.CTag + 1 : now));
        if (found == 0) return null;

        var cal = await db.Calendars.SingleAsync(c => c.OwnerId == _user.Id && c.Slug == slug);
        var change = new CalendarChange { CalendarId = cal.Id, Revision = cal.CTag };
        db.CalendarChanges.Add(change);
        var oldest = now - (long)SyncToken.Retention.TotalMilliseconds;
        await db.CalendarChanges.Where(c => c.CalendarId == cal.Id && c.Revision < oldest).ExecuteDeleteAsync();
        return new CalendarWrite(cal, change);
    }

    /// <summary>Checks If-Match and If-None-Match (RFC 7232); <paramref name="etag"/> is null for a new resource.</summary>
    private static void CheckPreconditions(HttpRequest request, string? etag)
    {
        var ifMatch = request.Headers.IfMatch.ToString();
        var ifNoneMatch = request.Headers.IfNoneMatch.ToString();
        if ((ifMatch.Length > 0 && (etag is null || !EtagMatches(ifMatch, etag))) ||
            (ifNoneMatch.Length > 0 && etag is not null && EtagMatches(ifNoneMatch, etag)))
            throw DavException.PreconditionFailed();
    }

    private static bool EtagMatches(string header, string etag) =>
        header.Split(',').Select(v => v.Trim()).Any(v => v == "*" || v == etag || v == "W/" + etag);
}
