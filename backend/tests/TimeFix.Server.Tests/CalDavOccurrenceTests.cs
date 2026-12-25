using System.Net;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>calendar-data transformed for the client, free-busy-query and export of a calendar.</summary>
public class CalDavOccurrenceTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;
    private const string Cal = "/dav/calendars/admin/default/";

    public CalDavOccurrenceTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    private async Task PutAsync(string name, params string[] components) => Assert.Equal(HttpStatusCode.Created,
        (await _admin.PutEventAsync($"{Cal}{name}.ics", Ics(components))).StatusCode);

    /// <summary>calendar-data of one object, as lines.</summary>
    private async Task<List<string>> DataAsync(string name, string content, string attributes = "")
    {
        var r = await _admin.ReportAsync(Cal, "c:calendar-multiget",
            $"<d:prop><c:calendar-data {attributes}>{content}</c:calendar-data></d:prop><d:href>{Cal}{name}.ics</d:href>");
        Assert.Equal(207, (int)r.StatusCode);
        // XML turns CRLF into LF.
        return (await r.XmlAsync()).Prop($"{Cal}{name}.ics", C + "calendar-data")!.Value.Trim().Split('\n').Select(l => l.Trim()).ToList();
    }

    private Task<List<string>> ExpandAsync(string name, string start, string end) =>
        DataAsync(name, $"<c:expand start=\"{start}\" end=\"{end}\"/>");

    private static List<string> Values(IEnumerable<string> lines, string property) =>
        lines.Where(l => l.StartsWith(property + ":") || l.StartsWith(property + ";")).ToList();

    private const string Series =
        """
        BEGIN:VEVENT
        UID:series
        DTSTAMP:20261001T000000Z
        SUMMARY:Series
        DTSTART;TZID=Europe/Paris:20261019T090000
        DTEND;TZID=Europe/Paris:20261019T100000
        RRULE:FREQ=WEEKLY;UNTIL=20261130T080000Z
        EXDATE;TZID=Europe/Paris:20261102T090000
        RDATE:20261104T120000Z
        BEGIN:VALARM
        ACTION:DISPLAY
        TRIGGER:-PT10M
        END:VALARM
        END:VEVENT
        """;

    private const string Moved =
        """
        BEGIN:VEVENT
        UID:series
        RECURRENCE-ID;TZID=Europe/Paris:20261109T090000
        SUMMARY:Moved
        DTSTART;TZID=Europe/Paris:20261110T140000
        DTEND;TZID=Europe/Paris:20261110T150000
        END:VEVENT
        """;

    [Fact]
    public async Task Expand_gives_each_occurrence_in_utc()
    {
        await PutAsync("series", "BEGIN:VTIMEZONE\nTZID:Europe/Paris\nEND:VTIMEZONE", Series, Moved);
        var lines = await ExpandAsync("series", "20261020T000000Z", "20261201T000000Z");

        // Summer time ends on 25 October: 9:00 in Paris becomes 8:00 UTC.
        Assert.Equal(["DTSTART:20261026T080000Z", "DTSTART:20261104T120000Z", "DTSTART:20261116T080000Z",
                "DTSTART:20261123T080000Z", "DTSTART:20261130T080000Z", "DTSTART:20261110T130000Z"],
            Values(lines, "DTSTART"));
        Assert.Contains("DTEND:20261104T130000Z", lines);
        Assert.Contains("RECURRENCE-ID:20261026T080000Z", lines);
        // A moved occurrence keeps the place it had in the series.
        Assert.Contains("RECURRENCE-ID:20261109T080000Z", lines);
        Assert.Equal(6, Values(lines, "UID").Count);
        Assert.Equal(5, lines.Count(l => l == "BEGIN:VALARM"));
        foreach (var gone in new[] { "RRULE", "RDATE", "EXDATE", "BEGIN:VTIMEZONE" }) Assert.Empty(Values(lines, gone));
        Assert.DoesNotContain(lines, l => l.Contains("TZID"));
    }

    [Fact]
    public async Task Expand_keeps_dates_and_single_events()
    {
        await PutAsync("days", "BEGIN:VEVENT\nUID:days\nDTSTART;VALUE=DATE:20261111\nDTEND;VALUE=DATE:20261113\nRRULE:FREQ=MONTHLY\nEND:VEVENT");
        var days = await ExpandAsync("days", "20261212T000000Z", "20261213T000000Z");
        Assert.Equal(["DTSTART;VALUE=DATE:20261211"], Values(days, "DTSTART"));
        Assert.Equal(["DTEND;VALUE=DATE:20261213"], Values(days, "DTEND"));
        Assert.Equal(["RECURRENCE-ID;VALUE=DATE:20261211"], Values(days, "RECURRENCE-ID"));

        await PutAsync("one", "BEGIN:VEVENT\nUID:one\nDTSTART;TZID=America/New_York:20261110T090000\nDURATION:PT45M\nEND:VEVENT");
        var one = await ExpandAsync("one", "20261101T000000Z", "20261201T000000Z");
        Assert.Contains("DTSTART:20261110T140000Z", one);
        Assert.Contains("DTEND:20261110T144500Z", one);
        Assert.Empty(Values(one, "RECURRENCE-ID"));
        Assert.Empty(Values(await ExpandAsync("one", "20270101T000000Z", "20270201T000000Z"), "DTSTART"));
    }

    [Fact]
    public async Task What_cannot_be_expanded_is_sent_whole()
    {
        await PutAsync("zone", "BEGIN:VEVENT\nUID:zone\nDTSTART;TZID=Custom/Nowhere:20261110T090000\nRRULE:FREQ=DAILY\nEND:VEVENT");
        await PutAsync("fast", "BEGIN:VEVENT\nUID:fast\nDTSTART:19700101T000000Z\nRRULE:FREQ=SECONDLY\nEND:VEVENT");
        await PutAsync("many", "BEGIN:VEVENT\nUID:many\nDTSTART:20260101T000000Z\nRRULE:FREQ=HOURLY\nEND:VEVENT");
        foreach (var name in new[] { "zone", "fast", "many" })
            Assert.Single(Values(await ExpandAsync(name, "20260101T000000Z", "20270101T000000Z"), "RRULE"));
        Assert.Equal(24, Values(await ExpandAsync("many", "20261110T000000Z", "20261111T000000Z"), "DTSTART").Count);
    }

    [Fact]
    public async Task A_large_event_is_not_copied_a_thousand_times()
    {
        await PutAsync("photo", $"BEGIN:VEVENT\nUID:photo\nDTSTART:20260101T080000Z\nRRULE:FREQ=DAILY\nATTACH:{new string('x', 200_000)}\nEND:VEVENT");
        Assert.Equal(31, Values(await ExpandAsync("photo", "20260101T000000Z", "20260201T000000Z"), "DTSTART").Count);
        Assert.Single(Values(await ExpandAsync("photo", "20260101T000000Z", "20290101T000000Z"), "RRULE"));
    }

    [Theory]
    [InlineData("America/Vancouver", "160000")] // no winter time since 2026
    [InlineData("America/Edmonton", "150000")]
    [InlineData("Europe/Paris", "080000")]
    public async Task Zones_follow_the_current_law(string tzid, string utc)
    {
        await PutAsync("law", $"BEGIN:VEVENT\nUID:law\nDTSTART;TZID={tzid}:20270115T090000\nEND:VEVENT");
        Assert.Contains($"DTSTART:20270115T{utc}Z", await ExpandAsync("law", "20270101T000000Z", "20270201T000000Z"));
    }

    [Theory]
    [InlineData("VALUE=DATE:20260101", "99991231", "VALUE=DATE:20270101")]
    [InlineData("TZID=Pacific/Honolulu:20260101T090000", "99991231T235959Z", "20270101T190000Z")]
    [InlineData("TZID=Pacific/Auckland:20260101T090000", "99991231T235959Z", "20261231T200000Z")]
    public async Task A_series_may_end_on_the_last_day_that_exists(string start, string until, string next)
    {
        await PutAsync("never", $"BEGIN:VEVENT\nUID:never\nDTSTART;{start}\nRRULE:FREQ=YEARLY;UNTIL={until}\nEND:VEVENT");
        Assert.Equal([$"DTSTART{(next[0] == 'V' ? ';' : ':')}{next}"],
            Values(await ExpandAsync("never", "20261215T000000Z", "20270115T000000Z"), "DTSTART"));
    }

    [Theory]
    [InlineData("Romance Standard Time")]
    [InlineData("/citadel.org/20210210_1/Europe/Paris")]
    [InlineData("\"Europe/Paris\"")]
    public async Task Names_of_zones_from_other_programs_are_understood(string tzid)
    {
        await PutAsync("tz", $"BEGIN:VEVENT\nUID:tz\nDTSTART;TZID={tzid}:20261110T090000\nEND:VEVENT");
        Assert.Contains("DTSTART:20261110T080000Z", await ExpandAsync("tz", "20261101T000000Z", "20261201T000000Z"));
    }

    [Fact]
    public async Task Limit_recurrence_set_drops_the_changes_outside_the_range()
    {
        await PutAsync("series", Series, Moved);
        static string Limit(string start, string end) => $"<c:limit-recurrence-set start=\"{start}\" end=\"{end}\"/>";
        var outside = await DataAsync("series", Limit("20261115T000000Z", "20261130T000000Z"));
        Assert.Single(outside, l => l == "BEGIN:VEVENT");
        Assert.Single(Values(outside, "RRULE"));
        // Inside by its new date, or by the place it left.
        Assert.Contains("SUMMARY:Moved", await DataAsync("series", Limit("20261110T000000Z", "20261111T000000Z")));
        Assert.Contains("SUMMARY:Moved", await DataAsync("series", Limit("20261109T000000Z", "20261110T000000Z")));
    }

    [Fact]
    public async Task Only_the_requested_parts_are_sent()
    {
        await PutAsync("series", "BEGIN:VTIMEZONE\nTZID:Europe/Paris\nEND:VTIMEZONE", Series);
        var lines = await DataAsync("series", """
            <c:comp name="VCALENDAR"><c:prop name="VERSION"/>
              <c:comp name="VEVENT"><c:prop name="SUMMARY" novalue="yes"/><c:prop name="UID"/></c:comp>
              <c:comp name="VTIMEZONE"/></c:comp>
            """);
        Assert.Equal(["BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VTIMEZONE", "TZID:Europe/Paris", "END:VTIMEZONE",
            "BEGIN:VEVENT", "UID:series", "SUMMARY:", "END:VEVENT", "END:VCALENDAR"], lines);
        var all = await DataAsync("series", "<c:comp name=\"VCALENDAR\"><c:allprop/><c:allcomp/></c:comp>");
        Assert.Contains("BEGIN:VALARM", all);
    }

    [Fact]
    public async Task Other_formats_are_refused()
    {
        await PutAsync("a", "BEGIN:VEVENT\nUID:a\nDTSTART:20261110T090000Z\nEND:VEVENT");
        var r = await _admin.ReportAsync(Cal, "c:calendar-multiget",
            $"<d:prop><c:calendar-data content-type=\"application/calendar+json\"/></d:prop><d:href>{Cal}a.ics</d:href>");
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        Assert.Equal(["supported-calendar-data"], await r.ErrorAsync());
        Assert.NotEmpty(await DataAsync("a", "", "content-type=\"text/calendar\" version=\"2.0\""));
    }

    // ---------------------------------------------------------------- Free/busy

    [Fact]
    public async Task Free_busy_gives_the_merged_busy_times()
    {
        static string Vevent(string uid, string lines) => $"BEGIN:VEVENT\nUID:{uid}\nSUMMARY:Secret\n{lines}\nEND:VEVENT";
        await PutAsync("before", Vevent("before", "DTSTART:20261109T230000Z\nDTEND:20261110T010000Z"));
        await PutAsync("a", Vevent("a", "DTSTART;TZID=Europe/Paris:20261110T090000\nDTEND;TZID=Europe/Paris:20261110T100000"));
        await PutAsync("b", Vevent("b", "DTSTART:20261110T083000Z\nDURATION:PT1H"));
        await PutAsync("daily", Vevent("daily", "DTSTART:20261001T120000Z\nDURATION:PT30M\nRRULE:FREQ=DAILY"));
        await PutAsync("maybe", Vevent("maybe", "DTSTART:20261110T150000Z\nDURATION:PT1H\nSTATUS:TENTATIVE"));
        await PutAsync("free", Vevent("free", "DTSTART:20261110T170000Z\nDURATION:PT1H\nTRANSP:TRANSPARENT"));
        await PutAsync("cancelled", Vevent("cancelled", "DTSTART:20261110T180000Z\nDURATION:PT1H\nSTATUS:CANCELLED"));
        await PutAsync("instant", Vevent("instant", "DTSTART:20261110T190000Z"));

        var r = await _admin.ReportAsync(Cal, "c:free-busy-query", "<c:time-range start=\"20261110T000000Z\" end=\"20261111T000000Z\"/>");
        Assert.Equal(HttpStatusCode.OK, r.StatusCode);
        Assert.Equal("text/calendar", r.Content.Headers.ContentType!.MediaType);
        var text = await r.Content.ReadAsStringAsync();
        Assert.DoesNotContain("Secret", text);
        Assert.Contains("BEGIN:VFREEBUSY\r\n", text);
        Assert.Equal(
        [
            "FREEBUSY;FBTYPE=BUSY:20261110T000000Z/20261110T010000Z",
            "FREEBUSY;FBTYPE=BUSY:20261110T080000Z/20261110T093000Z",
            "FREEBUSY;FBTYPE=BUSY:20261110T120000Z/20261110T123000Z",
            "FREEBUSY;FBTYPE=BUSY-TENTATIVE:20261110T150000Z/20261110T160000Z",
        ], Values(text.Split("\r\n"), "FREEBUSY"));
    }

    [Theory]
    // The zone is unknown: 14 hours of margin on each side.
    [InlineData("DTSTART;TZID=Custom/Nowhere:20261110T140000\nDURATION:PT1H", "20261110T000000Z/20261111T050000Z")]
    // The rule means nothing: anything after the first event.
    [InlineData("DTSTART:20261110T140000Z\nDURATION:PT1H\nRRULE:FREQ=SOMETIMES", "20261110T140000Z/20261112T000000Z")]
    [InlineData("DTSTART:20200101T140000Z\nDURATION:PT1H\nRRULE:FREQ=SECONDLY", "20261109T000000Z/20261112T000000Z")]
    public async Task Hours_that_cannot_be_computed_are_not_announced_as_free(string lines, string expected)
    {
        await PutAsync("odd", $"BEGIN:VEVENT\nUID:odd\n{lines}\nEND:VEVENT");
        var r = await _admin.ReportAsync(Cal, "c:free-busy-query", "<c:time-range start=\"20261109T000000Z\" end=\"20261112T000000Z\"/>");
        Assert.Contains($"FREEBUSY;FBTYPE=BUSY-TENTATIVE:{expected}\r\n", await r.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task Occurrences_moved_by_a_change_to_the_next_ones_too_are_not_hidden()
    {
        // Every Monday until the 16th; from the 9th on, on Tuesdays.
        await PutAsync("range", """
            BEGIN:VEVENT
            UID:range
            DTSTART:20261102T090000Z
            DURATION:PT1H
            RRULE:FREQ=WEEKLY;UNTIL=20261116T090000Z
            END:VEVENT
            """, """
            BEGIN:VEVENT
            UID:range
            RECURRENCE-ID;RANGE=THISANDFUTURE:20261109T090000Z
            DTSTART:20261110T090000Z
            DURATION:PT1H
            END:VEVENT
            """);
        const string tuesday = "<c:time-range start=\"20261117T080000Z\" end=\"20261117T120000Z\"/>";
        var found = await _admin.ReportAsync(Cal, "c:calendar-query",
            $"<d:prop><d:getetag/></d:prop><c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\">{tuesday}</c:comp-filter></c:comp-filter></c:filter>");
        Assert.Contains($"{Cal}range.ics", await found.Content.ReadAsStringAsync());
        var busy = await _admin.ReportAsync(Cal, "c:free-busy-query", tuesday);
        Assert.Contains("FREEBUSY;FBTYPE=BUSY-TENTATIVE:20261117T080000Z/20261117T120000Z\r\n", await busy.Content.ReadAsStringAsync());
    }

    [Theory]
    [InlineData("")]
    [InlineData("<c:time-range start=\"20261110T000000Z\"/>")]
    public async Task Free_busy_needs_a_complete_range(string content) =>
        Assert.Equal(HttpStatusCode.BadRequest, (await _admin.ReportAsync(Cal, "c:free-busy-query", content)).StatusCode);

    // ---------------------------------------------------------------- Export

    [Fact]
    public async Task The_export_describes_each_time_zone_once()
    {
        // This definition is only right until October 2026.
        await PutAsync("a", """
            BEGIN:VTIMEZONE
            TZID:Europe/Paris
            BEGIN:DAYLIGHT
            DTSTART:20260329T020000
            TZOFFSETFROM:+0100
            TZOFFSETTO:+0200
            END:DAYLIGHT
            END:VTIMEZONE
            """, "BEGIN:VEVENT\nUID:a\nDTSTART;TZID=Europe/Paris:20260710T090000\nEND:VEVENT");
        await PutAsync("b", "BEGIN:VEVENT\nUID:b\nDTSTART;TZID=Europe/Paris:20261110T090000\nEND:VEVENT");
        await PutAsync("c", "BEGIN:VTIMEZONE\nTZID:Mine\nX-LIC-LOCATION:Asia/Tokyo\nEND:VTIMEZONE",
            "BEGIN:VEVENT\nUID:c\nDTSTART;TZID=Mine:20261110T090000\nEND:VEVENT");
        await PutAsync("d", "BEGIN:VTIMEZONE\nTZID:Mine\nEND:VTIMEZONE", "BEGIN:VEVENT\nUID:d\nDTSTART;TZID=Mine:20261110T090000\nEND:VEVENT");

        var lines = (await _admin.GetStringAsync(Cal)).Split("\r\n").ToList();
        Assert.Equal(["TZID:Europe/Paris", "TZID:Mine"], Values(lines, "TZID"));
        Assert.True(lines.IndexOf("TZID:Europe/Paris") < lines.IndexOf("UID:a"));
        var paris = lines[lines.IndexOf("TZID:Europe/Paris")..lines.IndexOf("END:VTIMEZONE")];
        Assert.Contains("RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", paris);
        Assert.Contains("RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", paris);
        Assert.Equal(1, lines.Count(l => l == "BEGIN:VCALENDAR"));
        Assert.Equal(4, lines.Count(l => l == "BEGIN:VEVENT"));
    }

    /// <summary>The name of a zone is a text in its definition, and a parameter in the dates.</summary>
    [Theory]
    [InlineData("(UTC+01:00) Amsterdam\\, Berlin", "\"(UTC+01:00) Amsterdam, Berlin\"")]
    [InlineData("\"Office time\"", "\"Office time\"")]
    [InlineData("Office Time", "OFFICE TIME")]
    public async Task The_export_keeps_the_definition_of_an_unknown_zone(string defined, string used)
    {
        await PutAsync("a", $"BEGIN:VTIMEZONE\nTZID:{defined}\nBEGIN:STANDARD\nDTSTART:19700101T000000\nTZOFFSETFROM:+0100\nTZOFFSETTO:+0100\nEND:STANDARD\nEND:VTIMEZONE",
            $"BEGIN:VEVENT\nUID:a\nDTSTART;TZID={used}:20261110T090000\nEND:VEVENT");
        var lines = (await _admin.GetStringAsync(Cal)).Split("\r\n").ToList();
        Assert.Equal([$"TZID:{defined}"], Values(lines, "TZID"));
    }
}
