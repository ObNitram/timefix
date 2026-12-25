using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Internal;
using Microsoft.Extensions.Logging;
using TimeFix.Server.Data;

namespace TimeFix.Server.Tests;

/// <summary>A clock moved by the test.</summary>
public sealed class ManualTime : TimeProvider
{
    private DateTimeOffset _now = new(2026, 3, 1, 12, 0, 0, TimeSpan.Zero);

    public override DateTimeOffset GetUtcNow() => _now;
    public override long GetTimestamp() => _now.Ticks;
    public override long TimestampFrequency => TimeSpan.TicksPerSecond;

    public void Advance(TimeSpan delay) => _now += delay;

#pragma warning disable CS0618 // The memory cache has no other way to take a clock.
    public MemoryCacheOptions CacheOptions() => new() { Clock = new Clock(this), ExpirationScanFrequency = TimeSpan.Zero };

    private sealed class Clock(ManualTime time) : ISystemClock
    {
        public DateTimeOffset UtcNow => time.GetUtcNow();
    }
#pragma warning restore CS0618
}

/// <summary>The real password hasher, counting how many passwords are checked.</summary>
public sealed class CountingHasher : IPasswordHasher<User>
{
    private readonly PasswordHasher<User> _inner = new();
    private int _checks;

    public int Checks => _checks;

    public string HashPassword(User user, string password) => _inner.HashPassword(user, password);

    public PasswordVerificationResult VerifyHashedPassword(User user, string hashedPassword, string providedPassword)
    {
        Interlocked.Increment(ref _checks);
        return _inner.VerifyHashedPassword(user, hashedPassword, providedPassword);
    }
}

/// <summary>Collects what the server logs.</summary>
public sealed class LogCollector : ILoggerProvider, ILogger
{
    public ConcurrentQueue<(LogLevel Level, string Message)> Entries { get; } = [];

    public ILogger CreateLogger(string categoryName) => this;
    public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
    public bool IsEnabled(LogLevel logLevel) => true;
    public void Dispose() { }

    public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
        Func<TState, Exception?, string> formatter) => Entries.Enqueue((logLevel, formatter(state, exception)));
}

public static class SecurityTestHelpers
{
    private const string AddressHeader = "X-Test-Address";

    /// <summary>
    /// The same server with other settings and services. The in-memory server
    /// has no network: the address of a client is the one given to
    /// <see cref="ClientFrom"/>.
    /// </summary>
    public static WebApplicationFactory<Program> With(this WebApplicationFactory<Program> factory,
        Action<IServiceCollection>? services = null, params (string Key, string Value)[] settings) =>
        factory.WithWebHostBuilder(builder =>
        {
            foreach (var (key, value) in settings) builder.UseSetting(key, value);
            builder.ConfigureTestServices(s =>
            {
                s.AddSingleton<IStartupFilter, TestAddresses>();
                services?.Invoke(s);
            });
        });

    public static HttpClient ClientFrom(this WebApplicationFactory<Program> factory, string? address,
        string? user = null, string? password = null)
    {
        var client = factory.CreateClient(new WebApplicationFactoryClientOptions { AllowAutoRedirect = false });
        if (address is not null) client.DefaultRequestHeaders.Add(AddressHeader, address);
        if (user is not null) client.DefaultRequestHeaders.Authorization = Basic($"{user}:{password}");
        return client;
    }

    public static AuthenticationHeaderValue Basic(string credentials) =>
        new("Basic", Convert.ToBase64String(Encoding.UTF8.GetBytes(credentials)));

    /// <summary>Status of <c>GET /api/me</c> with these credentials.</summary>
    public static async Task<HttpResponseMessage> SignInAsync(this WebApplicationFactory<Program> factory,
        string? address, string user, string password)
    {
        using var client = factory.ClientFrom(address, user, password);
        return await client.GetAsync("/api/me");
    }

    private sealed class TestAddresses : IStartupFilter
    {
        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app =>
        {
            app.Use((context, proceed) =>
            {
                if (context.Request.Headers.TryGetValue(AddressHeader, out var address))
                {
                    context.Connection.RemoteIpAddress = IPAddress.Parse(address!);
                }
                return proceed(context);
            });
            next(app);
        };
    }
}
