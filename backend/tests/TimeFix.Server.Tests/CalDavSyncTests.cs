using System.Net;
using System.Xml.Linq;
using Microsoft.EntityFrameworkCore;
using TimeFix.Server.CalDav;
using TimeFix.Server.Data;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>How clients learn what changed: getctag and sync-collection (RFC 6578).</summary>
public class CalDavSyncTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;
    private const string Home = "/dav/calendars/admin/";
    private const string Cal = Home + "default/";

    public CalDavSyncTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    private sealed record SyncResult(List<string> Changed, List<string> Deleted, string Token, bool Truncated, XDocument Xml);

    private Task<HttpResponseMessage> SendSyncAsync(string token, int? limit = null, string props = "<d:getetag/>") =>
        _admin.ReportAsync(Cal, "d:sync-collection",
            $"<d:sync-token>{token}</d:sync-token><d:sync-level>1</d:sync-level>" +
            (limit is null ? "" : $"<d:limit><d:nresults>{limit}</d:nresults></d:limit>") + $"<d:prop>{props}</d:prop>");

    private async Task<SyncResult> SyncAsync(string token = "", int? limit = null, string props = "<d:getetag/>")
    {
        var r = await SendSyncAsync(token, limit, props);
        Assert.Equal(207, (int)r.StatusCode);
        var doc = await r.XmlAsync();
        var byStatus = doc.Root!.Elements(D + "response").ToLookup(
            e => e.Element(D + "status")?.Value.Split(' ')[1], e => e.Element(D + "href")!.Value);
        var truncated = byStatus["507"].ToList();
        if (truncated.Count > 0)
        {
            Assert.Equal([Cal], truncated);
            Assert.Single(doc.Descendants(D + "number-of-matches-within-limits"));
        }
        return new SyncResult(byStatus[null].Select(Name).Order().ToList(), byStatus["404"].Select(Name).Order().ToList(),
            doc.Root.Element(D + "sync-token")!.Value, truncated.Count > 0, doc);
        static string Name(string href) => href[Cal.Length..^4];
    }

    private async Task PutAsync(string name, string summary = "Event") => Assert.True((await _admin.PutEventAsync(
        $"{Cal}{name}.ics", Event(name, "20261110T090000Z", "20261110T100000Z", summary))).IsSuccessStatusCode);

    private async Task DeleteAsync(string name) =>
        Assert.Equal(HttpStatusCode.NoContent, (await _admin.SendAsync("DELETE", $"{Cal}{name}.ics")).StatusCode);

    private async Task AssertInvalidAsync(string token)
    {
        var r = await SendSyncAsync(token);
        Assert.Equal(HttpStatusCode.Forbidden, r.StatusCode);
        Assert.Equal(["valid-sync-token"], await r.ErrorAsync());
    }

    [Fact]
    public async Task Only_the_changes_since_the_token_are_returned()
    {
        await PutAsync("kept");
        await PutAsync("changed");
        await PutAsync("deleted");
        var first = await SyncAsync();
        Assert.Equal(["changed", "deleted", "kept"], first.Changed);
        Assert.Empty(first.Deleted);

        var collection = await _admin.PropfindAsync(Cal, "<d:sync-token/><d:supported-report-set/>");
        Assert.Equal(first.Token, collection.Prop(Cal, D + "sync-token")!.Value);
        Assert.Contains(collection.Prop(Cal, D + "supported-report-set")!.Descendants(D + "sync-collection"), _ => true);
        var unchanged = await SyncAsync(first.Token);
        Assert.Empty(unchanged.Changed);
        Assert.Equal(first.Token, unchanged.Token);

        await PutAsync("changed", "New title");
        await PutAsync("added");
        await PutAsync("brief");
        await DeleteAsync("deleted");
        await DeleteAsync("brief");
        var second = await SyncAsync(first.Token);
        Assert.Equal(["added", "changed"], second.Changed);
        Assert.Equal(["brief", "deleted"], second.Deleted);

        // A deleted object that exists again is a change.
        await PutAsync("deleted");
        Assert.Equal(["added", "changed", "deleted"], (await SyncAsync(first.Token)).Changed);
        var third = await SyncAsync(second.Token);
        Assert.Equal(["deleted"], third.Changed);
        Assert.Empty(third.Deleted);
    }

    [Fact]
    public async Task Moves_are_a_deletion_and_a_creation()
    {
        await PutAsync("old");
        var token = (await SyncAsync()).Token;
        await _admin.SendAsync("MOVE", Cal + "old.ics", headers: new Dictionary<string, string> { ["Destination"] = Cal + "new.ics" });
        var result = await SyncAsync(token);
        Assert.Equal(["new"], result.Changed);
        Assert.Equal(["old"], result.Deleted);
    }

    [Fact]
    public async Task Calendar_data_can_be_part_of_the_answer()
    {
        await PutAsync("a", "Réunion");
        var result = await SyncAsync(props: "<d:getetag/><c:calendar-data/>");
        Assert.Contains("SUMMARY:Réunion", result.Xml.Prop(Cal + "a.ics", C + "calendar-data")!.Value);
    }

    [Fact]
    public async Task A_limited_answer_continues_with_its_token()
    {
        foreach (var i in Enumerable.Range(0, 5)) await PutAsync($"e{i}");
        var page = await SyncAsync(limit: 2);
        Assert.True(page.Truncated);
        var seen = new List<string>(page.Changed);
        Assert.Equal(2, seen.Count);

        // Changes made between two pages are not lost.
        await PutAsync("e0", "Changed");
        await DeleteAsync("e1");
        while (page.Truncated)
        {
            page = await SyncAsync(page.Token, limit: 2);
            Assert.True(page.Changed.Count + page.Deleted.Count <= 2);
            seen.AddRange(page.Changed);
            seen.RemoveAll(page.Deleted.Contains);
        }
        Assert.Equal(["e0", "e2", "e3", "e4"], seen.Distinct().Order());
        Assert.Equal(2, seen.Count(n => n == "e0"));
        Assert.Empty((await SyncAsync(page.Token)).Changed);
    }

    [Fact]
    public async Task Bad_limits_are_refused()
    {
        var r = await _admin.ReportAsync(Cal, "d:sync-collection",
            "<d:sync-token/><d:limit><d:nresults>many</d:nresults></d:limit><d:prop><d:getetag/></d:prop>");
        Assert.Equal(HttpStatusCode.BadRequest, r.StatusCode);
    }

    [Fact]
    public async Task Tokens_this_calendar_did_not_give_are_refused()
    {
        await PutAsync("a");
        var token = (await SyncAsync()).Token;
        var revision = long.Parse(token.Split(':')[^1]);
        await AssertInvalidAsync("hello");
        await AssertInvalidAsync("urn:x-timefix:sync:");
        await AssertInvalidAsync(token + ":1:2");
        await AssertInvalidAsync(token.Replace($":{revision}", $":{revision + 1000}")); // from the future: restored backup
        await AssertInvalidAsync(token.Replace($":{revision}", $":{revision - 1}")); // never given out

        // A calendar created again under the same name is another calendar.
        await _admin.SendAsync("DELETE", Cal);
        await _admin.SendAsync("MKCALENDAR", Cal);
        await AssertInvalidAsync(token);
        Assert.Empty((await SyncAsync()).Changed);
    }

    [Fact]
    public async Task The_token_of_a_new_calendar_works()
    {
        var token = (await SyncAsync()).Token;
        await PutAsync("a");
        Assert.Equal(["a"], (await SyncAsync(token)).Changed);
    }

    [Fact]
    public async Task Deletions_are_forgotten_after_a_year_and_so_are_the_tokens()
    {
        await PutAsync("a");
        var old = DateTimeOffset.UtcNow.Subtract(SyncToken.Retention).AddDays(-1).ToUnixTimeMilliseconds();
        var id = await _factory.WithDbAsync(async db =>
        {
            var cal = await db.Calendars.SingleAsync(c => c.Slug == "default");
            db.CalendarChanges.Add(new CalendarChange { CalendarId = cal.Id, Revision = old, DeletedName = "gone.ics" });
            await db.SaveChangesAsync();
            return cal.Id;
        });
        await AssertInvalidAsync($"urn:x-timefix:sync:{id}:{old}");
        await PutAsync("b");
        Assert.False(await _factory.WithDbAsync(db => db.CalendarChanges.AnyAsync(c => c.Revision == old)));
    }

    [Fact]
    public async Task The_ctag_never_has_the_same_value_twice()
    {
        var seen = new HashSet<string>();
        async Task Record() => Assert.True(
            seen.Add((await _admin.PropfindAsync(Cal, "<cs:getctag/>")).Prop(Cal, CS + "getctag")!.Value));

        await Record();
        await PutAsync("a");
        await Record();
        await _admin.SendAsync("PROPPATCH", Cal, """
            <d:propertyupdate xmlns:d="DAV:"><d:set><d:prop><d:displayname>New</d:displayname></d:prop></d:set></d:propertyupdate>
            """);
        await Record();
        await _admin.SendAsync("DELETE", Cal);
        await _admin.SendAsync("MKCALENDAR", Cal);
        await Record();
        await PutAsync("a");
        await Record();
    }

    [Fact]
    public async Task Revisions_grow_even_when_the_clock_goes_back()
    {
        var future = DateTimeOffset.UtcNow.AddDays(1).ToUnixTimeMilliseconds();
        await _factory.WithDbAsync(db => db.Calendars.ExecuteUpdateAsync(s => s.SetProperty(c => c.CTag, future)));
        await PutAsync("a");
        await PutAsync("b");
        Assert.Equal(future + 2, await _factory.WithDbAsync(db =>
            db.Calendars.Where(c => c.Slug == "default").Select(c => c.CTag).SingleAsync()));
    }

    [Fact]
    public async Task Simultaneous_changes_are_all_in_the_next_answer()
    {
        var token = (await SyncAsync()).Token;
        await Task.WhenAll(Enumerable.Range(0, 12).Select(i => PutAsync($"p{i:00}")));
        Assert.Equal(Enumerable.Range(0, 12).Select(i => $"p{i:00}"), (await SyncAsync(token)).Changed);
    }
}
