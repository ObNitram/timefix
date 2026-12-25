using System.Net.Http.Headers;
using System.Security.Claims;
using System.Text;
using System.Text.Encodings.Web;
using Microsoft.AspNetCore.Authentication;
using Microsoft.Extensions.Options;
using TimeFix.Server.Users;

namespace TimeFix.Server.Auth;

/// <summary>
/// HTTP Basic authentication (the scheme every CalDAV client supports).
/// Must be served over HTTPS, typically behind a reverse proxy.
///
/// Answers 401 to wrong credentials, and 429 with Retry-After to a client that
/// tried too many of them: a 401 would make it ask for a password that may be
/// right.
/// </summary>
public class BasicAuthenticationHandler(
    IOptionsMonitor<AuthenticationSchemeOptions> options,
    ILoggerFactory logger,
    UrlEncoder encoder,
    LoginService logins,
    LoginThrottle throttle)
    : AuthenticationHandler<AuthenticationSchemeOptions>(options, logger, encoder)
{
    public const string SchemeName = "Basic";
    public const string AdminClaim = "timefix:admin";

    private sealed class TooManyFailuresException(TimeSpan retryAfter) : Exception("Too many failed attempts")
    {
        public TimeSpan RetryAfter => retryAfter;
    }

    protected override async Task<AuthenticateResult> HandleAuthenticateAsync()
    {
        if (!Request.Headers.TryGetValue("Authorization", out var header)) return AuthenticateResult.NoResult();
        if (!AuthenticationHeaderValue.TryParse(header, out var value) ||
            !string.Equals(value.Scheme, SchemeName, StringComparison.OrdinalIgnoreCase) ||
            value.Parameter is null)
        {
            return AuthenticateResult.NoResult();
        }

        string username, password;
        try
        {
            var decoded = Encoding.UTF8.GetString(Convert.FromBase64String(value.Parameter));
            var colon = decoded.IndexOf(':');
            if (colon <= 0) return AuthenticateResult.Fail("Invalid credentials");
            username = UserService.NormalizeUsername(decoded[..colon]);
            password = decoded[(colon + 1)..];
        }
        catch (FormatException)
        {
            return AuthenticateResult.Fail("Invalid credentials");
        }

        var client = ClientAddress.Key(Context);
        var (user, retryAfter) = await logins.SignInAsync(client, username, password);
        if (retryAfter is { } delay)
        {
            if (throttle.ShouldReport(client))
            {
                Logger.LogWarning(
                    "Too many wrong passwords from {Client}, last account tried: '{Username}'.", client, username);
            }
            return AuthenticateResult.Fail(new TooManyFailuresException(delay));
        }
        if (user is null) return AuthenticateResult.Fail("Invalid credentials");

        var claims = new List<Claim>
        {
            new(ClaimTypes.NameIdentifier, user.Id.ToString()),
            new(ClaimTypes.Name, user.Username),
        };
        if (user.IsAdmin) claims.Add(new Claim(AdminClaim, "true"));
        var principal = new ClaimsPrincipal(new ClaimsIdentity(claims, SchemeName));
        return AuthenticateResult.Success(new AuthenticationTicket(principal, SchemeName));
    }

    protected override async Task HandleChallengeAsync(AuthenticationProperties properties)
    {
        var result = await HandleAuthenticateOnceSafeAsync();
        if (result.Failure is TooManyFailuresException failure)
        {
            Response.StatusCode = StatusCodes.Status429TooManyRequests;
            Response.SetRetryAfter(failure.RetryAfter);
            return;
        }
        Response.StatusCode = StatusCodes.Status401Unauthorized;
        Response.Headers.WWWAuthenticate = "Basic realm=\"TimeFix\", charset=\"UTF-8\"";
    }
}

public static class ClaimsPrincipalExtensions
{
    public static int UserId(this ClaimsPrincipal p) =>
        int.Parse(p.FindFirstValue(ClaimTypes.NameIdentifier)!);

    public static string Username(this ClaimsPrincipal p) => p.FindFirstValue(ClaimTypes.Name)!;
}
