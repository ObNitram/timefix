using System.Net;
using Microsoft.EntityFrameworkCore;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>calendar-query: every condition of the filter counts (RFC 4791 §7.8 and §9.7).</summary>
public class CalDavFilterTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;
    private const string Cal = "/dav/calendars/admin/default/";

    public CalDavFilterTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    private async Task PutAsync(string name, params string[] components) => Assert.Equal(HttpStatusCode.Created,
        (await _admin.PutEventAsync($"{Cal}{name}.ics", Ics(components))).StatusCode);

    private Task EventAsync(string name, string lines) => PutAsync(name, $"BEGIN:VEVENT\nUID:{name}\n{lines}\nEND:VEVENT");

    /// <summary>Names of the objects that match the content of the comp-filter of a component.</summary>
    private async Task<List<string>> FindAsync(string conditions, string component = "VEVENT", string more = "")
    {
        var r = await QueryAsync($"""
            <c:comp-filter name="VCALENDAR"><c:comp-filter name="{component}">{conditions}</c:comp-filter></c:comp-filter>
            """, more);
        Assert.Equal(207, (int)r.StatusCode);
        return (await r.XmlAsync()).Hrefs().Select(h => h[Cal.Length..^4]).Order().ToList();
    }

    private Task<HttpResponseMessage> QueryAsync(string filter, string more = "") => _admin.ReportAsync(Cal, "c:calendar-query",
        $"<d:prop><d:getetag/></d:prop><c:filter>{filter}</c:filter>{more}");

    private static string Range(string start, string end) => $"<c:time-range start=\"{start}\" end=\"{end}\"/>";

    [Fact]
    public async Task An_event_is_found_where_it_was_moved()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Event("a", "20260110T100000Z", "20260110T110000Z"));
        await _admin.PutEventAsync(Cal + "a.ics", Event("a", "20260610T100000Z", "20260610T110000Z"));
        Assert.Equal([], await FindAsync(Range("20260110T000000Z", "20260111T000000Z")));
        Assert.Equal(["a"], await FindAsync(Range("20260610T000000Z", "20260611T000000Z")));
    }

    [Fact]
    public async Task Text_of_properties()
    {
        await EventAsync("lunch", "DTSTART:20261110T120000Z\nSUMMARY:Déjeuner\\, Équipe Bleue\nLOCATION:Paris");
        await EventAsync("folded", "DTSTART:20261110T120000Z\nSUMMARY:Point d'éq\n uipe");
        await EventAsync("none", "DTSTART:20261110T120000Z");

        static string Text(string name, string text, string attributes = "") =>
            $"<c:prop-filter name=\"{name}\"><c:text-match {attributes}>{text}</c:text-match></c:prop-filter>";
        Assert.Equal(["lunch"], await FindAsync(Text("SUMMARY", "BLEUE")));
        Assert.Equal(["folded", "lunch"], await FindAsync(Text("SUMMARY", "quipe")));
        Assert.Equal(["lunch"], await FindAsync(Text("SUMMARY", "Déjeuner, É")));
        Assert.Equal([], await FindAsync(Text("SUMMARY", "bleue", "collation=\"i;octet\"")));
        Assert.Equal(["lunch"], await FindAsync(Text("summary", "Bleue", "collation=\"i;octet\"")));
        Assert.Equal(["folded"], await FindAsync(Text("SUMMARY", "bleue", "negate-condition=\"yes\"")));
        Assert.Equal([], await FindAsync(Text("SUMMARY", "bleue") + Text("LOCATION", "Lyon")));
        Assert.Equal(["lunch"], await FindAsync(Text("SUMMARY", "bleue") + Text("LOCATION", "paris")));
        Assert.Equal(["folded"], await FindAsync(Text("UID", "folded")));
    }

    [Fact]
    public async Task Presence_of_properties_and_parameters()
    {
        await EventAsync("invited", "DTSTART:20261110T120000Z\nATTENDEE;PARTSTAT=NEEDS-ACTION;CN=\"Bob; Jr\":mailto:bob@example.com");
        await EventAsync("accepted", "DTSTART:20261110T120000Z\nATTENDEE;PARTSTAT=ACCEPTED:mailto:bob@example.com");
        await EventAsync("alone", "DTSTART:20261110T120000Z\nLOCATION:Home");

        Assert.Equal(["accepted", "invited"], await FindAsync("<c:prop-filter name=\"ATTENDEE\"/>"));
        Assert.Equal(["accepted", "invited"], await FindAsync("<c:prop-filter name=\"LOCATION\"><c:is-not-defined/></c:prop-filter>"));
        Assert.Equal(["invited"], await FindAsync("""
            <c:prop-filter name="ATTENDEE"><c:text-match>bob@example.com</c:text-match>
              <c:param-filter name="PARTSTAT"><c:text-match>needs-action</c:text-match></c:param-filter></c:prop-filter>
            """));
        Assert.Equal(["invited"], await FindAsync(
            "<c:prop-filter name=\"ATTENDEE\"><c:param-filter name=\"CN\"><c:text-match>b; j</c:text-match></c:param-filter></c:prop-filter>"));
        Assert.Equal(["accepted"], await FindAsync(
            "<c:prop-filter name=\"ATTENDEE\"><c:param-filter name=\"CN\"><c:is-not-defined/></c:param-filter></c:prop-filter>"));
    }

    [Fact]
    public async Task Types_and_nested_components()
    {
        await EventAsync("ringing", "DTSTART:20261110T120000Z\nBEGIN:VALARM\nACTION:DISPLAY\nTRIGGER:-PT30M\nEND:VALARM");
        await EventAsync("silent", "DTSTART:20261110T120000Z");
        await PutAsync("task", "BEGIN:VTODO\nUID:task\nEND:VTODO");

        Assert.Equal(["ringing"], await FindAsync("<c:comp-filter name=\"VALARM\"/>"));
        Assert.Equal(["silent"], await FindAsync("<c:comp-filter name=\"VALARM\"><c:is-not-defined/></c:comp-filter>"));
        Assert.Equal(["ringing"], await FindAsync(
            $"<c:comp-filter name=\"VALARM\">{Range("20261110T112500Z", "20261110T113500Z")}</c:comp-filter>"));
        Assert.Equal([], await FindAsync(
            $"<c:comp-filter name=\"VALARM\">{Range("20261110T113500Z", "20261110T130000Z")}</c:comp-filter>"));

        Assert.Equal(["task"], await FindAsync("", "VTODO"));
        Assert.Equal(["task"], await FindAsync("<c:is-not-defined/>"));
        Assert.Equal(3, (await (await QueryAsync("<c:comp-filter name=\"VCALENDAR\"/>")).XmlAsync()).Hrefs().Count);
        Assert.Equal(3, (await (await QueryAsync("""
            <c:comp-filter name="VCALENDAR"><c:prop-filter name="PRODID"><c:text-match>test</c:text-match></c:prop-filter></c:comp-filter>
            """)).XmlAsync()).Hrefs().Count);
    }

    [Theory]
    [InlineData("<c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:expired/></c:comp-filter></c:comp-filter>", "supported-filter")]
    [InlineData("<c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\" test=\"anyof\"/></c:comp-filter>", "supported-filter")]
    [InlineData("<c:comp-filter name=\"VEVENT\"/>", "valid-filter")]
    [InlineData("<c:comp-filter/>", "valid-filter")]
    [InlineData("", "valid-filter")]
    [InlineData("<c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:prop-filter name=\"SUMMARY\"><c:text-match collation=\"i;x\">a</c:text-match></c:prop-filter></c:comp-filter></c:comp-filter>", "supported-collation")]
    public async Task What_is_not_understood_is_refused_and_not_ignored(string filter, string error)
    {
        var r = await QueryAsync(filter);
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        Assert.Equal([error], await r.ErrorAsync());
    }

    [Theory]
    [InlineData("<d:prop><d:getetag/></d:prop>")]
    [InlineData("<c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:time-range/></c:comp-filter></c:comp-filter></c:filter>")]
    [InlineData("<c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:time-range start=\"yesterday\"/></c:comp-filter></c:comp-filter></c:filter>")]
    [InlineData("<c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:time-range start=\"20270101T000000Z\" end=\"20260101T000000Z\"/></c:comp-filter></c:comp-filter></c:filter>")]
    public async Task Malformed_queries_are_bad_requests(string content) =>
        Assert.Equal(HttpStatusCode.BadRequest, (await _admin.ReportAsync(Cal, "c:calendar-query", content)).StatusCode);

    [Fact]
    public async Task Time_ranges_look_at_each_occurrence()
    {
        await EventAsync("weekly", "DTSTART;TZID=Europe/Paris:20260105T090000\nDTEND;TZID=Europe/Paris:20260105T100000\n" +
                                   "RRULE:FREQ=WEEKLY\nEXDATE;TZID=Europe/Paris:20261116T090000");
        await EventAsync("extra", "DTSTART:20260105T090000Z\nDURATION:PT1H\nRRULE:FREQ=DAILY;UNTIL=20260107T090000Z\nRDATE:20261118T090000Z");
        await EventAsync("counted", "DTSTART:20260105T090000Z\nDURATION:PT1H\nRRULE:FREQ=MONTHLY;COUNT=3");

        // Monday 9 November, 9:00 in Paris is 8:00 UTC.
        Assert.Equal(["weekly"], await FindAsync(Range("20261109T080000Z", "20261109T081500Z")));
        Assert.Equal([], await FindAsync(Range("20261109T090000Z", "20261109T120000Z")));
        // In summer it is 7:00 UTC.
        Assert.Equal(["weekly"], await FindAsync(Range("20260706T070000Z", "20260706T071500Z")));
        Assert.Equal([], await FindAsync(Range("20261116T000000Z", "20261117T000000Z")));
        Assert.Equal(["extra"], await FindAsync(Range("20261118T000000Z", "20261119T000000Z")));
        Assert.Equal(["counted"], await FindAsync(Range("20260305T000000Z", "20260306T000000Z")));
        Assert.Equal([], await FindAsync(Range("20260405T000000Z", "20260406T000000Z")));
        // Nothing is left of an event whose only occurrence was deleted.
        await EventAsync("emptied", "DTSTART:20250110T090000Z\nRRULE:FREQ=DAILY;COUNT=1\nEXDATE:20250110T090000Z");
        Assert.Equal([], await FindAsync(Range("20250101T000000Z", "20250201T000000Z")));
        // A range may be open on one side.
        Assert.Equal(["weekly"], await FindAsync("<c:time-range start=\"20270101T000000Z\"/>"));
        Assert.Equal([], await FindAsync("<c:time-range end=\"20260101T000000Z\"/>"));
    }

    [Fact]
    public async Task Moved_occurrences_are_found_where_they_are()
    {
        await PutAsync("moved",
            "BEGIN:VEVENT\nUID:moved\nDTSTART;TZID=Europe/Paris:20261102T090000\nDURATION:PT1H\nRRULE:FREQ=WEEKLY;COUNT=4\nEND:VEVENT",
            // Written in UTC by another program: 9:00 in Paris on the 9th.
            "BEGIN:VEVENT\nUID:moved\nRECURRENCE-ID:20261109T080000Z\nDTSTART:20261112T150000Z\nDURATION:PT1H\nEND:VEVENT");
        Assert.Equal([], await FindAsync(Range("20261109T000000Z", "20261110T000000Z")));
        Assert.Equal(["moved"], await FindAsync(Range("20261112T150000Z", "20261112T160000Z")));
        Assert.Equal(["moved"], await FindAsync(Range("20261116T080000Z", "20261116T090000Z")));
    }

    [Fact]
    public async Task All_day_events_use_the_zone_of_the_query_or_of_the_calendar()
    {
        await EventAsync("day", "DTSTART;VALUE=DATE:20261111");
        var early = Range("20261110T120000Z", "20261110T130000Z"); // the 11th in Auckland only
        var evening = Range("20261110T233000Z", "20261110T234500Z"); // the 11th in Paris, not in London

        // Without a zone nothing is hidden.
        Assert.Equal(["day"], await FindAsync(early));
        Assert.Equal([], await FindAsync(Range("20261109T000000Z", "20261109T120000Z")));

        Assert.Equal([], await FindAsync(early, more: "<c:timezone-id>Europe/Paris</c:timezone-id>"));
        Assert.Equal(["day"], await FindAsync(early, more: "<c:timezone-id>Pacific/Auckland</c:timezone-id>"));
        var vtimezone = Ics("BEGIN:VTIMEZONE\nTZID:Europe/London\nEND:VTIMEZONE");
        Assert.Equal([], await FindAsync(evening, more: $"<c:timezone>{vtimezone}</c:timezone>"));

        await _admin.SendAsync("PROPPATCH", Cal, $"""
            <d:propertyupdate xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop>
            <c:calendar-timezone>{vtimezone.Replace("London", "Paris")}</c:calendar-timezone></d:prop></d:set></d:propertyupdate>
            """);
        Assert.Equal(["day"], await FindAsync(evening));
        Assert.Equal([], await FindAsync(early));
    }

    [Theory]
    [InlineData("DTSTART:20261110T090000Z\nDURATION:PT1H", "20261110T093000Z", "20261110T094500Z", true)]
    [InlineData("DTSTART:20261110T090000Z\nDUE:20261112T090000Z", "20261111T000000Z", "20261111T010000Z", true)]
    [InlineData("DTSTART:20261110T090000Z\nDUE:20261112T090000Z", "20261112T100000Z", "20261113T000000Z", false)]
    [InlineData("DUE:20261112T090000Z", "20261112T080000Z", "20261112T100000Z", true)]
    [InlineData("DUE:20261112T090000Z", "20261113T000000Z", "20261114T000000Z", false)]
    [InlineData("COMPLETED:20261112T090000Z\nCREATED:20261101T090000Z", "20261105T000000Z", "20261106T000000Z", true)]
    [InlineData("COMPLETED:20261112T090000Z\nCREATED:20261101T090000Z", "20261113T000000Z", "20261114T000000Z", false)]
    [InlineData("CREATED:20261112T090000Z", "20261113T000000Z", "20261114T000000Z", true)]
    [InlineData("CREATED:20261112T090000Z", "20261110T000000Z", "20261111T000000Z", false)]
    [InlineData("SUMMARY:No date", "20261110T000000Z", "20261111T000000Z", true)]
    [InlineData("DTSTART:20261101T090000Z\nDUE:20261101T100000Z\nRRULE:FREQ=DAILY", "20261110T093000Z", "20261110T094000Z", true)]
    [InlineData("DTSTART:20261101T090000Z\nDUE:20261101T100000Z\nRRULE:FREQ=DAILY", "20261110T110000Z", "20261110T120000Z", false)]
    public async Task Tasks_follow_the_table_of_the_rfc(string lines, string from, string to, bool found)
    {
        await PutAsync("task", $"BEGIN:VTODO\nUID:task\n{lines}\nEND:VTODO");
        Assert.Equal(found ? ["task"] : [], await FindAsync(Range(from, to), "VTODO"));
    }

    [Theory]
    [InlineData("BEGIN:VEVENT\nUID:x\nDTSTART:20261110T090000Z\nEND:VEVENT", "20261110T090000Z", true)]
    [InlineData("BEGIN:VEVENT\nUID:x\nDTSTART:20261110T080000Z\nDTEND:20261110T090000Z\nEND:VEVENT", "20261110T090000Z", false)]
    [InlineData("BEGIN:VEVENT\nUID:x\nDTSTART;VALUE=DATE:20261109\nDTEND;VALUE=DATE:20261109\nEND:VEVENT", "20261109T200000Z", true)]
    public async Task The_end_of_an_event_is_not_part_of_it(string component, string from, bool found)
    {
        await PutAsync("x", component);
        Assert.Equal(found ? ["x"] : [], await FindAsync(Range(from, "20261110T100000Z")));
    }

    [Fact]
    public async Task Rules_that_cannot_be_computed_hide_nothing_and_cost_little()
    {
        await EventAsync("seconds", "DTSTART:19700101T000000Z\nRRULE:FREQ=SECONDLY");
        await EventAsync("never", "DTSTART:20260130T000000Z\nRRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30");
        await EventAsync("wrong", "DTSTART:20260130T000000Z\nRRULE:FREQ=SOMETIMES");
        await EventAsync("heavy", "DTSTART:20260130T000000Z\nRRULE:FREQ=YEARLY;BYSETPOS=-1;BYHOUR=" +
                                  string.Join(',', Enumerable.Range(0, 24)) + ";BYMINUTE=" + string.Join(',', Enumerable.Range(0, 60)));
        var watch = System.Diagnostics.Stopwatch.StartNew();
        Assert.Equal(["heavy", "never", "seconds", "wrong"], await FindAsync(Range("20261101T000000Z", "20261201T000000Z")));
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10), $"Took {watch.Elapsed}");
    }

    [Fact]
    public async Task One_unreadable_row_does_not_break_a_report()
    {
        await EventAsync("good", "DTSTART:20261110T120000Z\nSUMMARY:Good");
        await EventAsync("broken", "DTSTART:20261110T120000Z\nSUMMARY:Broken");
        await _factory.WithDbAsync(db => db.CalendarObjects.Where(o => o.Name == "broken.ics")
            .ExecuteUpdateAsync(s => s.SetProperty(o => o.Data, "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n")));
        Assert.Equal(["good"], await FindAsync("<c:prop-filter name=\"SUMMARY\"/>"));
        Assert.Equal(["good"], await FindAsync(Range("20261101T000000Z", "20261201T000000Z")));
        var expanded = await _admin.ReportAsync(Cal, "c:calendar-query", """
            <d:prop><c:calendar-data><c:expand start="20261101T000000Z" end="20261201T000000Z"/></c:calendar-data></d:prop>
            <c:filter><c:comp-filter name="VCALENDAR"/></c:filter>
            """);
        Assert.Equal(2, (await expanded.XmlAsync()).Hrefs().Count);
        Assert.Contains("SUMMARY:Good", await _admin.GetStringAsync(Cal));
    }
}
