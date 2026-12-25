using System.Net;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Npgsql;
using TimeFix.Server.Data;

namespace TimeFix.Server.Tests;

/// <summary>Start of the server on an SQLite file left by a server that was killed.</summary>
public class SqliteStartTests : IDisposable
{
    private const string Lock = """
        CREATE TABLE IF NOT EXISTS "__EFMigrationsLock" ("Id" INTEGER NOT NULL PRIMARY KEY, "Timestamp" TEXT NOT NULL);
        INSERT INTO "__EFMigrationsLock" VALUES (1, '2026-01-01 00:00:00');
        """;

    private readonly string _path = Path.Combine(Path.GetTempPath(), $"timefix-start-{Guid.NewGuid():N}.db");
    private readonly LogCollector _log = new();

    public void Dispose() => File.Delete(_path);

    private string ConnectionString => $"Data Source={_path};Pooling=False";

    private async Task StartAsync()
    {
        await using var server = new WebApplicationFactory<Program>().WithWebHostBuilder(b =>
        {
            b.UseEnvironment("Testing");
            b.UseSetting("Database:Provider", "Sqlite");
            b.UseSetting("Database:ConnectionString", ConnectionString);
            b.ConfigureTestServices(s => s.AddSingleton<ILoggerProvider>(_log));
        });
        // A start that waits for the lock never ends.
        var health = await Task.Run(() => server.CreateClient().GetAsync("/health")).WaitAsync(TimeSpan.FromSeconds(30));
        Assert.Equal(HttpStatusCode.OK, health.StatusCode);
    }

    [Fact]
    public async Task Readers_and_writers_do_not_wait_for_each_other()
    {
        await StartAsync();
        Assert.Equal("wal", Execute("PRAGMA journal_mode"));

        // Also in a file created by a version that forgot it.
        Assert.Equal("delete", Execute("PRAGMA journal_mode = 'delete'"));
        await StartAsync();
        Assert.Equal("wal", Execute("PRAGMA journal_mode"));
    }

    private object? Execute(string sql)
    {
        using var connection = new SqliteConnection(ConnectionString);
        connection.Open();
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        return command.ExecuteScalar();
    }

    [Fact]
    public async Task A_lock_left_on_an_up_to_date_database_does_not_block_the_start()
    {
        await StartAsync();
        Execute(Lock);
        await StartAsync();
        // Without anything to migrate, the lock is not even touched: a server
        // killed during an ordinary start leaves none.
        Assert.Equal(1L, Execute("""SELECT COUNT(*) FROM "__EFMigrationsLock" """));
    }

    [Fact]
    public async Task A_lock_left_by_an_interrupted_migration_is_released()
    {
        Execute(Lock);
        await StartAsync();
        Assert.Contains(_log.Entries, e => e.Level == LogLevel.Warning && e.Message.Contains("migration"));
        await using var db = new SqliteTimeFixDbContext(
            new DbContextOptionsBuilder<SqliteTimeFixDbContext>().UseSqlite(ConnectionString).Options);
        Assert.Empty(await db.Database.GetPendingMigrationsAsync());
    }
}

public class DatabaseSettingsTests
{
    private static string? ConnectionString(params (string Key, string Value)[] settings)
    {
        var config = new ConfigurationBuilder()
            .AddInMemoryCollection(settings.Select(s => KeyValuePair.Create(s.Key, (string?)s.Value))).Build();
        using var services = new ServiceCollection().AddTimeFixDatabase(config).BuildServiceProvider();
        using var scope = services.CreateScope();
        return scope.ServiceProvider.GetRequiredService<TimeFixDbContext>().Database.GetConnectionString();
    }

    [Theory]
    [InlineData("aB3;xZ9!")]
    [InlineData("\"quoted'")]
    [InlineData("p;SslMode=Disable")]
    public void The_postgres_password_can_contain_any_character(string password)
    {
        var result = new NpgsqlConnectionStringBuilder(ConnectionString(
            ("Database:Provider", "Postgres"),
            ("Database:ConnectionString", "Host=db;Database=timefix;Username=timefix"),
            ("Database:Password", password)));
        Assert.Equal(password, result.Password);
        Assert.Equal("db", result.Host);
        Assert.Equal("timefix", result.Username);
        Assert.Equal(new NpgsqlConnectionStringBuilder().SslMode, result.SslMode);
    }

    [Fact]
    public void The_postgres_password_can_be_in_the_connection_string() =>
        Assert.Equal("secret", new NpgsqlConnectionStringBuilder(ConnectionString(
            ("Database:Provider", "Postgres"),
            ("Database:ConnectionString", "Host=db;Username=timefix;Password=secret"))).Password);
}
