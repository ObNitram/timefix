using System.Globalization;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Token of a sync-collection report (RFC 6578): the revision a client has
/// seen. When the answer was cut by a limit, <see cref="Since"/> is the last
/// change it received and <see cref="Issued"/> the revision of the calendar at
/// that time.
/// </summary>
public readonly record struct SyncToken(int CalendarId, long Issued, long Since)
{
    private const string Prefix = "urn:x-timefix:sync:";

    /// <summary>
    /// Deletions are remembered for a year. A client that was away longer
    /// downloads the calendar again.
    /// </summary>
    public static readonly TimeSpan Retention = TimeSpan.FromDays(365);

    public override string ToString() => Issued == Since
        ? FormattableString.Invariant($"{Prefix}{CalendarId}:{Issued}")
        : FormattableString.Invariant($"{Prefix}{CalendarId}:{Issued}:{Since}");

    public static SyncToken? Parse(string text)
    {
        if (!text.StartsWith(Prefix, StringComparison.Ordinal)) return null;
        var parts = text[Prefix.Length..].Split(':');
        var numbers = new long[parts.Length];
        for (var i = 0; i < parts.Length; i++)
        {
            if (!long.TryParse(parts[i], NumberStyles.None, CultureInfo.InvariantCulture, out numbers[i])) return null;
        }
        return numbers switch
        {
            [<= int.MaxValue and var id, var issued] => new SyncToken((int)id, issued, issued),
            [<= int.MaxValue and var id, var issued, var since] when since < issued => new SyncToken((int)id, issued, since),
            _ => null,
        };
    }
}
