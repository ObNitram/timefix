using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using Npgsql;

namespace TimeFix.Server.Data;

public enum DatabaseProvider { Sqlite, Postgres }

public static class DatabaseSetup
{
    /// <summary>
    /// Registers the DbContext for the provider selected by
    /// <c>Database:Provider</c> (Sqlite | Postgres) and
    /// <c>Database:ConnectionString</c>. The PostgreSQL password can be given
    /// apart in <c>Database:Password</c>: inside a connection string, some
    /// characters (";", quotes) would have to be escaped.
    /// </summary>
    public static IServiceCollection AddTimeFixDatabase(this IServiceCollection services, IConfiguration config)
    {
        var providerName = config["Database:Provider"] ?? "Sqlite";
        if (!Enum.TryParse<DatabaseProvider>(providerName, ignoreCase: true, out var provider))
        {
            throw new InvalidOperationException(
                $"Unknown Database:Provider '{providerName}'. Use 'Sqlite' or 'Postgres'.");
        }

        var connectionString = config["Database:ConnectionString"];
        switch (provider)
        {
            case DatabaseProvider.Sqlite:
                connectionString ??= "Data Source=/data/timefix.db";
                services.AddDbContext<SqliteTimeFixDbContext>(o => o.UseSqlite(connectionString));
                services.AddScoped<TimeFixDbContext>(sp => sp.GetRequiredService<SqliteTimeFixDbContext>());
                break;
            case DatabaseProvider.Postgres:
                if (string.IsNullOrWhiteSpace(connectionString))
                {
                    throw new InvalidOperationException(
                        "Database:ConnectionString is required for PostgreSQL.");
                }
                if (config["Database:Password"] is { Length: > 0 } password)
                {
                    connectionString = new NpgsqlConnectionStringBuilder(connectionString) { Password = password }
                        .ConnectionString;
                }
                services.AddDbContext<PostgresTimeFixDbContext>(o => o.UseNpgsql(connectionString));
                services.AddScoped<TimeFixDbContext>(sp => sp.GetRequiredService<PostgresTimeFixDbContext>());
                break;
        }
        return services;
    }

    /// <summary>Applies pending migrations (creating the SQLite folder if needed).</summary>
    public static async Task MigrateAsync(IServiceProvider services, ILogger logger)
    {
        using var scope = services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<TimeFixDbContext>();
        if (db.Database.IsSqlite())
        {
            var source = new SqliteConnectionStringBuilder(db.Database.GetConnectionString()).DataSource;
            var dir = Path.GetDirectoryName(Path.GetFullPath(source));
            if (!string.IsNullOrEmpty(dir) && source != ":memory:") Directory.CreateDirectory(dir);
        }
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                if (db.Database.IsSqlite())
                {
                    // Readers and writers do not block each other in this mode.
                    // EF Core only sets it on a file that does not exist yet.
                    await db.Database.ExecuteSqlRawAsync("PRAGMA journal_mode = 'wal'");
                    // Most starts have nothing to migrate: they must not take
                    // the lock, which a kill would leave behind.
                    if (!(await db.Database.GetPendingMigrationsAsync()).Any()) return;
                    await ReleaseMigrationLockAsync(db, logger);
                }
                await db.Database.MigrateAsync();
                return;
            }
            catch (Exception e) when (attempt < 10 && db.Database.IsNpgsql())
            {
                // The PostgreSQL container may still be starting.
                logger.LogWarning("Database not ready ({Message}), retrying…", e.Message);
                await Task.Delay(TimeSpan.FromSeconds(3));
            }
        }
    }

    /// <summary>
    /// With SQLite, the migration lock is a row in a table. A server killed
    /// during a migration leaves it there and the next ones would wait for it
    /// forever. Only one server uses the file, so a lock found at start is always
    /// an old one. PostgreSQL has real locks, released with the connection.
    /// </summary>
    private static async Task ReleaseMigrationLockAsync(TimeFixDbContext db, ILogger logger)
    {
        var tables = await db.Database.SqlQueryRaw<int>(
            """SELECT COUNT(*) AS "Value" FROM sqlite_master WHERE type = 'table' AND name = '__EFMigrationsLock'""")
            .SingleAsync();
        if (tables == 0) return;
        if (await db.Database.ExecuteSqlRawAsync("""DELETE FROM "__EFMigrationsLock" """) > 0)
        {
            logger.LogWarning("The server was stopped during a database migration. Starting it again.");
        }
    }

    /// <summary>True when a row with the same key exists, for example created by a parallel request.</summary>
    public static bool IsUniqueViolation(DbUpdateException e) => e.InnerException switch
    {
        PostgresException p => p.SqlState == PostgresErrorCodes.UniqueViolation,
        // SQLITE_CONSTRAINT_UNIQUE
        SqliteException s => s.SqliteExtendedErrorCode == 2067,
        _ => false,
    };

    /// <summary>
    /// True when PostgreSQL gave up a transaction because of a parallel one: it
    /// can be tried again. EF Core may wrap the error.
    /// </summary>
    public static bool IsSerializationFailure(Exception e)
    {
        for (var current = e; current is not null; current = current.InnerException)
        {
            if (current is PostgresException
                { SqlState: PostgresErrorCodes.SerializationFailure or PostgresErrorCodes.DeadlockDetected })
            {
                return true;
            }
        }
        return false;
    }
}
