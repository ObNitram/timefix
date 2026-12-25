using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Mvc.Testing;
using TimeFix.Server.Auth;

namespace TimeFix.Server.Tests;

public class RequestLimitTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task Requests_without_credentials_are_limited_per_client()
    {
        using var server = _factory.With(settings: ("RateLimit:PermitsPerMinute", "3"));
        using var anonymous = server.ClientFrom("198.51.100.7");
        for (var i = 0; i < 3; i++) Assert.Equal(HttpStatusCode.OK, (await anonymous.GetAsync("/")).StatusCode);
        var refused = await anonymous.GetAsync("/");
        Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
        Assert.InRange(refused.Headers.RetryAfter!.Delta!.Value, TimeSpan.FromSeconds(1), TimeSpan.FromMinutes(1));

        using var elsewhere = server.ClientFrom("203.0.113.9");
        Assert.Equal(HttpStatusCode.OK, (await elsewhere.GetAsync("/")).StatusCode);

        // The health check keeps answering, and so do the users at the same address.
        Assert.Equal(HttpStatusCode.OK, (await anonymous.GetAsync("/health")).StatusCode);
        using var admin = server.ClientFrom("198.51.100.7", TimeFixFactory.AdminUser, TimeFixFactory.AdminPassword);
        for (var i = 0; i < 10; i++) Assert.Equal(HttpStatusCode.OK, (await admin.GetAsync("/api/me")).StatusCode);
    }

    [Fact]
    public async Task Users_have_a_limit_of_their_own()
    {
        using var server = _factory.With(settings:
            [("RateLimit:PermitsPerMinute", "1"), ("RateLimit:AuthenticatedPermitsPerMinute", "5")]);
        using var admin = server.ClientFrom("198.51.100.7", TimeFixFactory.AdminUser, TimeFixFactory.AdminPassword);
        var created = await admin.PostAsJsonAsync("/api/admin/users", new { username = "alice", password = "alice-password" });
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        for (var i = 1; i < 5; i++) Assert.Equal(HttpStatusCode.OK, (await admin.GetAsync("/api/me")).StatusCode);
        var refused = await admin.GetAsync("/api/me");
        Assert.Equal(HttpStatusCode.TooManyRequests, refused.StatusCode);
        Assert.NotNull(refused.Headers.RetryAfter);
        Assert.Equal(HttpStatusCode.OK, (await server.SignInAsync("198.51.100.7", "alice", "alice-password")).StatusCode);
    }

    [Fact]
    public async Task By_default_a_user_can_import_thousands_of_events()
    {
        using var server = _factory.WithWebHostBuilder(b => b.UseSetting("RateLimit:PermitsPerMinute", "600"));
        using var admin = server.ClientFrom(null, TimeFixFactory.AdminUser, TimeFixFactory.AdminPassword);
        for (var i = 0; i < 700; i++)
        {
            var response = await admin.GetAsync("/api/me");
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        }
    }
}

public class ReverseProxyTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    /// <summary>Sends wrong passwords through <paramref name="peer"/>, each one announced as another client.</summary>
    private static async Task<HttpStatusCode> GuessAsSeveralClientsAsync(WebApplicationFactory<Program> server, string peer)
    {
        var last = HttpStatusCode.Unauthorized;
        for (var i = 0; i <= LoginThrottle.MaxFailuresPerAccount; i++)
        {
            using var client = server.ClientFrom(peer, TimeFixFactory.AdminUser, $"guess-{i}");
            client.DefaultRequestHeaders.Add("X-Forwarded-For", $"203.0.113.{i + 1}");
            last = (await client.GetAsync("/api/me")).StatusCode;
        }
        return last;
    }

    [Fact]
    public async Task Without_a_proxy_the_forwarded_address_is_ignored()
    {
        using var server = _factory.With();
        Assert.Equal(HttpStatusCode.TooManyRequests, await GuessAsSeveralClientsAsync(server, "172.18.0.2"));
    }

    [Fact]
    public async Task Clients_are_told_apart_behind_a_proxy()
    {
        using var server = _factory.With(settings: ("ReverseProxy:Enabled", "true"));
        Assert.Equal(HttpStatusCode.Unauthorized, await GuessAsSeveralClientsAsync(server, "172.18.0.2"));
        Assert.Equal(HttpStatusCode.Unauthorized, await GuessAsSeveralClientsAsync(server, "::ffff:172.18.0.3"));
    }

    [Fact]
    public async Task A_client_that_bypasses_the_proxy_cannot_choose_its_address()
    {
        using var server = _factory.With(settings: ("ReverseProxy:Enabled", "true"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await GuessAsSeveralClientsAsync(server, "198.51.100.7"));
    }

    [Fact]
    public async Task Only_the_configured_proxy_is_trusted()
    {
        using var server = _factory.With(settings:
            [("ReverseProxy:Enabled", "true"), ("ReverseProxy:KnownNetworks", "198.51.100.7, 2001:db8::/32")]);
        Assert.Equal(HttpStatusCode.Unauthorized, await GuessAsSeveralClientsAsync(server, "198.51.100.7"));
        Assert.Equal(HttpStatusCode.TooManyRequests, await GuessAsSeveralClientsAsync(server, "172.18.0.2"));
    }

    [Fact]
    public void A_wrong_network_is_reported()
    {
        var error = Assert.Throws<InvalidOperationException>(() => ReverseProxy.ParseNetworks("10.0.0.0/8, proxy").ToList());
        Assert.Contains("'proxy'", error.Message);
    }

    [Fact]
    public async Task The_server_can_be_served_under_a_path()
    {
        using var server = _factory.With(settings: ("PathBase", "/agenda"));
        using var admin = server.ClientFrom(null, TimeFixFactory.AdminUser, TimeFixFactory.AdminPassword);
        var me = await admin.GetFromJsonAsync<Api.MeDto>("/agenda/api/me");
        Assert.Equal("/agenda/dav/calendars/admin/", me!.CalendarHomeUrl);
        Assert.Equal(207, (int)(await admin.SendAsync("PROPFIND", me.CalendarHomeUrl)).StatusCode);

        // The user only knows the address of the site: it must lead to the calendars.
        foreach (var address in new[] { "/agenda", "/agenda/", "/agenda/.well-known/caldav" })
        {
            var found = await admin.SendAsync("PROPFIND", address);
            Assert.Equal(HttpStatusCode.MovedPermanently, found.StatusCode);
            Assert.Equal("/agenda/dav/", found.Headers.Location!.OriginalString);
        }
    }

    [Theory]
    [InlineData("198.51.100.7", "198.51.100.7")]
    [InlineData("::ffff:198.51.100.7", "198.51.100.7")]
    [InlineData("2001:db8:1:2:3:4:5:6", "2001:db8:1:2::/64")]
    [InlineData("fe80::1%3", "fe80::/64")]
    [InlineData(null, "unknown")]
    public void Client_key(string? address, string key) =>
        Assert.Equal(key, ClientAddress.Key(address is null ? null : IPAddress.Parse(address)));
}
