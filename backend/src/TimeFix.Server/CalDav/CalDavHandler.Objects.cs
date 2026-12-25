using System.Security.Cryptography;
using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.Net.Http.Headers;
using TimeFix.Server.Data;

namespace TimeFix.Server.CalDav;

/// <summary>Calendar objects and export: GET, PUT, DELETE, COPY and MOVE.</summary>
public partial class CalDavHandler
{
    private const int MaxUidLength = 512;

    // -------------------------------------------------------------------------
    // GET / HEAD
    // -------------------------------------------------------------------------

    private async Task GetAsync(HttpContext ctx, DavPath p)
    {
        var res = await ResolveAsync(p);
        switch (res.Kind)
        {
            case DavResourceKind.Object: await GetObjectAsync(ctx, res); break;
            case DavResourceKind.Calendar: await ExportAsync(ctx, res.Calendar!); break;
            default: throw DavException.NotAllowed();
        }
    }

    /// <summary>Sends the ETag, and nothing else when the client already has this version.</summary>
    private static bool IsNotModified(HttpContext ctx, string etag)
    {
        ctx.Response.Headers.ETag = etag;
        var known = ctx.Request.Headers.IfNoneMatch.ToString();
        if (known.Length == 0 || !EtagMatches(known, etag)) return false;
        ctx.Response.StatusCode = StatusCodes.Status304NotModified;
        return true;
    }

    private async Task GetObjectAsync(HttpContext ctx, Res res)
    {
        if (IsNotModified(ctx, res.Object!.ETag)) return;
        var obj = (await LoadBatchAsync([res]))[0].Object ?? throw DavException.NotFound();
        var body = Encoding.UTF8.GetBytes(IcsText.RemoveInvalidCharacters(obj.Data!));
        ctx.Response.Headers.ETag = obj.ETag;
        ctx.Response.Headers.LastModified = obj.LastModified.ToString("R");
        ctx.Response.ContentType = "text/calendar; charset=utf-8";
        ctx.Response.ContentLength = body.Length;
        if (!HttpMethods.IsHead(ctx.Request.Method)) await ctx.Response.Body.WriteAsync(body, _aborted);
    }

    /// <summary>Sends a whole calendar as one .ics file (export or subscription).</summary>
    private async Task ExportAsync(HttpContext ctx, Calendar cal)
    {
        if (IsNotModified(ctx, CalendarEtag(cal))) return;
        var disposition = new ContentDispositionHeaderValue("attachment");
        disposition.SetHttpFileName(cal.Slug + ".ics");
        ctx.Response.Headers.ContentDisposition = disposition.ToString();
        ctx.Response.ContentType = "text/calendar; charset=utf-8";
        if (HttpMethods.IsHead(ctx.Request.Method)) return;

        var objects = await ChildrenAsync(CalendarRes(cal));
        var export = new CalendarExport(cal.DisplayName, FirstYear(objects), DateTime.UtcNow.Year);
        await ctx.Response.WriteAsync(export.Start(), _aborted);
        await foreach (var r in LoadedAsync(objects, withData: true))
        {
            if (r.Object is null) continue;
            string text;
            try
            {
                text = export.Add(IcsText.RemoveInvalidCharacters(r.Object.Data!));
            }
            catch (Exception e)
            {
                logger.LogWarning(e, "Left {Href} out of the export", r.Href);
                continue;
            }
            await ctx.Response.WriteAsync(text, _aborted);
        }
        await ctx.Response.WriteAsync(export.End(), _aborted);
    }

    /// <summary>Year since when the time zones of an export must be right.</summary>
    private static int FirstYear(List<Res> objects)
    {
        var first = objects.Select(r => r.Object!.FirstStartMs ?? 0).DefaultIfEmpty().Min();
        var from = new DateTimeOffset(1900, 1, 2, 0, 0, 0, TimeSpan.Zero);
        return first <= from.ToUnixTimeMilliseconds()
            ? from.Year
            : Math.Min(IcsTime.FromMs(first).Wall.Year, DateTime.UtcNow.Year);
    }

    // -------------------------------------------------------------------------
    // PUT
    // -------------------------------------------------------------------------

    private async Task PutAsync(HttpContext ctx, DavPath p)
    {
        if (p.Kind != DavResourceKind.Object) throw DavException.NotAllowed();
        if (!DavPath.IsValidObjectName(p.Object!)) throw new DavException(403);

        // Read everything before the transaction: a slow client must not keep
        // the others from writing.
        var upload = await CalendarUpload.ReadAsync(ctx.Request, _options.MaxResourceSize, _aborted);
        var summary = Inspect(upload.Text);
        var utf8 = Encoding.UTF8.GetBytes(upload.Text);
        var etag = "\"" + Convert.ToHexString(SHA256.HashData(utf8))[..32].ToLowerInvariant() + "\"";

        var created = await InTransactionAsync(async () =>
        {
            var write = await LockCalendarAsync(p.Calendar!) ?? throw new DavException(409);
            var cal = write.Calendar;
            var obj = await db.CalendarObjects.FirstOrDefaultAsync(o => o.CalendarId == cal.Id && o.Name == p.Object);
            CheckPreconditions(ctx.Request, obj?.ETag);
            if (!cal.Accepts(summary.ComponentType))
                throw new DavException(403, Ns.CalDav + "supported-calendar-component");
            // Another event under the same name would silently destroy the first one.
            if (obj is not null && obj.Uid != summary.Uid && IcsText.Unescape(obj.Uid) != summary.Uid)
                throw UidConflict(cal, obj.Name);
            await CheckUidAsync(cal, summary.Uid, p.Object!);
            await CheckQuotasAsync(cal, isNew: obj is null, utf8.Length - (obj?.Size ?? 0));

            var isNew = obj is null;
            obj ??= db.CalendarObjects.Add(new CalendarObject
            {
                CalendarId = cal.Id,
                Name = p.Object!,
                Uid = "",
                ComponentType = "",
                Data = "",
                ETag = "",
            }).Entity;
            cal.ObjectCount += isNew ? 1 : 0;
            cal.DataBytes += utf8.Length - obj.Size;
            obj.Uid = summary.Uid;
            obj.ComponentType = summary.ComponentType;
            obj.Data = upload.Text;
            obj.Size = utf8.Length;
            obj.ETag = etag;
            obj.Revision = write.Change.Revision;
            obj.FirstStartMs = summary.FirstStartMs;
            obj.LastEndMs = summary.LastEndMs;
            obj.LastModified = DateTime.UtcNow;
            return isNew;
        });

        if (!upload.Altered) ctx.Response.Headers.ETag = etag;
        ctx.Response.StatusCode = created ? StatusCodes.Status201Created : StatusCodes.Status204NoContent;
    }

    private IcsSummary Inspect(string text)
    {
        try
        {
            var summary = IcsInspector.Inspect(text);
            if (summary.Uid.Length > MaxUidLength) throw new InvalidCalendarDataException("UID too long");
            return summary;
        }
        catch (InvalidCalendarDataException e)
        {
            logger.LogInformation("Rejected invalid calendar data: {Message}", e.Message);
            throw new DavException(403,
                Ns.CalDav + (e.BreaksObjectRules ? "valid-calendar-object-resource" : "valid-calendar-data"));
        }
    }

    private DavException UidConflict(Calendar cal, string name) =>
        new(403, Ns.CalDav + "no-uid-conflict", Href(ObjectHref(cal, name)));

    /// <summary>A UID is used once in a calendar, whatever the name of the object.</summary>
    private async Task CheckUidAsync(Calendar cal, string uid, string name, int? movedId = null)
    {
        var other = await db.CalendarObjects
            .Where(o => o.CalendarId == cal.Id && o.Uid == uid && o.Name != name && o.Id != movedId)
            .Select(o => o.Name).FirstOrDefaultAsync();
        if (other is not null) throw UidConflict(cal, other);
    }

    /// <summary>
    /// Checks the quotas before <paramref name="addedBytes"/> are written. What
    /// makes a calendar smaller is always allowed.
    /// </summary>
    private async Task CheckQuotasAsync(Calendar cal, bool isNew, long addedBytes)
    {
        if (isNew && _options.MaxObjectsPerCalendar > 0 && cal.ObjectCount >= _options.MaxObjectsPerCalendar)
            throw DavException.QuotaExceeded();
        if (addedBytes <= 0 || _options.MaxBytesPerUser <= 0) return;
        // The calendar is locked, not the others of the user: this change of
        // nothing makes their writers wait, so that the sum stays true until the
        // commit. Always after the calendars, or two writers could wait for each
        // other.
        await db.Users.Where(u => u.Id == _user.Id)
            .ExecuteUpdateAsync(s => s.SetProperty(u => u.CreatedAt, u => u.CreatedAt));
        var used = await db.Calendars.Where(c => c.OwnerId == _user.Id).SumAsync(c => c.DataBytes);
        if (used + addedBytes > _options.MaxBytesPerUser) throw DavException.QuotaExceeded();
    }

    // -------------------------------------------------------------------------
    // DELETE
    // -------------------------------------------------------------------------

    private async Task DeleteAsync(HttpContext ctx, DavPath p)
    {
        switch (p.Kind)
        {
            case DavResourceKind.Object:
                await InTransactionAsync(async () =>
                {
                    var write = await LockCalendarAsync(p.Calendar!) ?? throw DavException.NotFound();
                    var obj = await Infos(ObjectsOf(write.Calendar).Where(o => o.Name == p.Object), withData: false)
                        .FirstOrDefaultAsync() ?? throw DavException.NotFound();
                    CheckPreconditions(ctx.Request, obj.ETag);
                    await RemoveAsync(write, obj);
                    return obj;
                });
                break;
            case DavResourceKind.Calendar:
                await DeleteCalendarAsync(ctx.Request, p.Calendar!);
                break;
            default:
                await ResolveAsync(p);
                throw new DavException(403);
        }
        ctx.Response.StatusCode = StatusCodes.Status204NoContent;
    }

    private async Task RemoveAsync(CalendarWrite write, ObjectInfo obj)
    {
        await db.CalendarObjects.Where(o => o.Id == obj.Id).ExecuteDeleteAsync();
        write.Calendar.ObjectCount--;
        write.Calendar.DataBytes -= obj.Size;
        write.Change.DeletedName = obj.Name;
    }

    private async Task DeleteCalendarAsync(HttpRequest request, string slug)
    {
        while (true)
        {
            var cal = await Calendars.FirstOrDefaultAsync(c => c.Slug == slug) ?? throw DavException.NotFound();
            CheckPreconditions(request, CalendarEtag(cal));
            var matching = db.Calendars.Where(c => c.Id == cal.Id);
            // Delete the version that was checked, not a newer one.
            if (request.Headers.IfMatch.Count > 0) matching = matching.Where(c => c.CTag == cal.CTag);
            if (await matching.ExecuteDeleteAsync() > 0) return;
        }
    }

    // -------------------------------------------------------------------------
    // COPY / MOVE (objects, between the calendars of one user)
    // -------------------------------------------------------------------------

    private async Task CopyOrMoveAsync(HttpContext ctx, DavPath p, bool move)
    {
        // A calendar is renamed with its displayname; its URL does not change.
        if (p.Kind != DavResourceKind.Object) throw new DavException(403);
        var destination = ctx.Request.Headers["Destination"].ToString();
        if (destination.Length == 0) throw new BadRequestException("Missing Destination header");
        var to = DavPath.ParseHref(destination, _base) ?? throw new DavException(502);
        if (to.Kind != DavResourceKind.Object || to.User != _user.Username || !DavPath.IsValidObjectName(to.Object!) ||
            (to.Calendar, to.Object) == (p.Calendar, p.Object))
            throw new DavException(403);
        var overwrite = !ctx.Request.Headers["Overwrite"].ToString().Trim().Equals("F", StringComparison.OrdinalIgnoreCase);

        var created = await InTransactionAsync(async () =>
        {
            // Two calendars are always locked in the same order, or two moves in
            // opposite directions would wait for each other.
            var locked = new Dictionary<string, CalendarWrite?>();
            string[] slugs = move ? [p.Calendar!, to.Calendar!] : [to.Calendar!];
            foreach (var slug in slugs.Distinct().Order(StringComparer.Ordinal)) locked[slug] = await LockCalendarAsync(slug);

            var source = await db.CalendarObjects.FirstOrDefaultAsync(o =>
                             o.Calendar!.OwnerId == _user.Id && o.Calendar.Slug == p.Calendar && o.Name == p.Object)
                         ?? throw DavException.NotFound();
            CheckPreconditions(ctx.Request, source.ETag);
            var target = locked[to.Calendar!] ?? throw new DavException(409);
            if (!target.Calendar.Accepts(source.ComponentType))
                throw new DavException(403, Ns.CalDav + "supported-calendar-component");

            var replaced = await Infos(ObjectsOf(target.Calendar).Where(o => o.Name == to.Object), withData: false)
                .FirstOrDefaultAsync();
            if (replaced is not null)
            {
                if (!overwrite) throw DavException.PreconditionFailed();
                var uid = await ObjectsOf(target.Calendar).Where(o => o.Id == replaced.Id).Select(o => o.Uid).SingleAsync();
                if (uid != source.Uid) throw UidConflict(target.Calendar, replaced.Name);
            }
            await CheckUidAsync(target.Calendar, source.Uid, to.Object!, movedId: move ? source.Id : null);
            var sameCalendar = source.CalendarId == target.Calendar.Id;
            await CheckQuotasAsync(target.Calendar, isNew: replaced is null && !(move && sameCalendar),
                move ? 0 : source.Size - (replaced?.Size ?? 0));

            if (replaced is not null) await RemoveAsync(target, replaced);
            // The name exists again: it is a change, not a deletion.
            target.Change.DeletedName = null;
            if (move)
            {
                var from = locked[p.Calendar!]!;
                from.Change.DeletedName = source.Name;
                from.Calendar.ObjectCount--;
                from.Calendar.DataBytes -= source.Size;
                source.CalendarId = target.Calendar.Id;
                source.Name = to.Object!;
                source.Revision = target.Change.Revision;
            }
            else
            {
                db.CalendarObjects.Add(new CalendarObject
                {
                    CalendarId = target.Calendar.Id,
                    Name = to.Object!,
                    Uid = source.Uid,
                    ComponentType = source.ComponentType,
                    Data = source.Data,
                    Size = source.Size,
                    ETag = source.ETag,
                    Revision = target.Change.Revision,
                    FirstStartMs = source.FirstStartMs,
                    LastEndMs = source.LastEndMs,
                });
            }
            target.Calendar.ObjectCount++;
            target.Calendar.DataBytes += source.Size;
            return replaced is null;
        });
        ctx.Response.StatusCode = created ? StatusCodes.Status201Created : StatusCodes.Status204NoContent;
    }
}
