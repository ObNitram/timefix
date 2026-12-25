namespace TimeFix.Server.CalDav;

/// <summary>Limits of the CalDAV server ("CalDav" configuration section). For the quotas, 0 means no limit.</summary>
public sealed class CalDavOptions
{
    public const string Section = "CalDav";

    /// <summary>Largest event, attachments included, in bytes.</summary>
    public long MaxResourceSize { get; set; } = 1_000_000;

    public int MaxCalendarsPerUser { get; set; } = 100;
    public int MaxObjectsPerCalendar { get; set; } = 50_000;

    /// <summary>Total size of the events of one user, in bytes.</summary>
    public long MaxBytesPerUser { get; set; } = 1_000_000_000;
}
