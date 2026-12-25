using System.Data;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using TimeFix.Server.Data;

namespace TimeFix.Server.Users;

public class UserValidationException(string message) : Exception(message);

public class UserExistsException(string username) : Exception($"User '{username}' already exists.");

public enum DeleteUserResult { Deleted, NotFound, LastAdministrator }

public partial class UserService(
    TimeFixDbContext db, IPasswordHasher<User> hasher, IConfiguration config, IHostEnvironment environment)
{
    public const int MinPasswordLength = 8;

    /// <summary>Passwords printed in the documentation of this public project.</summary>
    private static readonly string[] PublishedPasswords = ["change-me-please", "change-me-too"];

    /// <summary>See appsettings.Development.json.</summary>
    private const string DevelopmentPassword = "admin-dev-password";

    [GeneratedRegex(@"^[a-z0-9][a-z0-9._-]{1,31}\z")]
    private static partial Regex UsernameRegex();

    public static string NormalizeUsername(string username) => username.Trim().ToLowerInvariant();

    /// <param name="username">Already normalized.</param>
    public static bool IsValidUsername(string username) => UsernameRegex().IsMatch(username);

    public static void ValidateUsername(string username)
    {
        if (!IsValidUsername(username))
        {
            throw new UserValidationException(
                "Username must be 2-32 characters: lower-case letters, digits, '.', '_' or '-'.");
        }
    }

    public void ValidatePassword(string password)
    {
        if (string.IsNullOrEmpty(password) || password.Length < MinPasswordLength)
        {
            throw new UserValidationException($"Password must be at least {MinPasswordLength} characters.");
        }
        if (IsPublished(password))
        {
            throw new UserValidationException("This password is an example that everybody can read. Choose another one.");
        }
    }

    private bool IsPublished(string password) => PublishedPasswords.Contains(password) ||
        (password == DevelopmentPassword && !environment.IsDevelopment());

    public Task<User?> FindAsync(string username) =>
        db.Users.FirstOrDefaultAsync(u => u.Username == NormalizeUsername(username));

    /// <summary>Creates a user with a default calendar.</summary>
    public async Task<User> CreateAsync(string username, string password, bool isAdmin)
    {
        username = NormalizeUsername(username);
        ValidateUsername(username);
        ValidatePassword(password);
        if (await db.Users.AnyAsync(u => u.Username == username)) throw new UserExistsException(username);

        var user = new User { Username = username, PasswordHash = "", IsAdmin = isAdmin };
        user.PasswordHash = hasher.HashPassword(user, password);
        user.Calendars.Add(new Calendar
        {
            Slug = "default",
            DisplayName = config["DefaultCalendarName"] ?? "Personnel",
            Color = "#039BE5",
        });
        db.Users.Add(user);
        try
        {
            await db.SaveChangesAsync();
        }
        catch (DbUpdateException e) when (DatabaseSetup.IsUniqueViolation(e))
        {
            // The same account was created by a parallel request.
            db.ChangeTracker.Clear();
            throw new UserExistsException(username);
        }
        return user;
    }

    /// <summary>Deletes a user and their calendars, unless no administrator would be left.</summary>
    public async Task<DeleteUserResult> DeleteAsync(string username)
    {
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                // Two administrators who delete each other at the same moment
                // would both see another one. Serializable transactions make one
                // of them fail, and the next attempt sees the real state.
                await using var transaction = await db.Database.BeginTransactionAsync(IsolationLevel.Serializable);
                var user = await db.Users.AsNoTracking()
                    .FirstOrDefaultAsync(u => u.Username == NormalizeUsername(username));
                if (user is null) return DeleteUserResult.NotFound;
                if (user.IsAdmin && !await db.Users.AnyAsync(u => u.IsAdmin && u.Id != user.Id))
                {
                    return DeleteUserResult.LastAdministrator;
                }
                await db.Users.Where(u => u.Id == user.Id).ExecuteDeleteAsync();
                await transaction.CommitAsync();
                return DeleteUserResult.Deleted;
            }
            catch (Exception e) when (attempt < 8 && DatabaseSetup.IsSerializationFailure(e))
            {
                // It fails again as long as the other one is being saved: from
                // about 30 ms to 2 s.
                await Task.Delay(Random.Shared.Next(10, 20) << attempt);
            }
        }
    }

    public async Task SetPasswordAsync(User user, string password)
    {
        ValidatePassword(password);
        user.PasswordHash = hasher.HashPassword(user, password);
        await db.SaveChangesAsync();
    }

    /// <summary>
    /// Gives the account a random password, for an administrator who lost
    /// theirs. Null when the account does not exist.
    /// </summary>
    public async Task<string?> ResetPasswordAsync(string username)
    {
        var user = await FindAsync(username);
        if (user is null) return null;
        var password = RandomNumberGenerator.GetHexString(20, lowercase: true);
        await SetPasswordAsync(user, password);
        return password;
    }

    /// <summary>
    /// False when <paramref name="user"/> is null, after the same work as for an
    /// existing account: the time to answer must not reveal which names exist.
    /// </summary>
    public bool VerifyPassword(User? user, string password)
    {
        user ??= _nobody ??= new User
        {
            Username = "",
            PasswordHash = hasher.HashPassword(null!, RandomNumberGenerator.GetHexString(32)),
        };
        var result = hasher.VerifyHashedPassword(user, user.PasswordHash, password);
        return result != PasswordVerificationResult.Failed;
    }

    /// <summary>Hashed once, with the same cost as the real accounts.</summary>
    private static User? _nobody;

    /// <summary>
    /// Creates the administrator given in the configuration when there is none.
    /// The configuration is not used afterwards: restarting the server must not
    /// undo a password that was changed with the API.
    /// </summary>
    public async Task BootstrapAdminAsync(ILogger logger)
    {
        var username = NormalizeUsername(config["Admin:Username"] ?? "");
        var password = config["Admin:Password"] ?? "";
        var isConfigured = username.Length > 0 && password.Length > 0;
        if (await db.Users.AnyAsync(u => u.IsAdmin))
        {
            if (isConfigured) await CompareAdminPasswordAsync(username, password, logger);
            return;
        }
        if (!isConfigured)
        {
            logger.LogWarning(
                "No administrator exists. Set Admin__Username and Admin__Password to create the first one.");
            return;
        }
        try
        {
            await CreateAsync(username, password, isAdmin: true);
        }
        catch (UserExistsException)
        {
            logger.LogError(
                "No administrator exists, and '{Username}' is an account without administration rights. " +
                "Set another Admin__Username to create an administrator.", username);
            return;
        }
        catch (UserValidationException e)
        {
            throw new InvalidOperationException($"Admin__Username or Admin__Password is not usable. {e.Message}", e);
        }
        logger.LogInformation("Created administrator '{Username}'.", username);
    }

    /// <summary>Tells an operator who edited the configuration that it changed nothing.</summary>
    private async Task CompareAdminPasswordAsync(string username, string password, ILogger logger)
    {
        var user = await FindAsync(username);
        if (user is null) return;
        if (!VerifyPassword(user, password))
        {
            logger.LogWarning(
                "Admin__Password is not the password of '{Username}'. It is only used to create the account: " +
                "to change the password, use PUT /api/me/password.", username);
        }
        else if (IsPublished(password))
        {
            logger.LogCritical(
                "The password of '{Username}' is an example that everybody can read. " +
                "Change it now with PUT /api/me/password.", username);
        }
    }
}
