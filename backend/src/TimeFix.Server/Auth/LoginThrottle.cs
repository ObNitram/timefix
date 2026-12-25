namespace TimeFix.Server.Auth;

/// <summary>
/// Stops password guessing. Wrong passwords are counted per account and client,
/// so that nobody can lock the other users of the same address out, and per
/// client over all accounts, against someone who tries a few passwords on many
/// names.
///
/// An attempt is counted before the password is checked and given back when the
/// password is right: counting afterwards would let any number of parallel
/// guesses through.
/// </summary>
public sealed class LoginThrottle(TimeProvider time)
{
    /// <summary>Wrong passwords for one account, from one client.</summary>
    public const int MaxFailuresPerAccount = 10;

    /// <summary>Wrong passwords for all accounts, from one client.</summary>
    public const int MaxFailuresPerClient = 100;

    /// <summary>
    /// Requests refused for one account, from one client. A device that is
    /// already signed in is let through while the account is locked, so a right
    /// guess from the same address would be too: this limit bounds the number of
    /// guesses.
    /// </summary>
    public const int MaxRefusalsPerAccount = 300;

    public static readonly TimeSpan Window = TimeSpan.FromMinutes(5);

    /// <summary>How long a client that signed in to an account stays known for it.</summary>
    private static readonly TimeSpan KnownFor = TimeSpan.FromDays(30);

    private sealed class Counter
    {
        public DateTimeOffset Start;
        public int Failures;
        public int Refusals;
        public bool IsReported;
        public DateTimeOffset? LastSuccess;
    }

    private readonly Lock _lock = new();
    private readonly Dictionary<string, Counter> _clients = [];
    private readonly Dictionary<(string Client, string Username), Counter> _accounts = [];
    private DateTimeOffset _lastCleanUp = time.GetUtcNow();

    /// <summary>
    /// Null when the credentials may be looked at, otherwise the time to wait:
    /// there were so many wrong ones that even a right one is refused.
    /// </summary>
    public TimeSpan? Blocked(string client, string username)
    {
        lock (_lock)
        {
            var now = time.GetUtcNow();
            return _accounts.TryGetValue((client, username), out var account) &&
                   Current(account, now).Refusals >= MaxRefusalsPerAccount
                ? Remaining(account, now)
                : null;
        }
    }

    /// <summary>
    /// Counts an attempt. Null when the password may be checked, otherwise the
    /// time to wait.
    /// </summary>
    public TimeSpan? TryStart(string client, string username)
    {
        lock (_lock)
        {
            var now = time.GetUtcNow();
            CleanUp(now);
            _accounts.TryGetValue((client, username), out var account);
            if (account is not null && Current(account, now).Failures >= MaxFailuresPerAccount)
            {
                account.Refusals++;
                return Remaining(account, now);
            }
            var total = Total(client, now);
            // Guesses on other names do not concern the owner of an account that
            // was already used from this address.
            var known = account?.LastSuccess is { } success && now - success < KnownFor;
            if (total.Failures >= MaxFailuresPerClient && !known) return Remaining(total, now);

            if (account is null) _accounts[(client, username)] = account = new Counter { Start = now };
            account.Failures++;
            total.Failures++;
            return null;
        }
    }

    /// <summary>Counts credentials that are refused without a new check.</summary>
    public void Refused(string client, string username)
    {
        lock (_lock)
        {
            if (_accounts.TryGetValue((client, username), out var account)) Current(account, time.GetUtcNow()).Refusals++;
        }
    }

    /// <summary>The password was right: the account starts again from zero.</summary>
    public void Succeeded(string client, string username)
    {
        lock (_lock)
        {
            var now = time.GetUtcNow();
            GiveBack(client);
            _accounts[(client, username)] = new Counter { Start = now, LastSuccess = now };
        }
    }

    /// <summary>The password could not be checked, for example because the database is down.</summary>
    public void Cancelled(string client, string username)
    {
        lock (_lock)
        {
            GiveBack(client);
            if (_accounts.TryGetValue((client, username), out var account) && account.Failures > 0) account.Failures--;
        }
    }

    /// <summary>
    /// True the first time for each client and window: a blocked client that goes
    /// on must not fill the disk with the log of its requests.
    /// </summary>
    public bool ShouldReport(string client)
    {
        lock (_lock)
        {
            var total = Total(client, time.GetUtcNow());
            if (total.IsReported) return false;
            return total.IsReported = true;
        }
    }

    private Counter Total(string client, DateTimeOffset now)
    {
        if (!_clients.TryGetValue(client, out var total)) _clients[client] = total = new Counter { Start = now };
        return Current(total, now);
    }

    private void GiveBack(string client)
    {
        if (_clients.TryGetValue(client, out var total) && total.Failures > 0) total.Failures--;
    }

    /// <summary>
    /// The window starts at the first failure and is not extended by the next
    /// ones, so that a lock always ends.
    /// </summary>
    private static Counter Current(Counter counter, DateTimeOffset now)
    {
        if (now - counter.Start < Window) return counter;
        counter.Start = now;
        counter.Failures = counter.Refusals = 0;
        counter.IsReported = false;
        return counter;
    }

    private static TimeSpan Remaining(Counter counter, DateTimeOffset now) => counter.Start + Window - now;

    private void CleanUp(DateTimeOffset now)
    {
        if (now - _lastCleanUp < Window) return;
        _lastCleanUp = now;
        foreach (var (key, counter) in _clients)
        {
            if (now - counter.Start >= Window) _clients.Remove(key);
        }
        foreach (var (key, counter) in _accounts)
        {
            var known = counter.LastSuccess is { } success && now - success < KnownFor;
            if (now - counter.Start >= Window && !known) _accounts.Remove(key);
        }
    }
}
