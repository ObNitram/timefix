using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using TimeFix.Server.Auth;
using TimeFix.Server.Data;

namespace TimeFix.Server.Tests;

/// <summary>Checks of the credentials sent with each request, and limits on wrong ones.</summary>
public class LoginTests : IDisposable
{
    private const string Home = "198.51.100.7";
    private const string Elsewhere = "203.0.113.9";
    private const string Admin = TimeFixFactory.AdminUser;
    private const string AdminPassword = TimeFixFactory.AdminPassword;

    private readonly TimeFixFactory _factory = new();
    private readonly WebApplicationFactory<Program> _server;
    private readonly ManualTime _time = new();
    private readonly CountingHasher _hasher = new();
    private readonly LogCollector _log = new();

    public LoginTests()
    {
        _server = _factory.With(s =>
        {
            s.AddSingleton<TimeProvider>(_time);
            s.AddSingleton<IPasswordHasher<User>>(_hasher);
            s.AddSingleton<IMemoryCache>(new MemoryCache(_time.CacheOptions()));
            s.AddSingleton<ILoggerProvider>(_log);
        });
        // Several first requests in parallel would start several servers.
        _ = _server.Server;
    }

    public void Dispose()
    {
        _server.Dispose();
        _factory.Dispose();
    }

    private async Task<HttpStatusCode> StatusAsync(string address, string user, string password) =>
        (await _server.SignInAsync(address, user, password)).StatusCode;

    private async Task GuessAsync(string address, string user, int count)
    {
        for (var i = 0; i < count; i++)
        {
            Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync(address, user, $"guess-{i}"));
        }
    }

    private async Task CreateUserAsync(string name, string password)
    {
        using var admin = _server.ClientFrom("192.0.2.1", Admin, AdminPassword);
        var created = await admin.PostAsJsonAsync("/api/admin/users", new { username = name, password });
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
    }

    [Fact]
    public async Task Wrong_passwords_lock_one_account_for_one_client()
    {
        await CreateUserAsync("alice", "alice-password");
        await GuessAsync(Home, Admin, LoginThrottle.MaxFailuresPerAccount);

        // Even the right password is refused, without asking for another one.
        var locked = await _server.SignInAsync(Home, Admin, AdminPassword);
        Assert.Equal(HttpStatusCode.TooManyRequests, locked.StatusCode);
        Assert.Equal(LoginThrottle.Window, locked.Headers.RetryAfter!.Delta);
        Assert.Empty(locked.Headers.WwwAuthenticate);

        // The other people behind the same address are not concerned, nor the
        // administrator somewhere else.
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, "alice", "alice-password"));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Elsewhere, Admin, AdminPassword));

        // The lock ends five minutes after the first failure.
        _time.Advance(LoginThrottle.Window - TimeSpan.FromSeconds(1));
        var almost = await _server.SignInAsync(Home, Admin, AdminPassword);
        Assert.Equal(HttpStatusCode.TooManyRequests, almost.StatusCode);
        Assert.Equal(TimeSpan.FromSeconds(1), almost.Headers.RetryAfter!.Delta);
        _time.Advance(TimeSpan.FromSeconds(1));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
    }

    [Fact]
    public async Task Addresses_of_one_ipv6_network_are_one_client()
    {
        for (var i = 0; i < LoginThrottle.MaxFailuresPerAccount; i++)
        {
            Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync($"2001:db8:1:2::{i + 1}", Admin, $"guess-{i}"));
        }
        Assert.Equal(HttpStatusCode.TooManyRequests, await StatusAsync("2001:db8:1:2:a:b:c:d", Admin, AdminPassword));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync("2001:db8:1:3::1", Admin, AdminPassword));
    }

    [Fact]
    public async Task A_device_already_signed_in_keeps_working_while_the_account_is_locked()
    {
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
        await GuessAsync(Home, Admin, LoginThrottle.MaxFailuresPerAccount);
        Assert.Equal(HttpStatusCode.TooManyRequests, await StatusAsync(Home, Admin, "one-more"));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));

        // Not without limit, otherwise the right password could be found by
        // trying them all until one passes.
        var checks = _hasher.Checks;
        for (var i = 1; i < LoginThrottle.MaxRefusalsPerAccount; i++)
        {
            Assert.Equal(HttpStatusCode.TooManyRequests, await StatusAsync(Home, Admin, $"flood-{i}"));
        }
        Assert.Equal(HttpStatusCode.TooManyRequests, await StatusAsync(Home, Admin, AdminPassword));
        Assert.Equal(checks, _hasher.Checks);
        _time.Advance(LoginThrottle.Window);
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
    }

    [Fact]
    public async Task A_phone_that_only_syncs_in_the_background_is_already_signed_in()
    {
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
        // Android runs the task every 30 minutes at best.
        _time.Advance(TimeSpan.FromMinutes(75));
        await GuessAsync(Home, Admin, LoginThrottle.MaxFailuresPerAccount);
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
    }

    [Fact]
    public async Task A_blocked_client_does_not_fill_the_log()
    {
        List<string> Messages() => _log.Entries.Select(e => e.Message).Where(m => m.Contains(Home) || m.Contains("Basic")).ToList();
        await GuessAsync(Home, Admin, LoginThrottle.MaxFailuresPerAccount);
        for (var i = 0; i < 20; i++) await StatusAsync(Home, Admin, $"more-{i}");
        Assert.Contains($"from {Home}", Assert.Single(Messages()));

        _time.Advance(LoginThrottle.Window);
        await GuessAsync(Home, Admin, LoginThrottle.MaxFailuresPerAccount);
        for (var i = 0; i < 20; i++) await StatusAsync(Home, Admin, $"more-{i}");
        Assert.Equal(2, Messages().Count);
    }

    [Fact]
    public async Task A_device_with_an_old_password_does_not_lock_the_account()
    {
        var before = _hasher.Checks;
        for (var i = 0; i < 3 * LoginThrottle.MaxFailuresPerAccount; i++)
        {
            Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync(Home, Admin, "old-password"));
        }
        Assert.Equal(1, _hasher.Checks - before);
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
    }

    [Fact]
    public async Task Parallel_guesses_do_not_escape_the_limit()
    {
        var before = _hasher.Checks;
        var statuses = await Task.WhenAll(Enumerable.Range(0, 100)
            .Select(i => Task.Run(() => StatusAsync(Home, Admin, $"guess-{i}"))));
        Assert.Equal(LoginThrottle.MaxFailuresPerAccount, _hasher.Checks - before);
        Assert.Equal(LoginThrottle.MaxFailuresPerAccount, statuses.Count(s => s == HttpStatusCode.Unauthorized));
        Assert.Equal(100 - LoginThrottle.MaxFailuresPerAccount,
            statuses.Count(s => s == HttpStatusCode.TooManyRequests));
    }

    [Fact]
    public async Task The_password_is_hashed_once_for_a_whole_synchronization()
    {
        var before = _hasher.Checks;
        var statuses = await Task.WhenAll(Enumerable.Range(0, 60)
            .Select(_ => Task.Run(() => StatusAsync(Home, Admin, AdminPassword))));
        Assert.All(statuses, s => Assert.Equal(HttpStatusCode.OK, s));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, Admin, AdminPassword));
        // Requests that arrive at the very end of the first check may start
        // another one, but never one for each request.
        Assert.InRange(_hasher.Checks - before, 1, 3);
    }

    [Fact]
    public async Task An_unknown_account_costs_the_same_work_and_is_locked_like_the_others()
    {
        var before = _hasher.Checks;
        await GuessAsync(Home, "nobody", LoginThrottle.MaxFailuresPerAccount);
        Assert.Equal(before + LoginThrottle.MaxFailuresPerAccount, _hasher.Checks);
        Assert.Equal(HttpStatusCode.TooManyRequests, await StatusAsync(Home, "nobody", "one-more"));
    }

    [Theory]
    [InlineData("a/b")]
    [InlineData("nul\0byte")]
    [InlineData("é")]
    [InlineData(" ")]
    public async Task Impossible_names_are_refused_without_any_work(string name)
    {
        var before = _hasher.Checks;
        await GuessAsync(Home, name, LoginThrottle.MaxFailuresPerAccount + 1);
        Assert.Equal(before, _hasher.Checks);
    }

    [Fact]
    public async Task Malformed_credentials_are_refused()
    {
        using var client = _server.ClientFrom(Home);
        foreach (var header in new[] { "Basic", "Basic ###", "Basic YWRtaW4=", "Bearer abc" })
        {
            client.DefaultRequestHeaders.Remove("Authorization");
            client.DefaultRequestHeaders.TryAddWithoutValidation("Authorization", header);
            Assert.Equal(HttpStatusCode.Unauthorized, (await client.GetAsync("/api/me")).StatusCode);
        }
    }

    [Fact]
    public async Task An_old_password_is_refused_at_once_even_if_it_was_just_used()
    {
        await CreateUserAsync("alice", "alice-password");
        using var admin = _server.ClientFrom("192.0.2.1", Admin, AdminPassword);

        // Changed by the user.
        using var alice = _server.ClientFrom(Home, "alice", "alice-password");
        Assert.Equal(HttpStatusCode.OK, (await alice.GetAsync("/api/me")).StatusCode);
        var change = await alice.PutAsJsonAsync("/api/me/password",
            new { currentPassword = "alice-password", newPassword = "second-password" });
        Assert.Equal(HttpStatusCode.NoContent, change.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await alice.GetAsync("/api/me")).StatusCode);
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, "alice", "second-password"));

        // Reset by the administrator, to a password that was refused before.
        Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync(Home, "alice", "third-password"));
        var reset = await admin.PutAsJsonAsync("/api/admin/users/alice/password", new { password = "third-password" });
        Assert.Equal(HttpStatusCode.NoContent, reset.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync(Home, "alice", "second-password"));
        Assert.Equal(HttpStatusCode.OK, await StatusAsync(Home, "alice", "third-password"));

        // Deleted account.
        Assert.Equal(HttpStatusCode.NoContent, (await admin.DeleteAsync("/api/admin/users/alice")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, await StatusAsync(Home, "alice", "third-password"));
    }
}

public class LoginThrottleTests
{
    private const string Client = "198.51.100.7";
    private readonly ManualTime _time = new();
    private readonly LoginThrottle _throttle;

    public LoginThrottleTests() => _throttle = new LoginThrottle(_time);

    private void FailOnManyNames()
    {
        for (var i = 0; i < LoginThrottle.MaxFailuresPerClient; i++) Assert.Null(_throttle.TryStart(Client, $"name{i}"));
    }

    [Fact]
    public void Trying_many_names_blocks_the_client_for_new_accounts()
    {
        FailOnManyNames();
        Assert.Equal(LoginThrottle.Window, _throttle.TryStart(Client, "another"));
        Assert.Null(_throttle.TryStart("203.0.113.9", "another"));
        _time.Advance(LoginThrottle.Window);
        Assert.Null(_throttle.TryStart(Client, "another"));
    }

    [Fact]
    public void Trying_many_names_does_not_block_an_account_known_at_this_address()
    {
        Assert.Null(_throttle.TryStart(Client, "alice"));
        _throttle.Succeeded(Client, "alice");
        _time.Advance(TimeSpan.FromDays(20));

        FailOnManyNames();
        for (var i = 0; i < LoginThrottle.MaxFailuresPerAccount; i++) Assert.Null(_throttle.TryStart(Client, "alice"));
        Assert.NotNull(_throttle.TryStart(Client, "alice"));

        _time.Advance(TimeSpan.FromDays(11));
        FailOnManyNames();
        Assert.NotNull(_throttle.TryStart(Client, "alice"));
    }

    [Fact]
    public void A_right_password_clears_the_failures_of_the_account_only()
    {
        for (var i = 0; i < 9; i++) _throttle.TryStart(Client, "alice");
        Assert.Null(_throttle.TryStart(Client, "alice"));
        _throttle.Succeeded(Client, "alice");
        for (var i = 0; i < LoginThrottle.MaxFailuresPerAccount; i++) Assert.Null(_throttle.TryStart(Client, "alice"));
        Assert.NotNull(_throttle.TryStart(Client, "alice"));

        // 19 failures are counted for the client: signing in to an own account
        // does not give new attempts on the others.
        for (var i = 19; i < LoginThrottle.MaxFailuresPerClient; i++) Assert.Null(_throttle.TryStart(Client, $"name{i}"));
        Assert.NotNull(_throttle.TryStart(Client, "another"));
    }

    [Fact]
    public void An_attempt_that_could_not_be_checked_is_not_a_failure()
    {
        for (var i = 0; i < 2 * LoginThrottle.MaxFailuresPerClient; i++)
        {
            Assert.Null(_throttle.TryStart(Client, "alice"));
            _throttle.Cancelled(Client, "alice");
        }
    }
}
