using System.Net;
using System.Net.Http.Headers;
using System.Text;
using Microsoft.EntityFrameworkCore;
using TimeFix.Server.Data;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>PUT, DELETE, COPY, MOVE and MKCALENDAR: what is stored, and what happens to concurrent writers.</summary>
public class CalDavWriteTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;
    private const string Home = "/dav/calendars/admin/";
    private const string Cal = Home + "default/";

    public CalDavWriteTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    private static Dictionary<string, string> Header(string name, string value) => new() { [name] = value };

    private static string Simple(string uid, string summary = "Event") =>
        Event(uid, "20261110T090000Z", "20261110T100000Z", summary);

    private async Task<string> CtagAsync(string calendar = Cal) =>
        (await _admin.PropfindAsync(calendar, "<cs:getctag/>")).Prop(calendar, CS + "getctag")!.Value;

    private async Task<HttpResponseMessage> PutBytesAsync(string path, byte[] body, string contentType)
    {
        var request = new HttpRequestMessage(HttpMethod.Put, path) { Content = new ByteArrayContent(body) };
        request.Content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType);
        return await _admin.SendAsync(request);
    }

    // ---------------------------------------------------------------- Concurrency

    [Fact]
    public async Task Only_one_of_several_simultaneous_changes_wins()
    {
        for (var round = 0; round < 3; round++)
        {
            var path = $"{Cal}race{round}.ics";
            var etag = (await _admin.PutEventAsync(path, Simple($"race{round}"))).Headers.ETag!.Tag;
            var results = await Task.WhenAll(Enumerable.Range(0, 8).Select(i =>
                _admin.PutEventAsync(path, Simple($"race{round}", $"Version {i}"), Header("If-Match", etag))));
            Assert.Single(results, r => r.StatusCode == HttpStatusCode.NoContent);
            Assert.Equal(7, results.Count(r => r.StatusCode == HttpStatusCode.PreconditionFailed));
            var winner = results.Single(r => r.StatusCode == HttpStatusCode.NoContent).Headers.ETag!.Tag;
            Assert.Equal(winner, (await _admin.GetAsync(path)).Headers.ETag!.Tag);
        }
    }

    [Fact]
    public async Task A_change_and_a_deletion_of_the_same_version_do_not_both_succeed()
    {
        for (var round = 0; round < 5; round++)
        {
            var path = $"{Cal}both{round}.ics";
            var etag = (await _admin.PutEventAsync(path, Simple($"both{round}"))).Headers.ETag!.Tag;
            var results = await Task.WhenAll(
                _admin.PutEventAsync(path, Simple($"both{round}", "Changed"), Header("If-Match", etag)),
                _admin.SendAsync("DELETE", path, headers: Header("If-Match", etag)));
            Assert.Single(results, r => r.StatusCode == HttpStatusCode.NoContent);
        }
    }

    [Fact]
    public async Task Simultaneous_creations_and_deletions_get_normal_answers()
    {
        var created = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => _admin.SendAsync("MKCALENDAR", Home + "twice/")));
        Assert.Single(created, r => r.StatusCode == HttpStatusCode.Created);
        var refused = created.Where(r => r.StatusCode == HttpStatusCode.MethodNotAllowed).ToList();
        Assert.Equal(7, refused.Count);
        Assert.All(refused, r => Assert.Contains("PROPFIND", r.Content.Headers.Allow));

        await _admin.PutEventAsync(Home + "twice/a.ics", Simple("a"));
        var deleted = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => _admin.SendAsync("DELETE", Home + "twice/a.ics")));
        Assert.Single(deleted, r => r.StatusCode == HttpStatusCode.NoContent);
        Assert.Equal(7, deleted.Count(r => r.StatusCode == HttpStatusCode.NotFound));

        var gone = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => _admin.SendAsync("DELETE", Home + "twice/")));
        Assert.Single(gone, r => r.StatusCode == HttpStatusCode.NoContent);
        Assert.Equal(7, gone.Count(r => r.StatusCode == HttpStatusCode.NotFound));
    }

    [Fact]
    public async Task A_refused_change_leaves_the_ctag_alone()
    {
        var etag = (await _admin.PutEventAsync(Cal + "a.ics", Simple("a"))).Headers.ETag!.Tag;
        var before = await CtagAsync();
        Assert.Equal(HttpStatusCode.PreconditionFailed,
            (await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "New"), Header("If-Match", "\"old\""))).StatusCode);
        Assert.Equal(HttpStatusCode.PreconditionFailed,
            (await _admin.SendAsync("DELETE", Cal + "a.ics", headers: Header("If-Match", "\"old\""))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _admin.PutEventAsync(Cal + "b.ics", Simple("a"))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await _admin.SendAsync("DELETE", Cal + "none.ics")).StatusCode);
        Assert.Equal(before, await CtagAsync());

        // Several known versions can be given at once.
        Assert.Equal(HttpStatusCode.NoContent,
            (await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "New"), Header("If-Match", $"\"old\", {etag}"))).StatusCode);
        Assert.NotEqual(before, await CtagAsync());
    }

    [Fact]
    public async Task A_calendar_can_be_deleted_only_if_unchanged()
    {
        var etag = (await _admin.PropfindAsync(Cal, "<d:getetag/>")).Prop(Cal, D + "getetag")!.Value;
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        Assert.Equal(HttpStatusCode.PreconditionFailed,
            (await _admin.SendAsync("DELETE", Cal, headers: Header("If-Match", etag))).StatusCode);
        etag = (await _admin.PropfindAsync(Cal, "<d:getetag/>")).Prop(Cal, D + "getetag")!.Value;
        Assert.Equal(HttpStatusCode.NoContent,
            (await _admin.SendAsync("DELETE", Cal, headers: Header("If-Match", etag))).StatusCode);
    }

    // ---------------------------------------------------------------- Content

    [Fact]
    public async Task Characters_that_xml_cannot_hold_are_removed()
    {
        var put = await _admin.PutEventAsync(Cal + "ctrl.ics", Simple("ctrl", "Réunion\u000B 🎉\u0001\uFFFE fin"));
        Assert.Equal(HttpStatusCode.Created, put.StatusCode);
        // The stored event is not what the client sent: it must read it again.
        Assert.Null(put.Headers.ETag);

        var get = await _admin.GetAsync(Cal + "ctrl.ics");
        Assert.Contains("SUMMARY:Réunion 🎉 fin\r\n", await get.Content.ReadAsStringAsync());
        var report = await QueryAllAsync();
        Assert.Contains("SUMMARY:Réunion 🎉 fin", report.Prop(Cal + "ctrl.ics", C + "calendar-data")!.Value);
        Assert.Equal(get.Headers.ETag!.Tag, report.Prop(Cal + "ctrl.ics", D + "getetag")!.Value);
    }

    [Fact]
    public async Task An_old_row_with_control_characters_does_not_break_the_calendar()
    {
        await _admin.PutEventAsync(Cal + "good.ics", Simple("good"));
        await _admin.PutEventAsync(Cal + "old.ics", Simple("old", "Old"));
        await _factory.WithDbAsync(async db =>
        {
            var row = await db.CalendarObjects.SingleAsync(o => o.Name == "old.ics");
            row.Data = row.Data.Replace("SUMMARY:Old", "SUMMARY:O\u000Bl\u0002d");
            return await db.SaveChangesAsync();
        });
        var report = await QueryAllAsync();
        Assert.Equal(2, report.Hrefs().Count);
        Assert.Contains("SUMMARY:Old", report.Prop(Cal + "old.ics", C + "calendar-data")!.Value);
        Assert.Contains("SUMMARY:Old", await (await _admin.GetAsync(Cal + "old.ics")).Content.ReadAsStringAsync());
        Assert.Contains("SUMMARY:Old", await (await _admin.GetAsync(Cal)).Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task Text_about_encodings_is_sent_as_it_is()
    {
        await _admin.PutEventAsync(Cal + "xml.ics", Simple("xml", "encoding=\"utf-16\""));
        var r = await _admin.ReportAsync(Cal, "c:calendar-multiget",
            $"<d:prop><c:calendar-data/></d:prop><d:href>{Cal}xml.ics</d:href>");
        var body = await r.Content.ReadAsByteArrayAsync();
        Assert.NotEqual(0xEF, body[0]);
        Assert.StartsWith("<?xml version=\"1.0\" encoding=\"utf-8\"?>", Encoding.UTF8.GetString(body));
        Assert.Contains("SUMMARY:encoding=\"utf-16\"",
            (await r.XmlAsync()).Prop(Cal + "xml.ics", C + "calendar-data")!.Value);
    }

    [Theory]
    [InlineData("iso-8859-1", "Été à Nîmes")]
    [InlineData("windows-1252", "Prix : 5 € – été")]
    [InlineData("utf-16", "Été 🎉")]
    public async Task Other_charsets_are_converted(string charset, string summary)
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        var put = await PutBytesAsync(Cal + "cs.ics", Encoding.GetEncoding(charset).GetBytes(Simple("cs", summary)),
            $"text/calendar; charset={charset}");
        Assert.Equal(HttpStatusCode.Created, put.StatusCode);
        Assert.Null(put.Headers.ETag);
        Assert.Contains($"SUMMARY:{summary}\r\n", await (await _admin.GetAsync(Cal + "cs.ics")).Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task Text_that_cannot_be_read_is_refused()
    {
        var latin1 = Encoding.Latin1.GetBytes(Simple("bad", "Été"));
        foreach (var type in new[] { "text/calendar; charset=utf-8", "text/calendar" })
        {
            var r = await PutBytesAsync(Cal + "bad.ics", latin1, type);
            Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
            Assert.Equal(["valid-calendar-data"], await r.ErrorAsync());
        }
        Assert.Equal(HttpStatusCode.UnsupportedMediaType,
            (await PutBytesAsync(Cal + "bad.ics", latin1, "text/calendar; charset=klingon")).StatusCode);
        Assert.Equal(HttpStatusCode.UnsupportedMediaType,
            (await PutBytesAsync(Cal + "bad.ics", "{}"u8.ToArray(), "application/json")).StatusCode);
    }

    [Fact]
    public async Task A_byte_order_mark_is_accepted_and_removed()
    {
        var put = await PutBytesAsync(Cal + "bom.ics",
            [0xEF, 0xBB, 0xBF, .. Encoding.UTF8.GetBytes(Simple("bom"))], "text/calendar; charset=utf-8");
        Assert.Equal(HttpStatusCode.Created, put.StatusCode);
        Assert.Null(put.Headers.ETag);
        Assert.Equal((byte)'B', (await _admin.GetByteArrayAsync(Cal + "bom.ics"))[0]);
    }

    [Theory]
    [InlineData("DTSTART:20260105T090000Z\r\nDTEND:20260105T100000Z\r\nRRULE:FREQ=WEEKLY;UNTIL=99991231T235959Z")]
    [InlineData("DTSTART:20260105T090000Z\r\nDTEND:99991231T235959Z")]
    [InlineData("DTSTART;VALUE=DATE:99991231")]
    [InlineData("DTSTART:00010101T000000Z\r\nDTEND:00010101T010000Z")]
    [InlineData("DTSTART:20260105T090000Z\r\nDURATION:P99999999D")]
    [InlineData("DTSTART:20260105T090000Z\r\nDURATION:PT99999999999999999999S")]
    public async Task Extreme_dates_are_stored_and_found(string dates)
    {
        await _admin.PutEventAsync(Cal + "normal.ics", Simple("normal"));
        var ics = Ics($"BEGIN:VEVENT\nUID:extreme\n{dates}\nSUMMARY:Extreme\nEND:VEVENT");
        Assert.Equal(HttpStatusCode.Created, (await _admin.PutEventAsync(Cal + "extreme.ics", ics)).StatusCode);
        Assert.Equal(2, (await QueryAllAsync()).Hrefs().Count);

        // Every way to read the calendar still works.
        var expanded = await _admin.ReportAsync(Cal, "c:calendar-query", """
            <d:prop><c:calendar-data><c:expand start="20261101T000000Z" end="20261201T000000Z"/></c:calendar-data></d:prop>
            <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
              <c:time-range start="20261101T000000Z" end="20261201T000000Z"/></c:comp-filter></c:comp-filter></c:filter>
            """);
        Assert.Contains(Cal + "normal.ics", (await expanded.XmlAsync()).Hrefs());
        Assert.Equal(HttpStatusCode.OK, (await _admin.ReportAsync(Cal, "c:free-busy-query",
            """<c:time-range start="20261101T000000Z" end="20261201T000000Z"/>""")).StatusCode);
        Assert.Contains("SUMMARY:Extreme", await _admin.GetStringAsync(Cal));
    }

    [Fact]
    public async Task Objects_that_break_the_rules_of_caldav_are_refused()
    {
        async Task Refused(string error, string ics, string name = "x.ics")
        {
            var r = await _admin.PutEventAsync(Cal + name, ics);
            Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
            Assert.Equal([error], await r.ErrorAsync());
        }
        await Refused("valid-calendar-object-resource", Simple("m").Replace("VERSION:2.0\r\n", "VERSION:2.0\r\nMETHOD:REQUEST\r\n"));
        await Refused("valid-calendar-data", Ics("BEGIN:VEVENT\nUID:nostart\nSUMMARY:No start\nEND:VEVENT"));
        await Refused("valid-calendar-data", Simple(new string('u', 513)));
        Assert.Equal(HttpStatusCode.Created, (await _admin.PutEventAsync(Cal + "long.ics", Simple(new string('u', 512)))).StatusCode);
        Assert.Equal(HttpStatusCode.Created,
            (await _admin.PutEventAsync(Cal + "todo.ics", Ics("BEGIN:VTODO\nUID:t\nSUMMARY:No date\nEND:VTODO"))).StatusCode);
    }

    [Fact]
    public async Task An_object_keeps_its_uid()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("first"));
        var r = await _admin.PutEventAsync(Cal + "a.ics", Simple("second"));
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        var error = (await r.XmlAsync()).Root!.Element(C + "no-uid-conflict");
        Assert.Equal(Cal + "a.ics", error!.Element(D + "href")!.Value);
        Assert.Contains("UID:first", await _admin.GetStringAsync(Cal + "a.ics"));

        // The same UID may be written with or without escapes.
        await _admin.PutEventAsync(Cal + "b.ics", Simple("a,b;c"));
        Assert.Equal(HttpStatusCode.NoContent, (await _admin.PutEventAsync(Cal + "b.ics", Simple(@"a\,b\;c"))).StatusCode);
    }

    [Fact]
    public async Task A_uid_stored_with_escapes_by_an_older_version_is_recognised()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple(@"a\,b"));
        await _factory.WithDbAsync(db =>
            db.CalendarObjects.ExecuteUpdateAsync(s => s.SetProperty(o => o.Uid, @"a\,b")));
        Assert.Equal(HttpStatusCode.NoContent, (await _admin.PutEventAsync(Cal + "a.ics", Simple(@"a\,b", "New"))).StatusCode);
    }

    [Fact]
    public async Task The_size_limit_can_be_raised()
    {
        // The in-memory server has no limit of its own, unlike the real one.
        using var factory = new TimeFixFactory { Settings = { ["CalDav:MaxResourceSize"] = "15000000" } };
        factory.UseKestrel(0);
        factory.StartServer();
        var admin = factory.AdminClient();
        var large = await admin.PutEventAsync(Cal + "large.ics", Simple("large", new string('x', 12_000_000)));
        Assert.Equal(HttpStatusCode.Created, large.StatusCode);
        var tooLarge = await admin.PutEventAsync(Cal + "more.ics", Simple("more", new string('x', 15_000_000)));
        Assert.Equal(HttpStatusCode.Forbidden, tooLarge.StatusCode);
        Assert.Equal(["max-resource-size"], await tooLarge.ErrorAsync());
    }

    [Fact]
    public async Task Too_large_objects_are_refused()
    {
        var r = await _admin.PutEventAsync(Cal + "big.ics", Simple("big", new string('x', 1_000_001)));
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        Assert.Equal(["max-resource-size"], await r.ErrorAsync());
    }

    // ---------------------------------------------------------------- Names

    [Fact]
    public async Task Names_that_have_no_single_address_are_refused()
    {
        Assert.Equal(HttpStatusCode.Forbidden, (await _admin.PutEventAsync(Cal + "a%2Fb.ics", Simple("slash"))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _admin.PutEventAsync(Cal + "a%252fb.ics", Simple("slash"))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await _admin.PutEventAsync(Cal + new string('n', 256) + ".ics", Simple("long"))).StatusCode);

        // Any other name is found again under the address it was given.
        const string name = "%C3%A9t%C3%A9%20%231%3F.ics";
        Assert.Equal(HttpStatusCode.Created, (await _admin.PutEventAsync(Cal + name, Simple("name"))).StatusCode);
        var doc = await (await _admin.ReportAsync(Cal, "c:calendar-multiget",
            $"<d:prop><d:getetag/></d:prop><d:href>{Cal}{name}</d:href>")).XmlAsync();
        Assert.NotNull(doc.Prop(Cal + name, D + "getetag"));
    }

    [Fact]
    public async Task Hrefs_with_an_encoded_slash_or_nul_are_only_not_found()
    {
        var r = await _admin.ReportAsync(Cal, "c:calendar-multiget",
            $"<d:prop><d:getetag/></d:prop><d:href>{Cal}a%2Fb.ics</d:href><d:href>{Cal}a%00.ics</d:href>");
        Assert.Equal(207, (int)r.StatusCode);
        var statuses = (await r.XmlAsync()).Descendants(D + "status").Select(s => s.Value).ToList();
        Assert.Equal(2, statuses.Count);
        Assert.All(statuses, s => Assert.Contains("404", s));
    }

    [Fact]
    public async Task Put_is_only_for_objects_of_an_existing_calendar()
    {
        Assert.Equal(HttpStatusCode.Conflict, (await _admin.PutEventAsync(Home + "none/a.ics", Simple("a"))).StatusCode);
        var r = await _admin.PutEventAsync(Cal, Simple("a"));
        Assert.Equal(HttpStatusCode.MethodNotAllowed, r.StatusCode);
        Assert.NotEmpty(r.Content.Headers.Allow);
    }

    // ---------------------------------------------------------------- COPY and MOVE

    [Fact]
    public async Task An_event_moves_to_another_calendar()
    {
        await _admin.SendAsync("MKCALENDAR", Home + "work/");
        var etag = (await _admin.PutEventAsync(Cal + "a.ics", Simple("a"))).Headers.ETag!.Tag;
        var (from, to) = (await CtagAsync(), await CtagAsync(Home + "work/"));

        var move = await _admin.SendAsync("MOVE", Cal + "a.ics",
            headers: Header("Destination", $"http://localhost{Home}work/b.ics"));
        Assert.Equal(HttpStatusCode.Created, move.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await _admin.GetAsync(Cal + "a.ics")).StatusCode);
        Assert.Equal(etag, (await _admin.GetAsync(Home + "work/b.ics")).Headers.ETag!.Tag);
        Assert.NotEqual(from, await CtagAsync());
        Assert.NotEqual(to, await CtagAsync(Home + "work/"));
    }

    [Fact]
    public async Task An_event_can_be_renamed_and_copied()
    {
        await _admin.SendAsync("MKCALENDAR", Home + "work/");
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        Assert.Equal(HttpStatusCode.Created,
            (await _admin.SendAsync("MOVE", Cal + "a.ics", headers: Header("Destination", Cal + "b.ics"))).StatusCode);
        Assert.Equal([Cal + "b.ics"], (await QueryAllAsync()).Hrefs());

        var headers = Header("Destination", Home + "work/b.ics");
        Assert.Equal(HttpStatusCode.Created, (await _admin.SendAsync("COPY", Cal + "b.ics", headers: headers)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await _admin.GetAsync(Cal + "b.ics")).StatusCode);
        // The second copy replaces the first one, unless the client refuses.
        Assert.Equal(HttpStatusCode.NoContent, (await _admin.SendAsync("COPY", Cal + "b.ics", headers: headers)).StatusCode);
        headers["Overwrite"] = "F";
        Assert.Equal(HttpStatusCode.PreconditionFailed, (await _admin.SendAsync("COPY", Cal + "b.ics", headers: headers)).StatusCode);

        // In one calendar, a copy would have the UID of the original.
        var same = await _admin.SendAsync("COPY", Cal + "b.ics", headers: Header("Destination", Cal + "c.ics"));
        Assert.Equal(HttpStatusCode.Forbidden, same.StatusCode);
        Assert.Equal(["no-uid-conflict"], await same.ErrorAsync());
    }

    [Theory]
    [InlineData("/dav/calendars/admin/none/a.ics", 409)]
    [InlineData("/dav/calendars/bob/default/a.ics", 403)]
    [InlineData("/dav/calendars/admin/default/a.ics", 403)]
    [InlineData("/dav/calendars/admin/default/x%2Fy.ics", 403)]
    [InlineData("/dav/calendars/admin/default/", 403)]
    [InlineData("/elsewhere/a.ics", 502)]
    [InlineData("", 400)]
    public async Task Bad_destinations_are_refused(string destination, int status)
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        var before = await CtagAsync();
        var r = await _admin.SendAsync("MOVE", Cal + "a.ics", headers: Header("Destination", destination));
        Assert.Equal(status, (int)r.StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await _admin.GetAsync(Cal + "a.ics")).StatusCode);
        Assert.Equal(before, await CtagAsync());
    }

    [Fact]
    public async Task Moves_in_opposite_directions_do_not_block_each_other()
    {
        await _admin.SendAsync("MKCALENDAR", Home + "work/");
        for (var i = 0; i < 6; i++)
        {
            await _admin.PutEventAsync($"{Cal}a{i}.ics", Simple($"a{i}"));
            await _admin.PutEventAsync($"{Home}work/b{i}.ics", Simple($"b{i}"));
        }
        var results = await Task.WhenAll(Enumerable.Range(0, 6).SelectMany(i => new[]
        {
            _admin.SendAsync("MOVE", $"{Cal}a{i}.ics", headers: Header("Destination", $"{Home}work/a{i}.ics")),
            _admin.SendAsync("MOVE", $"{Home}work/b{i}.ics", headers: Header("Destination", $"{Cal}b{i}.ics")),
        }));
        Assert.All(results, r => Assert.Equal(HttpStatusCode.Created, r.StatusCode));
        await AssertCountersAsync();
    }

    // ---------------------------------------------------------------- Quotas

    [Fact]
    public async Task Quotas_stop_new_content_but_not_changes_and_deletions()
    {
        using var factory = new TimeFixFactory
        {
            Settings =
            {
                ["CalDav:MaxCalendarsPerUser"] = "2", ["CalDav:MaxObjectsPerCalendar"] = "2",
                ["CalDav:MaxBytesPerUser"] = "2000",
            },
        };
        var client = factory.AdminClient();
        async Task OverQuota(Task<HttpResponseMessage> request)
        {
            var r = await request;
            Assert.Equal(507, (int)r.StatusCode);
            Assert.Equal(["quota-not-exceeded"], await r.ErrorAsync());
        }

        Assert.Equal(HttpStatusCode.Created, (await client.SendAsync("MKCALENDAR", Home + "two/")).StatusCode);
        await OverQuota(client.SendAsync("MKCALENDAR", Home + "three/"));
        Assert.Equal(HttpStatusCode.MethodNotAllowed, (await client.SendAsync("MKCALENDAR", Home + "two/")).StatusCode);

        await client.PutEventAsync(Cal + "a.ics", Simple("a"));
        await client.PutEventAsync(Cal + "b.ics", Simple("b"));
        await OverQuota(client.PutEventAsync(Cal + "c.ics", Simple("c")));
        Assert.Equal(HttpStatusCode.NoContent, (await client.PutEventAsync(Cal + "a.ics", Simple("a", "Changed"))).StatusCode);

        await OverQuota(client.PutEventAsync(Cal + "a.ics", Simple("a", new string('x', 1900))));
        await client.PutEventAsync(Cal + "a.ics", Simple("a", new string('x', 1400)));
        await OverQuota(client.SendAsync("COPY", Cal + "a.ics", headers: Header("Destination", Home + "two/a.ics")));
        Assert.Equal(HttpStatusCode.Created,
            (await client.SendAsync("MOVE", Cal + "a.ics", headers: Header("Destination", Home + "two/a.ics"))).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await client.PutEventAsync(Home + "two/a.ics", Simple("a"))).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await client.SendAsync("DELETE", Home + "two/a.ics")).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await client.PutEventAsync(Cal + "c.ics", Simple("c"))).StatusCode);
    }

    [Fact]
    public async Task The_space_left_is_not_used_twice_by_simultaneous_writes_to_several_calendars()
    {
        using var factory = new TimeFixFactory { Settings = { ["CalDav:MaxBytesPerUser"] = "2000" } };
        var client = factory.AdminClient();
        const int calendars = 6;
        for (var i = 0; i < calendars; i++) await client.SendAsync("MKCALENDAR", $"{Home}c{i}/");
        for (var round = 0; round < 8; round++)
        {
            // There is room for one of them.
            var results = await Task.WhenAll(Enumerable.Range(0, calendars).Select(i =>
                client.PutEventAsync($"{Home}c{i}/big.ics", Simple("big", new string('x', 1000)))));
            Assert.Equal([201, .. Enumerable.Repeat(507, calendars - 1)], results.Select(r => (int)r.StatusCode).Order());
            for (var i = 0; i < calendars; i++) await client.SendAsync("DELETE", $"{Home}c{i}/big.ics");
        }
    }

    [Fact]
    public async Task Counters_follow_every_change()
    {
        await _admin.SendAsync("MKCALENDAR", Home + "work/");
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "é"));
        await _admin.PutEventAsync(Cal + "b.ics", Simple("b"));
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "Longer than before"));
        await _admin.SendAsync("COPY", Cal + "a.ics", headers: Header("Destination", Home + "work/a.ics"));
        await _admin.PutEventAsync(Home + "work/a.ics", Simple("a", "Other"));
        await _admin.SendAsync("MOVE", Cal + "a.ics", headers: Header("Destination", Home + "work/a.ics"));
        await _admin.SendAsync("DELETE", Cal + "b.ics");
        await AssertCountersAsync();
    }

    private Task<bool> AssertCountersAsync() => _factory.WithDbAsync(async db =>
    {
        foreach (var cal in await db.Calendars.AsNoTracking().Include(c => c.Objects).ToListAsync())
        {
            Assert.Equal(cal.Objects.Count, cal.ObjectCount);
            Assert.Equal(cal.Objects.Sum(o => (long)Encoding.UTF8.GetByteCount(o.Data)), cal.DataBytes);
            Assert.All(cal.Objects, o => Assert.Equal(Encoding.UTF8.GetByteCount(o.Data), o.Size));
        }
        return true;
    });

    private async Task<System.Xml.Linq.XDocument> QueryAllAsync()
    {
        var r = await _admin.ReportAsync(Cal, "c:calendar-query", """
            <d:prop><d:getetag/><c:calendar-data/></d:prop>
            <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT"/></c:comp-filter></c:filter>
            """);
        Assert.Equal(207, (int)r.StatusCode);
        return await r.XmlAsync();
    }
}
