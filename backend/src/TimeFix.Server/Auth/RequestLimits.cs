using System.Globalization;
using System.Threading.RateLimiting;

namespace TimeFix.Server.Auth;

/// <summary>
/// Requests allowed per minute. The limiter runs after the authentication: a
/// user has a limit of their own, high enough to import thousands of events (one
/// request each), and is not slowed down by the anonymous requests that come
/// from the same address. Password checks are limited by <see cref="LoginThrottle"/>.
/// </summary>
public static class RequestLimits
{
    public static IServiceCollection AddRequestLimits(this IServiceCollection services, IConfiguration config)
    {
        var perClient = config.GetValue("RateLimit:PermitsPerMinute", 600);
        var perUser = config.GetValue("RateLimit:AuthenticatedPermitsPerMinute", 10_000);
        return services.AddRateLimiter(o =>
        {
            o.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
            o.OnRejected = (context, _) =>
            {
                if (context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var retryAfter))
                {
                    context.HttpContext.Response.SetRetryAfter(retryAfter);
                }
                return ValueTask.CompletedTask;
            };
            o.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(ctx =>
            {
                // Monitoring must not see the server as down while it is busy.
                if (ctx.Request.Path == "/health") return RateLimitPartition.GetNoLimiter("health");
                return ctx.User.Identity?.IsAuthenticated == true
                    ? PerMinute($"user:{ctx.User.UserId()}", perUser)
                    : PerMinute($"client:{ClientAddress.Key(ctx)}", perClient);
            });
        });
    }

    /// <summary>Rounded up, so that a client that waits as told is not refused again.</summary>
    public static void SetRetryAfter(this HttpResponse response, TimeSpan delay) =>
        response.Headers.RetryAfter =
            Math.Max(1, (long)Math.Ceiling(delay.TotalSeconds)).ToString(CultureInfo.InvariantCulture);

    private static RateLimitPartition<string> PerMinute(string key, int permits) =>
        RateLimitPartition.GetFixedWindowLimiter(key,
            _ => new FixedWindowRateLimiterOptions { PermitLimit = permits, Window = TimeSpan.FromMinutes(1) });
}
