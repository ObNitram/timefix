namespace TimeFix.Server.Data;

public class User
{
    public int Id { get; set; }

    /// <summary>Lower-case login, also used in CalDAV URLs.</summary>
    public required string Username { get; set; }

    public required string PasswordHash { get; set; }
    public bool IsAdmin { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
    public List<Calendar> Calendars { get; set; } = [];
}

/// <summary>A CalDAV calendar collection: /dav/calendars/{user}/{slug}/</summary>
public class Calendar
{
    public const string AllComponents = "VEVENT,VTODO,VJOURNAL";

    /// <summary>A new calendar starts at the revision of its creation time.</summary>
    public Calendar() => CTag = FirstRevision;

    public int Id { get; set; }
    public int OwnerId { get; set; }
    public User? Owner { get; set; }

    /// <summary>Last URL segment of the collection.</summary>
    public required string Slug { get; set; }

    public required string DisplayName { get; set; }
    public string? Description { get; set; }

    /// <summary>Color as "#RRGGBB" or "#RRGGBBAA" (Apple calendar-color).</summary>
    public string? Color { get; set; }

    /// <summary>Component types this calendar accepts, chosen when it is created.</summary>
    public string Components { get; set; } = AllComponents;

    /// <summary>
    /// Revision of the calendar, exposed as the CalendarServer "getctag" and in
    /// the sync token. It grows with every change and follows the clock (Unix
    /// milliseconds), so a value is never used twice, even when the calendar is
    /// deleted and created again or when a backup is restored.
    /// </summary>
    public long CTag { get; set; }

    /// <summary>Number and total size of the objects, kept up to date for the quotas.</summary>
    public int ObjectCount { get; set; }
    public long DataBytes { get; set; }

    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
    public List<CalendarObject> Objects { get; set; } = [];

    /// <summary>The revision an unchanged calendar has.</summary>
    public long FirstRevision =>
        new DateTimeOffset(DateTime.SpecifyKind(CreatedAt, DateTimeKind.Utc)).ToUnixTimeMilliseconds();

    public bool Accepts(string componentType) => Components.Split(',').Contains(componentType);
}

/// <summary>A calendar object resource (one .ics file).</summary>
public class CalendarObject
{
    public int Id { get; set; }
    public int CalendarId { get; set; }
    public Calendar? Calendar { get; set; }

    /// <summary>Resource name, e.g. "3f2a….ics".</summary>
    public required string Name { get; set; }

    /// <summary>iCalendar UID, unique inside a calendar (RFC 4791 §4.1).</summary>
    public required string Uid { get; set; }

    /// <summary>VEVENT, VTODO or VJOURNAL.</summary>
    public required string ComponentType { get; set; }

    public required string Data { get; set; }

    /// <summary>Size of <see cref="Data"/> in UTF-8 bytes, known without reading it.</summary>
    public int Size { get; set; }

    public required string ETag { get; set; }

    /// <summary>Revision of the calendar when this object was last written.</summary>
    public long Revision { get; set; }

    /// <summary>
    /// Conservative bounds of all occurrences, in Unix milliseconds (UTC),
    /// used for calendar-query time-range filters. Null means unbounded.
    /// </summary>
    public long? FirstStartMs { get; set; }
    public long? LastEndMs { get; set; }

    public DateTime LastModified { get; set; } = DateTime.UtcNow;
}

/// <summary>
/// One revision of a calendar. The history tells which sync tokens this
/// database really gave out, and which objects were deleted since then.
/// </summary>
public class CalendarChange
{
    public int CalendarId { get; set; }
    public long Revision { get; set; }

    /// <summary>Name of the object removed by this change, if any.</summary>
    public string? DeletedName { get; set; }
}

/// <summary>
/// A property set by a client that means nothing to the server (WebDAV "dead"
/// property), e.g. calendar-order or calendar-timezone.
/// </summary>
public class CalendarProperty
{
    public int CalendarId { get; set; }

    /// <summary>XML name as "{namespace}local".</summary>
    public required string Name { get; set; }

    /// <summary>The whole XML element.</summary>
    public required string Xml { get; set; }
}
