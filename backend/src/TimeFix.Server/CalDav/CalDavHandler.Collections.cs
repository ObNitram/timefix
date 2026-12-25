using System.Text.RegularExpressions;
using System.Xml.Linq;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using TimeFix.Server.Data;

namespace TimeFix.Server.CalDav;

/// <summary>Calendar collections: MKCALENDAR, and the values of their properties.</summary>
public partial class CalDavHandler
{
    private const int MaxDisplayNameLength = 256;
    private const int MaxDescriptionLength = 10_000;

    /// <summary>Limits of the properties that only clients understand.</summary>
    private const int MaxDeadProperties = 50;
    private const int MaxDeadPropertyLength = 50_000;
    private const int MaxPropertyNameLength = 256;

    [GeneratedRegex("^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$")]
    private static partial Regex ColorRegex();

    [GeneratedRegex("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")]
    private static partial Regex SlugRegex();

    /// <summary>Status that explains why a property of a calendar cannot be changed, or null.</summary>
    private static int? PropertyError(XElement prop, bool remove)
    {
        if (ProtectedProps.Contains(prop.Name)) return 403;
        if (remove) return null;
        var value = prop.Value.Trim();
        if (prop.Name == Ns.Dav + "displayname") return value.Length is > 0 and <= MaxDisplayNameLength ? null : 403;
        if (prop.Name == Ns.Apple + "calendar-color") return ColorRegex().IsMatch(value) ? null : 403;
        if (prop.Name == Ns.CalDav + "calendar-description") return value.Length <= MaxDescriptionLength ? null : 507;
        return prop.Name.ToString().Length <= MaxPropertyNameLength && DeadPropertyXml(prop).Length <= MaxDeadPropertyLength
            ? null
            : 507;
    }

    private static string DeadPropertyXml(XElement prop) => prop.ToString(SaveOptions.DisableFormatting);

    private async Task ApplyPropertiesAsync(Calendar cal, IEnumerable<(XElement Prop, bool Remove)> updates)
    {
        var dead = await db.CalendarProperties.Where(p => p.CalendarId == cal.Id).ToDictionaryAsync(p => p.Name);
        foreach (var (prop, remove) in updates)
        {
            var value = prop.Value.Trim();
            if (prop.Name == Ns.Dav + "displayname") cal.DisplayName = remove ? cal.Slug : value;
            else if (prop.Name == Ns.CalDav + "calendar-description") cal.Description = remove ? null : value;
            else if (prop.Name == Ns.Apple + "calendar-color") cal.Color = remove ? null : value;
            else
            {
                var name = prop.Name.ToString();
                if (remove)
                {
                    if (dead.Remove(name, out var old)) db.CalendarProperties.Remove(old);
                }
                else if (dead.TryGetValue(name, out var existing)) existing.Xml = DeadPropertyXml(prop);
                else
                {
                    var added = new CalendarProperty { CalendarId = cal.Id, Name = name, Xml = DeadPropertyXml(prop) };
                    dead[name] = added;
                    db.CalendarProperties.Add(added);
                }
            }
        }
        if (dead.Count > MaxDeadProperties) throw DavException.QuotaExceeded();
    }

    private async Task MkcalendarAsync(HttpContext ctx, DavPath p)
    {
        if (p.Kind != DavResourceKind.Calendar || !SlugRegex().IsMatch(p.Calendar!))
            throw new DavException(403, Ns.CalDav + "calendar-collection-location-ok");
        if (await Calendars.AnyAsync(c => c.Slug == p.Calendar, _aborted)) throw DavException.NotAllowed();

        var doc = await DavXml.ReadBodyAsync(ctx.Request, _aborted);
        var props = doc?.Root?.Elements(Ns.Dav + "set").Elements(Ns.Dav + "prop").Elements().ToList() ?? [];
        var cal = new Calendar { OwnerId = _user.Id, Slug = p.Calendar!, DisplayName = p.Calendar! };

        var components = props.Find(e => e.Name == Ns.CalDav + "supported-calendar-component-set");
        if (components is not null) cal.Components = SupportedComponents(components);

        // Clients send properties of their own, and some that they cannot choose:
        // the first are kept, the second ignored. Only a bad value is an error.
        props.RemoveAll(e => ProtectedProps.Contains(e.Name));
        var errors = props.ConvertAll(e => PropertyError(e, remove: false));
        if (errors.Any(e => e is not null))
        {
            var statuses = props.Zip(errors, (e, error) => (new XElement(e.Name), error ?? 424));
            await DavXml.WriteAsync(ctx.Response, 403,
                new XElement(Ns.CalDav + "mkcalendar-response", DavXml.PropStats(statuses)));
            return;
        }

        if (_options.MaxCalendarsPerUser > 0 && await Calendars.CountAsync(_aborted) >= _options.MaxCalendarsPerUser)
            throw DavException.QuotaExceeded();
        try
        {
            await InTransactionAsync(async () =>
            {
                db.Calendars.Add(cal);
                await db.SaveChangesAsync();
                await ApplyPropertiesAsync(cal, props.Select(e => (e, false)));
                return cal;
            });
        }
        catch (DbUpdateException e) when (IsUniqueViolation(e))
        {
            // Another request created it meanwhile.
            throw DavException.NotAllowed();
        }
        ctx.Response.Headers.CacheControl = "no-cache";
        ctx.Response.StatusCode = StatusCodes.Status201Created;
    }

    /// <summary>Component types chosen for a new calendar, among those the server knows.</summary>
    private static string SupportedComponents(XElement set)
    {
        var wanted = set.Elements(Ns.CalDav + "comp").Select(c => c.Attribute("name")?.Value.Trim().ToUpperInvariant()).ToList();
        var accepted = Calendar.AllComponents.Split(',').Where(c => wanted.Contains(c)).ToList();
        return accepted.Count > 0
            ? string.Join(',', accepted)
            : throw new DavException(403, Ns.CalDav + "supported-calendar-component");
    }

    private static bool IsUniqueViolation(DbUpdateException e) => e.InnerException is
        PostgresException { SqlState: PostgresErrorCodes.UniqueViolation } or
        SqliteException { SqliteExtendedErrorCode: 2067 }; // SQLITE_CONSTRAINT_UNIQUE
}
