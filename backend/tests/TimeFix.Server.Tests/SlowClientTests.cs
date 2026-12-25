using System.Net;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.DependencyInjection;
using static TimeFix.Server.Tests.Dav;

namespace TimeFix.Server.Tests;

/// <summary>The answers must not depend on the speed of the network.</summary>
public class SlowClientTests : IDisposable
{
    private const string Cal = "/dav/calendars/admin/default/";
    private readonly TimeFixFactory _factory = new();
    private readonly ManualTime _time = new();

    public void Dispose() => _factory.Dispose();

    /// <summary>Each piece of a request or of an answer takes a minute to travel.</summary>
    private sealed class SlowNetwork(ManualTime time) : IStartupFilter
    {
        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app =>
        {
            app.Use((context, proceed) =>
            {
                context.Request.Body = new SlowStream(context.Request.Body, time);
                context.Response.Body = new SlowStream(context.Response.Body, time);
                return proceed(context);
            });
            next(app);
        };
    }

    private sealed class SlowStream(Stream inner, ManualTime time) : Stream
    {
        public override bool CanRead => inner.CanRead;
        public override bool CanSeek => false;
        public override bool CanWrite => inner.CanWrite;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Flush() { }
        public override Task FlushAsync(CancellationToken ct) => inner.FlushAsync(ct);

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken ct)
        {
            time.Advance(TimeSpan.FromMinutes(1));
            return inner.ReadAsync(buffer, offset, count, ct);
        }

        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken ct)
        {
            time.Advance(TimeSpan.FromMinutes(1));
            return inner.WriteAsync(buffer, offset, count, ct);
        }
    }

    [Fact]
    public async Task A_slow_connection_gets_the_same_answers()
    {
        var admin = _factory.AdminClient();
        for (var i = 0; i < 40; i++)
        {
            var name = $"{Cal}{i}.ics";
            await admin.PutEventAsync(name, Event(name, "20260105T090000Z", "20260105T100000Z", rrule: "FREQ=WEEKLY"));
        }
        await admin.PutEventAsync(Cal + "tuesdays.ics", Event("t", "20260106T090000Z", "20260106T100000Z", rrule: "FREQ=WEEKLY"));

        using var server = _factory.With(s =>
        {
            s.AddSingleton<TimeProvider>(_time);
            s.AddSingleton<IStartupFilter>(new SlowNetwork(_time));
        });
        using var slow = server.ClientFrom(null, TimeFixFactory.AdminUser, TimeFixFactory.AdminPassword);
        const string range = "start=\"20261109T000000Z\" end=\"20261110T000000Z\"";
        var expanded = await (await slow.ReportAsync(Cal, "c:calendar-query", $"""
            <d:prop><c:calendar-data><c:expand {range}/></c:calendar-data></d:prop>
            <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT"><c:time-range {range}/></c:comp-filter></c:comp-filter></c:filter>
            """)).XmlAsync();
        Assert.Equal(40, expanded.Hrefs().Count);
        Assert.DoesNotContain("RRULE", expanded.ToString());

        var busy = await slow.ReportAsync(Cal, "c:free-busy-query", $"<c:time-range {range}/>");
        Assert.Equal(HttpStatusCode.OK, busy.StatusCode);
        Assert.Contains("FREEBUSY;FBTYPE=BUSY:20261109T090000Z/20261109T100000Z", await busy.Content.ReadAsStringAsync());
    }
}
