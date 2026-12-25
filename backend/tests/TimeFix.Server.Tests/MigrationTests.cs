using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>Updating a server keeps its calendars, and fills in what older versions did not store.</summary>
public class MigrationTests
{
    private const string Cal = "/dav/calendars/admin/default/";

    [Fact]
    public async Task Calendars_of_the_first_version_are_completed()
    {
        using var factory = new TimeFixFactory();
        var client = factory.AdminClient();
        var plain = Event("plain", "20260105T090000Z", "20260105T100000Z", "Été");
        var extra = Event("extra", "20260105T090000Z", "20260105T100000Z", rrule: "FREQ=DAILY;UNTIL=20260107T090000Z")
            .Replace("RRULE", "RDATE:20261118T090000Z\r\nRRULE");
        var rules = Event("rules", "20260105T090000Z", "20260105T100000Z",
            rrule: "FREQ=DAILY;UNTIL=20260107T090000Z\r\nRRULE:FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=18");
        foreach (var (name, data) in new[] { ("plain", plain), ("extra", extra), ("rules", rules) })
            Assert.True((await client.PutEventAsync($"{Cal}{name}.ics", data)).IsSuccessStatusCode);

        var before = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - 2000;
        await factory.WithDbAsync(async db =>
        {
            await db.GetService<IMigrator>().MigrateAsync("InitialCreate");
            // The first version counted changes from 1, and ended a series at its UNTIL.
            await db.Database.ExecuteSqlRawAsync("""UPDATE "Calendars" SET "CTag" = 3""");
            await db.Database.ExecuteSqlRawAsync(
                """UPDATE "CalendarObjects" SET "FirstStartMs" = 1767000000000, "LastEndMs" = 1767900000000""");
            await db.Database.MigrateAsync();

            var cal = await db.Calendars.AsNoTracking().Include(c => c.Objects).SingleAsync();
            Assert.True(cal.CTag >= before);
            Assert.Equal("VEVENT,VTODO,VJOURNAL", cal.Components);
            Assert.Equal(3, cal.ObjectCount);
            Assert.Equal(new[] { plain, extra, rules }.Sum(Encoding.UTF8.GetByteCount), cal.DataBytes);
            var objects = cal.Objects.ToDictionary(o => o.Uid);
            Assert.All(objects.Values, o => Assert.Equal(Encoding.UTF8.GetByteCount(o.Data), o.Size));
            Assert.Equal(3, objects.Values.Select(o => o.Revision).Distinct().Count());
            Assert.Equal(1767900000000, objects["plain"].LastEndMs);
            Assert.All([objects["extra"], objects["rules"]], o => Assert.Equal((null, null), (o.FirstStartMs, o.LastEndMs)));
            return true;
        });

        // Clients can synchronize from the state left by the update.
        var token = (await client.PropfindAsync(Cal, "<d:sync-token/>")).Prop(Cal, D + "sync-token")!.Value;
        await client.PutEventAsync(Cal + "new.ics", Event("new", "20261110T090000Z", "20261110T100000Z"));
        var changes = await client.ReportAsync(Cal, "d:sync-collection",
            $"<d:sync-token>{token}</d:sync-token><d:prop><d:getetag/></d:prop>");
        Assert.Equal([Cal + "new.ics"], (await changes.XmlAsync()).Hrefs());

        var november = await client.ReportAsync(Cal, "c:calendar-query", """
            <d:prop><d:getetag/></d:prop><c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
              <c:time-range start="20261118T000000Z" end="20261119T000000Z"/></c:comp-filter></c:comp-filter></c:filter>
            """);
        Assert.Equal([Cal + "extra.ics", Cal + "rules.ics"], (await november.XmlAsync()).Hrefs().Order());
    }
}
