using System.Globalization;
using NodaTime;
using TimeFix.Server.CalDav;

namespace TimeFix.Server.Tests;

/// <summary>The VTIMEZONE written by the server is read back and compared with the real zone.</summary>
public class VTimeZoneBuilderTests
{
    [Theory]
    [InlineData("Europe/Paris")]
    [InlineData("Europe/Dublin")] // winter time is the exception, not summer time
    [InlineData("America/New_York")]
    [InlineData("America/Sao_Paulo")] // no summer time any more
    [InlineData("Africa/Casablanca")] // follows Ramadan
    [InlineData("Australia/Lord_Howe")] // half an hour of summer time
    [InlineData("Pacific/Auckland")]
    [InlineData("Asia/Kolkata")]
    [InlineData("Etc/UTC")]
    public void Offsets_are_right_every_day(string id)
    {
        var zone = DateTimeZoneProviders.Tzdb[id];
        const int first = 2015, last = 2046;
        var component = IcsComponent.Parse($"BEGIN:VCALENDAR\r\n{VTimeZoneBuilder.Build("My/Zone", zone, first, 2026)}END:VCALENDAR\r\n")
            .Components.Single();
        Assert.Equal("My/Zone", component.Property("TZID")!.Value);

        var changes = component.Components.SelectMany(o => Starts(o, last).Select(start => (start, Offset(o)))).Order().ToList();
        for (var day = new LocalDateTime(first, 1, 1, 12, 0); day.Year < last; day = day.PlusDays(1))
        {
            var wall = day.ToDateTimeUnspecified();
            Assert.Equal((wall, zone.AtLeniently(day).Offset.Seconds / 60), (wall, changes.Last(c => c.start <= wall).Item2));
        }
    }

    [Fact]
    public void Zones_with_a_stable_rule_are_short()
    {
        var text = VTimeZoneBuilder.Build("Europe/Paris", DateTimeZoneProviders.Tzdb["Europe/Paris"], 2020, 2026).ToString();
        Assert.True(text.Length < 700, text);
        Assert.DoesNotContain("RDATE", text);
    }

    private static int Offset(IcsComponent observance)
    {
        var value = observance.Property("TZOFFSETTO")!.Value;
        return (value[0] == '-' ? -1 : 1) * (int.Parse(value[1..3]) * 60 + int.Parse(value[3..5]));
    }

    private static IEnumerable<DateTime> Starts(IcsComponent observance, int lastYear)
    {
        static DateTime Date(string s) => DateTime.ParseExact(s, "yyyyMMdd'T'HHmmss", CultureInfo.InvariantCulture);
        var start = Date(observance.Property("DTSTART")!.Value);
        yield return start;
        foreach (var value in observance.Property("RDATE")?.Value.Split(',') ?? []) yield return Date(value);
        if (observance.Property("RRULE") is not { } rule) yield break;

        // Only "FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU" is used.
        var parts = rule.Value.Split(';').Select(p => p.Split('=')).ToDictionary(p => p[0], p => p[1]);
        var (week, month) = (int.Parse(parts["BYDAY"][..^2]), int.Parse(parts["BYMONTH"]));
        for (var year = start.Year + 1; year <= lastYear; year++)
        {
            var days = Enumerable.Range(1, DateTime.DaysInMonth(year, month)).Select(d => new DateTime(year, month, d))
                .Where(d => d.DayOfWeek.ToString()[..2].Equals(parts["BYDAY"][^2..], StringComparison.OrdinalIgnoreCase)).ToList();
            yield return (week < 0 ? days[week + days.Count] : days[week - 1]) + start.TimeOfDay;
        }
    }
}
