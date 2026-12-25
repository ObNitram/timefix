using System.Net;
using System.Net.Http.Json;
using System.Text;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using TimeFix.Server.Api;
using TimeFix.Server.Data;
using TimeFix.Server.Users;

namespace TimeFix.Server.Tests;

public class AccountTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly HttpClient _admin;

    public AccountTests() => _admin = _factory.AdminClient();

    public void Dispose() => _factory.Dispose();

    [Theory]
    [InlineData("/", HttpStatusCode.OK)]
    [InlineData("/api/me", HttpStatusCode.Unauthorized)]
    [InlineData("/dav/", HttpStatusCode.Unauthorized)]
    public async Task Browsers_must_not_guess_the_type_of_an_answer(string path, HttpStatusCode status)
    {
        using var client = _factory.CreateClient();
        var response = await client.GetAsync(path);
        Assert.Equal(status, response.StatusCode);
        Assert.Equal("nosniff", response.Headers.GetValues("X-Content-Type-Options").Single());
    }

    [Fact]
    public async Task Admin_manages_users()
    {
        var create = await _admin.PostAsJsonAsync("/api/admin/users",
            new { username = "Alice", password = "alice-password" });
        Assert.Equal(HttpStatusCode.Created, create.StatusCode);
        var dto = await create.Content.ReadFromJsonAsync<UserDto>();
        Assert.Equal("alice", dto!.Username);
        Assert.Equal(1, dto.CalendarCount);

        var duplicate = await _admin.PostAsJsonAsync("/api/admin/users", new { username = "alice", password = "another-pw" });
        Assert.Equal(HttpStatusCode.Conflict, duplicate.StatusCode);
        var invalidName = await _admin.PostAsJsonAsync("/api/admin/users", new { username = "a/b", password = "password1" });
        Assert.Equal(HttpStatusCode.BadRequest, invalidName.StatusCode);
        var shortPassword = await _admin.PostAsJsonAsync("/api/admin/users", new { username = "carol", password = "short" });
        Assert.Equal(HttpStatusCode.BadRequest, shortPassword.StatusCode);

        var list = await _admin.GetFromJsonAsync<List<UserDto>>("/api/admin/users");
        Assert.Equal(["admin", "alice"], list!.Select(u => u.Username));

        var reset = await _admin.PutAsJsonAsync("/api/admin/users/alice/password", new { password = "new-alice-pw" });
        Assert.Equal(HttpStatusCode.NoContent, reset.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await _factory.ClientFor("alice", "alice-password").GetAsync("/api/me")).StatusCode);
        var alice = _factory.ClientFor("alice", "new-alice-pw");
        var me = await alice.GetFromJsonAsync<MeDto>("/api/me");
        Assert.Equal("/dav/calendars/alice/", me!.CalendarHomeUrl);
        Assert.False(me.IsAdmin);

        Assert.Equal(HttpStatusCode.Forbidden, (await alice.GetAsync("/api/admin/users")).StatusCode);

        Assert.Equal(HttpStatusCode.NoContent, (await _admin.DeleteAsync("/api/admin/users/alice")).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, (await _admin.DeleteAsync("/api/admin/users/admin")).StatusCode);
    }

    [Fact]
    public async Task Users_change_their_own_password()
    {
        var wrong = await _admin.PutAsJsonAsync("/api/me/password",
            new { currentPassword = "wrong", newPassword = "brand-new-password" });
        Assert.Equal(HttpStatusCode.Forbidden, wrong.StatusCode);
        var ok = await _admin.PutAsJsonAsync("/api/me/password",
            new { currentPassword = TimeFixFactory.AdminPassword, newPassword = "brand-new-password" });
        Assert.Equal(HttpStatusCode.NoContent, ok.StatusCode);
        Assert.Equal(HttpStatusCode.OK,
            (await _factory.ClientFor("admin", "brand-new-password").GetAsync("/api/me")).StatusCode);
    }
    [Theory]
    [InlineData("POST", "/api/admin/users", """{"password":"some-password"}""")]
    [InlineData("POST", "/api/admin/users", """{"username":null,"password":"some-password"}""")]
    [InlineData("POST", "/api/admin/users", """{"username":"bob"}""")]
    [InlineData("POST", "/api/admin/users", """{"username":"bob","password":null}""")]
    [InlineData("POST", "/api/admin/users", """{"username":"","password":"some-password"}""")]
    [InlineData("POST", "/api/admin/users", "null")]
    [InlineData("POST", "/api/admin/users", "{")]
    [InlineData("PUT", "/api/admin/users/admin/password", "{}")]
    [InlineData("PUT", "/api/admin/users/admin/password", """{"password":null}""")]
    [InlineData("PUT", "/api/me/password", """{"newPassword":"some-password"}""")]
    [InlineData("PUT", "/api/me/password", """{"currentPassword":null,"newPassword":"some-password"}""")]
    [InlineData("PUT", "/api/me/password", """{"currentPassword":"admin-password"}""")]
    [InlineData("PUT", "/api/me/password", """{"currentPassword":"admin-password","newPassword":null}""")]
    [InlineData("PUT", "/api/me/password", """{"currentPassword":"admin-password","newPassword":"short"}""")]
    public async Task Incomplete_requests_are_refused(string method, string path, string body)
    {
        var request = new HttpRequestMessage(new HttpMethod(method), path)
        {
            Content = new StringContent(body, Encoding.UTF8, "application/json"),
        };
        Assert.Equal(HttpStatusCode.BadRequest, (await _admin.SendAsync(request)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await _admin.GetAsync("/api/me")).StatusCode);
    }

    [Fact]
    public async Task Creating_the_same_account_twice_at_once_is_a_conflict()
    {
        for (var round = 0; round < 3; round++)
        {
            var body = new { username = $"user{round}", password = "some-password" };
            var statuses = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => Task.Run(async () =>
                (await _admin.PostAsJsonAsync("/api/admin/users", body)).StatusCode)));
            Assert.Single(statuses, s => s == HttpStatusCode.Created);
            Assert.Equal(7, statuses.Count(s => s == HttpStatusCode.Conflict));
        }
    }

    [Fact]
    public async Task Deleting_the_same_account_twice_at_once_is_not_an_error()
    {
        for (var round = 0; round < 3; round++)
        {
            await _admin.PostAsJsonAsync("/api/admin/users", new { username = "bob", password = "some-password" });
            var statuses = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => Task.Run(async () =>
                (await _admin.DeleteAsync("/api/admin/users/bob")).StatusCode)));
            Assert.Single(statuses, s => s == HttpStatusCode.NoContent);
            Assert.Equal(7, statuses.Count(s => s == HttpStatusCode.NotFound));
        }
    }

    [Fact]
    public async Task Administrators_who_delete_each_other_at_once_leave_one()
    {
        // Called directly: requests would be spread too much for the race.
        for (var round = 0; round < 10; round++)
        {
            using var scopes = _factory.Services.CreateScope();
            var users = scopes.ServiceProvider.GetRequiredService<UserService>();
            var db = scopes.ServiceProvider.GetRequiredService<TimeFixDbContext>();
            if (await users.FindAsync("admin2") is null) await users.CreateAsync("admin2", "some-password", isAdmin: true);
            if (await users.FindAsync("admin") is null) await users.CreateAsync("admin", "some-password", isAdmin: true);

            using var ready = new Barrier(2);
            var results = await Task.WhenAll(new[] { "admin", "admin2" }.Select(name => Task.Run(async () =>
            {
                using var scope = _factory.Services.CreateScope();
                var service = scope.ServiceProvider.GetRequiredService<UserService>();
                ready.SignalAndWait();
                return await service.DeleteAsync(name);
            })));
            Assert.Equal([DeleteUserResult.Deleted, DeleteUserResult.LastAdministrator], results.Order());
            Assert.Equal(1, await db.Users.CountAsync(u => u.IsAdmin));
        }
    }

    [Fact]
    public async Task A_lost_password_is_replaced_by_a_random_one()
    {
        using var scope = _factory.Services.CreateScope();
        var users = scope.ServiceProvider.GetRequiredService<UserService>();
        Assert.Null(await users.ResetPasswordAsync("nobody"));
        var password = await users.ResetPasswordAsync("Admin");
        Assert.Equal(HttpStatusCode.OK, (await _factory.ClientFor("admin", password!).GetAsync("/api/me")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await _admin.GetAsync("/api/me")).StatusCode);
    }

    [Theory]
    [InlineData("change-me-please")]
    [InlineData("change-me-too")]
    [InlineData("admin-dev-password")]
    public async Task Example_passwords_are_refused(string password)
    {
        var create = await _admin.PostAsJsonAsync("/api/admin/users", new { username = "bob", password });
        Assert.Equal(HttpStatusCode.BadRequest, create.StatusCode);
        var change = await _admin.PutAsJsonAsync("/api/me/password",
            new { currentPassword = TimeFixFactory.AdminPassword, newPassword = password });
        Assert.Equal(HttpStatusCode.BadRequest, change.StatusCode);
    }
}

/// <summary>Creation of the first administrator from the configuration.</summary>
public class FirstAdministratorTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();
    private readonly LogCollector _log = new();

    public void Dispose() => _factory.Dispose();

    private WebApplicationFactory<Program> Server(string username, string password) => _factory.With(
        s => s.AddSingleton<ILoggerProvider>(_log), ("Admin:Username", username), ("Admin:Password", password));

    [Theory]
    [InlineData("change-me-please")]
    [InlineData("admin-dev-password")]
    [InlineData("short")]
    public void The_server_does_not_start_with_an_example_or_a_short_password(string password)
    {
        using var server = Server("admin", password);
        var error = Assert.Throws<InvalidOperationException>(() => server.CreateClient());
        Assert.Contains("Admin__Password", error.Message);
    }

    [Fact]
    public async Task The_development_password_works_in_development()
    {
        using var server = Server("admin", "admin-dev-password").WithWebHostBuilder(b => b.UseEnvironment("Development"));
        Assert.Equal(HttpStatusCode.OK, (await server.SignInAsync(null, "admin", "admin-dev-password")).StatusCode);
    }

    [Fact]
    public async Task Changing_the_configuration_later_changes_nothing_and_is_reported()
    {
        using (var first = Server("admin", "first-password"))
        {
            Assert.Equal(HttpStatusCode.OK, (await first.SignInAsync(null, "admin", "first-password")).StatusCode);
        }
        using (var same = Server("admin", "first-password")) same.CreateClient();
        Assert.DoesNotContain(_log.Entries, e => e.Message.Contains("/api/me/password"));

        using var second = Server("admin", "second-password");
        Assert.Equal(HttpStatusCode.OK, (await second.SignInAsync(null, "admin", "first-password")).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await second.SignInAsync(null, "admin", "second-password")).StatusCode);
        Assert.Contains(_log.Entries, e => e.Level == LogLevel.Warning && e.Message.Contains("/api/me/password"));
    }

    [Fact]
    public async Task An_example_password_already_in_use_is_reported()
    {
        using (var first = Server("admin", "first-password"))
        {
            using var scope = first.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<TimeFixDbContext>();
            var admin = await db.Users.SingleAsync();
            admin.PasswordHash = new PasswordHasher<User>().HashPassword(admin, "change-me-please");
            await db.SaveChangesAsync();
        }
        // The server starts, otherwise the password could not be changed.
        using var second = Server("admin", "change-me-please");
        Assert.Equal(HttpStatusCode.OK, (await second.SignInAsync(null, "admin", "change-me-please")).StatusCode);
        Assert.Contains(_log.Entries, e => e.Level == LogLevel.Critical && e.Message.Contains("/api/me/password"));
    }

    [Fact]
    public async Task An_administrator_is_created_when_none_is_left()
    {
        using (var first = Server("admin", "first-password"))
        {
            using var scope = first.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<TimeFixDbContext>();
            await db.Users.ExecuteUpdateAsync(s => s.SetProperty(u => u.IsAdmin, false));
        }

        // The name is taken by an account that must not become administrator.
        using (var taken = Server("admin", "second-password"))
        {
            using var admin = taken.ClientFrom(null, "admin", "first-password");
            Assert.Equal(HttpStatusCode.Forbidden, (await admin.GetAsync("/api/admin/users")).StatusCode);
            Assert.Contains(_log.Entries, e => e.Level == LogLevel.Error && e.Message.Contains("Admin__Username"));
        }

        using var second = Server("admin2", "second-password");
        using var admin2 = second.ClientFrom(null, "admin2", "second-password");
        Assert.Equal(HttpStatusCode.OK, (await admin2.GetAsync("/api/admin/users")).StatusCode);
    }
}

public class BruteForceTests : IDisposable
{
    private readonly TimeFixFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task Repeated_failures_lock_the_client_out()
    {
        for (var i = 0; i < 10; i++)
        {
            var wrong = _factory.ClientFor("admin", $"guess-{i}");
            Assert.Equal(HttpStatusCode.Unauthorized, (await wrong.GetAsync("/api/me")).StatusCode);
        }
        // Even the right password is refused while locked out.
        Assert.Equal(HttpStatusCode.TooManyRequests, (await _factory.AdminClient().GetAsync("/api/me")).StatusCode);

        // A spoofed X-Forwarded-For does not escape the lock-out (no reverse proxy configured).
        var spoofed = _factory.AdminClient();
        spoofed.DefaultRequestHeaders.Add("X-Forwarded-For", "203.0.113.7");
        Assert.Equal(HttpStatusCode.TooManyRequests, (await spoofed.GetAsync("/api/me")).StatusCode);
    }
}
