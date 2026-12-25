using System.IO.Compression;
using System.Net;
using System.Text;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>Properties of calendars and objects, conditional GET, compression and limits of requests.</summary>
public class CalDavPropertyTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;
    private const string Home = "/dav/calendars/admin/";
    private const string Cal = Home + "default/";

    public CalDavPropertyTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    private static Dictionary<string, string> Header(string name, string value) => new() { [name] = value };

    private static string Simple(string uid, string summary = "Event") =>
        Event(uid, "20261110T090000Z", "20261110T100000Z", summary);

    private Task<HttpResponseMessage> MkcalendarAsync(string name, string props) =>
        _admin.SendAsync("MKCALENDAR", $"{Home}{name}/", $"""
            <c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:i="http://apple.com/ns/ical/">
              <d:set><d:prop>{props}</d:prop></d:set>
            </c:mkcalendar>
            """);

    private Task<HttpResponseMessage> ProppatchAsync(string path, string content) =>
        _admin.SendAsync("PROPPATCH", path, $"""
            <d:propertyupdate xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/"
              xmlns:i="http://apple.com/ns/ical/" xmlns:x="urn:example">{content}</d:propertyupdate>
            """);

    [Fact]
    public async Task A_calendar_only_accepts_the_components_it_was_created_for()
    {
        Assert.Equal(HttpStatusCode.Created, (await MkcalendarAsync("tasks",
            "<c:supported-calendar-component-set><c:comp name=\"vtodo\"/><c:comp name=\"VAVAILABILITY\"/></c:supported-calendar-component-set>"))
            .StatusCode);
        var set = (await _admin.PropfindAsync(Home + "tasks/", "<c:supported-calendar-component-set/>"))
            .Prop(Home + "tasks/", C + "supported-calendar-component-set")!;
        Assert.Equal(["VTODO"], set.Elements(C + "comp").Select(c => c.Attribute("name")!.Value));

        var refused = await _admin.PutEventAsync(Home + "tasks/e.ics", Simple("e"));
        Assert.Equal(HttpStatusCode.Forbidden, refused.StatusCode);
        Assert.Equal(["supported-calendar-component"], await refused.ErrorAsync());
        await _admin.PutEventAsync(Cal + "e.ics", Simple("e"));
        Assert.Equal(HttpStatusCode.Forbidden, (await _admin.SendAsync("MOVE", Cal + "e.ics",
            headers: Header("Destination", Home + "tasks/e.ics"))).StatusCode);
        Assert.Equal(HttpStatusCode.Created,
            (await _admin.PutEventAsync(Home + "tasks/t.ics", Ics("BEGIN:VTODO\nUID:t\nEND:VTODO"))).StatusCode);

        var unknown = await MkcalendarAsync("free",
            "<c:supported-calendar-component-set><c:comp name=\"VAVAILABILITY\"/></c:supported-calendar-component-set>");
        Assert.Equal(HttpStatusCode.Forbidden, unknown.StatusCode);
        Assert.Equal(["supported-calendar-component"], await unknown.ErrorAsync());

        // The default calendar takes everything.
        var all = (await _admin.PropfindAsync(Cal, "<c:supported-calendar-component-set/>"))
            .Prop(Cal, C + "supported-calendar-component-set")!;
        Assert.Equal(["VEVENT", "VTODO", "VJOURNAL"], all.Elements(C + "comp").Select(c => c.Attribute("name")!.Value));
    }

    [Fact]
    public async Task Properties_of_other_clients_are_kept()
    {
        Assert.Equal(HttpStatusCode.Created, (await MkcalendarAsync("apple", """
            <d:displayname>Apple</d:displayname><i:calendar-order>3</i:calendar-order>
            <c:schedule-calendar-transp><c:transparent/></c:schedule-calendar-transp>
            """)).StatusCode);
        const string path = Home + "apple/";
        var doc = await _admin.PropfindAsync(path, "<i:calendar-order/><c:schedule-calendar-transp/>");
        Assert.Equal("3", doc.Prop(path, Apple + "calendar-order")!.Value);
        Assert.NotNull(doc.Prop(path, C + "schedule-calendar-transp")!.Element(C + "transparent"));

        var patch = await ProppatchAsync(path, """
            <d:set><d:prop><i:calendar-order>7</i:calendar-order><i:calendar-color>#D50000</i:calendar-color>
              <x:note lang="fr">Été &amp; hiver</x:note></d:prop></d:set>
            <d:remove><d:prop><c:schedule-calendar-transp/></d:prop></d:remove>
            """);
        Assert.Equal(["HTTP/1.1 200 OK"], (await patch.XmlAsync()).Descendants(D + "status").Select(s => s.Value));

        var all = await (await _admin.SendAsync("PROPFIND", Home, "<d:propfind xmlns:d=\"DAV:\"><d:allprop/></d:propfind>",
            headers: Header("Depth", "1"))).XmlAsync();
        Assert.Equal("7", all.Prop(path, Apple + "calendar-order")!.Value);
        var note = all.Prop(path, System.Xml.Linq.XName.Get("note", "urn:example"))!;
        Assert.Equal(("Été & hiver", "fr"), (note.Value, note.Attribute("lang")!.Value));
        Assert.Null(all.Prop(path, C + "schedule-calendar-transp"));
        Assert.Null(all.Prop(Cal, Apple + "calendar-order"));
    }

    [Fact]
    public async Task Properties_that_cannot_be_changed_are_refused_as_a_whole()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        foreach (var prop in new[] { "<d:getetag>x</d:getetag>", "<cs:getctag>1</cs:getctag>", "<d:sync-token>x</d:sync-token>",
                     "<c:supported-calendar-component-set/>", "<d:displayname></d:displayname>",
                     $"<c:calendar-description>{new string('x', 10_001)}</c:calendar-description>",
                     $"<x:big>{new string('x', 50_000)}</x:big>" })
        {
            var r = await ProppatchAsync(Cal, $"<d:set><d:prop><i:calendar-order>9</i:calendar-order>{prop}</d:prop></d:set>");
            Assert.Equal(207, (int)r.StatusCode);
            var body = await r.Content.ReadAsStringAsync();
            Assert.Contains("424", body);
            Assert.DoesNotContain("200 OK", body);
        }
        Assert.Null((await _admin.PropfindAsync(Cal, "<i:calendar-order/>")).Prop(Cal, Apple + "calendar-order"));

        var onObject = await ProppatchAsync(Cal + "a.ics", "<d:set><d:prop><x:note>x</x:note></d:prop></d:set>");
        Assert.Contains("403", await onObject.Content.ReadAsStringAsync());
    }

    [Fact]
    public async Task A_calendar_has_a_limited_number_of_client_properties()
    {
        var props = string.Concat(Enumerable.Range(0, 51).Select(i => $"<x:p{i}>x</x:p{i}>"));
        var r = await ProppatchAsync(Cal, $"<d:set><d:prop>{props}</d:prop></d:set>");
        Assert.Equal(507, (int)r.StatusCode);
        Assert.Null((await _admin.PropfindAsync(Cal, "<x:p0 xmlns:x=\"urn:example\"/>"))
            .Prop(Cal, System.Xml.Linq.XName.Get("p0", "urn:example")));
    }

    [Fact]
    public async Task An_invalid_value_stops_the_creation_of_a_calendar()
    {
        var r = await MkcalendarAsync("bad", "<d:displayname>Bad</d:displayname><i:calendar-color>red</i:calendar-color>");
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        var doc = await r.XmlAsync();
        Assert.Equal(C + "mkcalendar-response", doc.Root!.Name);
        Assert.Equal(["HTTP/1.1 403 Forbidden", "HTTP/1.1 424 Failed Dependency"], doc.Descendants(D + "status").Select(s => s.Value));
        Assert.Equal(HttpStatusCode.NotFound, (await _admin.SendAsync("PROPFIND", Home + "bad/")).StatusCode);
    }

    [Fact]
    public async Task Clients_can_discover_what_the_server_does()
    {
        var doc = await _admin.PropfindAsync(Cal, """
            <d:supported-report-set/><c:supported-collation-set/><d:principal-collection-set/>
            <d:supported-privilege-set/><d:acl/><d:owner/><c:max-resource-size/>
            """);
        Assert.Equal(["calendar-query", "calendar-multiget", "free-busy-query", "sync-collection"],
            doc.Prop(Cal, D + "supported-report-set")!.Descendants(D + "report").Select(r => r.Elements().Single().Name.LocalName));
        Assert.Equal(["i;ascii-casemap", "i;octet"],
            doc.Prop(Cal, C + "supported-collation-set")!.Elements().Select(e => e.Value));
        Assert.Equal("/dav/principals/", doc.Prop(Cal, D + "principal-collection-set")!.Value);
        Assert.NotNull(doc.Prop(Cal, D + "supported-privilege-set"));
        Assert.Contains(doc.Prop(Cal, D + "acl")!.Descendants(D + "all"), _ => true);
        Assert.Equal("1000000", doc.Prop(Cal, C + "max-resource-size")!.Value);

        var allow = (await _admin.SendAsync("OPTIONS", Cal)).Content.Headers.Allow;
        Assert.Contains("MOVE", allow);
        Assert.Contains("COPY", allow);
    }

    [Fact]
    public async Task Depth_says_whether_the_content_of_a_collection_is_sent()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        Assert.Equal([Home], (await _admin.PropfindAsync(Home, "<d:resourcetype/>")).Hrefs());
        Assert.Equal([Home, Cal], (await _admin.PropfindAsync(Home, "<d:resourcetype/>", depth: "1")).Hrefs());
        Assert.Equal([Cal], (await _admin.PropfindAsync(Cal, "<d:resourcetype/>")).Hrefs());
        Assert.Equal([Cal, Cal + "a.ics"], (await _admin.PropfindAsync(Cal, "<d:resourcetype/>", depth: "1")).Hrefs());
    }

    [Fact]
    public async Task The_length_of_an_object_is_in_bytes()
    {
        var ics = Simple("len", "Été 🎉");
        await _admin.PutEventAsync(Cal + "len.ics", ics);
        var doc = await _admin.PropfindAsync(Cal, "<d:getcontentlength/>", depth: "1");
        Assert.Equal(Encoding.UTF8.GetByteCount(ics).ToString(), doc.Prop(Cal + "len.ics", D + "getcontentlength")!.Value);
    }

    // ---------------------------------------------------------------- GET

    [Fact]
    public async Task Unchanged_resources_are_not_sent_again()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        foreach (var path in new[] { Cal + "a.ics", Cal })
        {
            var etag = (await _admin.GetAsync(path)).Headers.ETag!.Tag;
            foreach (var method in new[] { "GET", "HEAD" })
            {
                var same = await _admin.SendAsync(method, path, headers: Header("If-None-Match", $"\"other\", W/{etag}"));
                Assert.Equal(HttpStatusCode.NotModified, same.StatusCode);
                Assert.Equal(etag, same.Headers.ETag!.Tag);
                Assert.Empty(await same.Content.ReadAsByteArrayAsync());
            }
            await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "Changed " + path));
            Assert.Equal(HttpStatusCode.OK, (await _admin.SendAsync("GET", path, headers: Header("If-None-Match", etag))).StatusCode);
        }
    }

    [Fact]
    public async Task Browsers_are_told_not_to_guess_the_type_of_a_file()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a", "<script>alert(1)</script>"));
        foreach (var method in new[] { "GET", "HEAD" })
        {
            var one = await _admin.SendAsync(method, Cal + "a.ics");
            Assert.Equal("nosniff", one.Headers.GetValues("X-Content-Type-Options").Single());
            Assert.Equal("text/calendar", one.Content.Headers.ContentType!.MediaType);
            Assert.Null(one.Content.Headers.ContentDisposition);
            var export = await _admin.SendAsync(method, Cal);
            Assert.Equal("nosniff", export.Headers.GetValues("X-Content-Type-Options").Single());
            Assert.Equal("attachment", export.Content.Headers.ContentDisposition!.DispositionType);
            Assert.Equal("default.ics", export.Content.Headers.ContentDisposition.FileName);
        }
        var bad = await _admin.ReportAsync(Cal, "c:free-busy-query", "<c:time-range start=\"&lt;b&gt;\" end=\"x\"/>");
        Assert.Equal(HttpStatusCode.BadRequest, bad.StatusCode);
        Assert.Equal("text/plain", bad.Content.Headers.ContentType!.MediaType);
        Assert.Equal("nosniff", bad.Headers.GetValues("X-Content-Type-Options").Single());
    }

    [Theory]
    [InlineData("gzip")]
    [InlineData("br")]
    public async Task Answers_are_compressed(string encoding)
    {
        for (var i = 0; i < 20; i++) await _admin.PutEventAsync($"{Cal}{i}.ics", Simple($"{i}"));
        var r = await _admin.SendAsync("GET", Cal, headers: Header("Accept-Encoding", encoding));
        Assert.Equal([encoding], r.Content.Headers.ContentEncoding);
        var body = await r.Content.ReadAsStreamAsync();
        using Stream plain = encoding == "br"
            ? new BrotliStream(body, CompressionMode.Decompress)
            : new GZipStream(body, CompressionMode.Decompress);
        Assert.EndsWith("END:VCALENDAR\r\n", await new StreamReader(plain).ReadToEndAsync());

        var propfind = await _admin.SendAsync("PROPFIND", Cal,
            headers: new Dictionary<string, string> { ["Accept-Encoding"] = encoding, ["Depth"] = "1" });
        Assert.Equal([encoding], propfind.Content.Headers.ContentEncoding);
    }

    // ---------------------------------------------------------------- Limits

    [Fact]
    public async Task Requests_made_to_waste_resources_are_refused()
    {
        async Task Bad(Task<HttpResponseMessage> request) => Assert.Equal(HttpStatusCode.BadRequest, (await request).StatusCode);

        var many = string.Concat(Enumerable.Range(0, 101).Select(i => $"<d:p{i}/>"));
        await Bad(_admin.SendAsync("PROPFIND", Cal, $"<d:propfind xmlns:d=\"DAV:\"><d:prop>{many}</d:prop></d:propfind>"));
        var deep = string.Concat(Enumerable.Repeat("<a>", 50_000)) + string.Concat(Enumerable.Repeat("</a>", 50_000));
        await Bad(_admin.SendAsync("PROPFIND", Cal, deep));
        var hrefs = string.Concat(Enumerable.Range(0, 5001).Select(i => $"<d:href>{Cal}{i}.ics</d:href>"));
        await Bad(_admin.ReportAsync(Cal, "c:calendar-multiget", $"<d:prop><d:getetag/></d:prop>{hrefs}"));
        await Bad(_admin.SendAsync("PROPFIND", Cal, $"<a>{new string('x', 1024 * 1024)}</a>"));
        const string propfind = "<d:propfind xmlns:d=\"DAV:\"><d:prop><d:getetag/></d:prop></d:propfind>";
        Assert.Equal(207, (int)(await _admin.SendAsync("PROPFIND", Cal, propfind)).StatusCode);
        await Bad(_admin.SendAsync("PROPFIND", Cal, "<!DOCTYPE d:propfind [<!ENTITY b \"c\">]>" + propfind));
        await Bad(_admin.SendAsync("PROPFIND", Cal, "not xml"));
    }

    [Fact]
    public async Task Repeated_names_are_answered_once()
    {
        await _admin.PutEventAsync(Cal + "a.ics", Simple("a"));
        var r = await _admin.ReportAsync(Cal, "c:calendar-multiget",
            "<d:prop>" + string.Concat(Enumerable.Repeat("<c:calendar-data/><d:getetag/>", 200)) + "</d:prop>" +
            string.Concat(Enumerable.Repeat($"<d:href>{Cal}a.ics</d:href>", 6000)));
        var doc = await r.XmlAsync();
        Assert.Equal([Cal + "a.ics"], doc.Hrefs());
        Assert.Single(doc.Descendants(C + "calendar-data"));
    }

    [Fact]
    public async Task A_multiget_answers_in_order_over_several_calendars()
    {
        await _admin.SendAsync("MKCALENDAR", Home + "work/");
        var expected = new List<string>();
        for (var i = 0; i < 12; i++)
        {
            var path = (i % 2 == 0 ? Cal : Home + "work/") + $"{i}.ics";
            if (i % 5 != 4) await _admin.PutEventAsync(path, Simple($"{i}"));
            expected.Add(path);
        }
        var r = await _admin.ReportAsync(Home, "c:calendar-multiget",
            "<d:prop><c:calendar-data/></d:prop>" + string.Concat(expected.Select(h => $"<d:href>{h}</d:href>")));
        var doc = await r.XmlAsync();
        Assert.Equal(expected, doc.Hrefs());
        Assert.Contains("UID:7\r\n".Trim(), doc.Prop(Home + "work/7.ics", C + "calendar-data")!.Value);
        Assert.Equal(2, doc.Root!.Elements(D + "response").Count(e => e.Element(D + "status")?.Value.Contains("404") == true));
    }

    [Fact]
    public async Task Large_calendars_are_sent_in_full()
    {
        // More than two batches of objects.
        await Task.WhenAll(Enumerable.Range(0, 430).Select(i => _admin.PutEventAsync($"{Cal}{i}.ics", Simple($"{i}"))));
        var r = await _admin.ReportAsync(Cal, "c:calendar-query",
            "<d:prop><c:calendar-data/></d:prop><c:filter><c:comp-filter name=\"VCALENDAR\"/></c:filter>");
        var doc = await r.XmlAsync();
        Assert.Equal(430, doc.Descendants(C + "calendar-data").Select(e => e.Value).Distinct().Count());
        Assert.Equal(430, (await _admin.GetStringAsync(Cal)).Split("BEGIN:VEVENT").Length - 1);
    }
}
