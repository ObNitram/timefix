using System.Collections.Concurrent;
using System.Security.Cryptography;
using System.Text;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using TimeFix.Server.Data;
using TimeFix.Server.Users;

namespace TimeFix.Server.Auth;

/// <summary>
/// Result of a sign-in: the user, or null when the credentials are wrong or
/// when the client has to wait (<see cref="RetryAfter"/>).
/// </summary>
public record LoginResult(User? User, TimeSpan? RetryAfter = null);

/// <summary>
/// Passwords checked recently, kept in memory because password hashing is
/// deliberately slow and CalDAV clients send their password with every request.
///
/// Entries are bound to the stored hash they were checked against, which is read
/// from the database at each request: changing the password or deleting the
/// account has an immediate effect. They are bound to the client too, otherwise
/// anybody could use them to test passwords without limit. Passwords are only
/// kept as a digest made with a key that never leaves the process.
/// </summary>
public sealed class CheckedPasswords(IMemoryCache cache)
{
    /// <summary>
    /// Well above the time between two background syncs, 30 minutes or more with
    /// the TimeFix application, so that a device that is in use stays signed in
    /// while its account is locked.
    /// </summary>
    private static readonly TimeSpan RightFor = TimeSpan.FromHours(2);

    public record Entry(string? StoredHash, bool IsRight);

    private readonly byte[] _key = RandomNumberGenerator.GetBytes(32);
    private readonly ConcurrentDictionary<string, Lazy<Task<LoginResult>>> _running = [];

    /// <summary>Neither a client key nor a username contains a line break.</summary>
    public string Digest(string client, string username, string password) => Convert.ToHexString(
        HMACSHA256.HashData(_key, Encoding.UTF8.GetBytes($"{client}\n{username}\n{password}")));

    public Entry? Find(string digest) => cache.Get<Entry>((typeof(CheckedPasswords), digest));

    public void Add(string digest, string? storedHash, bool isRight) =>
        cache.Set((typeof(CheckedPasswords), digest), new Entry(storedHash, isRight), isRight
            ? new MemoryCacheEntryOptions { SlidingExpiration = RightFor }
            : new MemoryCacheEntryOptions { AbsoluteExpirationRelativeToNow = LoginThrottle.Window });

    /// <summary>
    /// Runs <paramref name="check"/> once for all the parallel requests that send
    /// the same credentials, as a client does when it starts to synchronize.
    /// </summary>
    public async Task<LoginResult> CheckOnceAsync(string digest, Func<Task<LoginResult>> check)
    {
        var running = _running.GetOrAdd(digest, _ => new Lazy<Task<LoginResult>>(async () =>
        {
            // The other requests must wait for the task, not for its creation.
            await Task.Yield();
            return await check();
        }));
        try
        {
            return await running.Value;
        }
        finally
        {
            _running.TryRemove(KeyValuePair.Create(digest, running));
        }
    }
}

/// <summary>Checks a username and a password sent by a client.</summary>
public class LoginService(TimeFixDbContext db, UserService users, LoginThrottle throttle, CheckedPasswords passwords)
{
    /// <param name="client">See <see cref="ClientAddress.Key(HttpContext)"/>.</param>
    /// <param name="username">Already normalized.</param>
    /// <param name="password">As sent by the client.</param>
    public async Task<LoginResult> SignInAsync(string client, string username, string password)
    {
        // No account can have such a name. Refused here because it must not
        // reach the database nor fill the memory.
        if (!UserService.IsValidUsername(username)) return new LoginResult(null);

        if (throttle.Blocked(client, username) is { } blocked) return new LoginResult(null, blocked);

        var digest = passwords.Digest(client, username, password);
        if (passwords.Find(digest) is { } entry)
        {
            var user = await FindAsync(username);
            if (user?.PasswordHash == entry.StoredHash)
            {
                if (entry.IsRight) return new LoginResult(user);
                // A device that still sends an old password does not guess: it
                // is refused again without being counted as a new failure.
                throttle.Refused(client, username);
                return new LoginResult(null);
            }
        }
        return await passwords.CheckOnceAsync(digest, () => CheckAsync(client, username, password, digest));
    }

    private async Task<LoginResult> CheckAsync(string client, string username, string password, string digest)
    {
        if (throttle.TryStart(client, username) is { } wait) return new LoginResult(null, wait);
        try
        {
            var user = await FindAsync(username);
            var isRight = users.VerifyPassword(user, password);
            passwords.Add(digest, user?.PasswordHash, isRight);
            if (!isRight) return new LoginResult(null);
            throttle.Succeeded(client, username);
            return new LoginResult(user);
        }
        catch
        {
            throttle.Cancelled(client, username);
            throw;
        }
    }

    /// <summary>Not tracked: the rest of the request must not reuse this copy of the account.</summary>
    private Task<User?> FindAsync(string username) =>
        db.Users.AsNoTracking().FirstOrDefaultAsync(u => u.Username == username);
}
