using Microsoft.AspNetCore.Authentication;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.ResponseCompression;
using TimeFix.Server.Api;
using TimeFix.Server.Auth;
using TimeFix.Server.CalDav;
using TimeFix.Server.Data;
using TimeFix.Server.Users;

// `dotnet TimeFix.Server.dll healthcheck` is used by the Docker HEALTHCHECK
// (the runtime image has no curl).
if (args.Length > 0 && args[0] == "healthcheck")
{
    var port = Environment.GetEnvironmentVariable("ASPNETCORE_HTTP_PORTS")?.Split(';')[0] ?? "8080";
    try
    {
        using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
        var response = await client.GetAsync($"http://127.0.0.1:{port}/health");
        return response.IsSuccessStatusCode ? 0 : 1;
    }
    catch
    {
        return 1;
    }
}

var builder = WebApplication.CreateBuilder(args);
var config = builder.Configuration;

builder.Services.AddTimeFixDatabase(config);
builder.Services.AddMemoryCache();
builder.Services.AddScoped<IPasswordHasher<User>, PasswordHasher<User>>();
builder.Services.AddScoped<UserService>();
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton<LoginThrottle>();
builder.Services.AddSingleton<CheckedPasswords>();
builder.Services.AddScoped<LoginService>();
builder.Services.AddScoped<CalDavHandler>();
builder.Services.Configure<CalDavOptions>(config.GetSection(CalDavOptions.Section));

// Calendars are text and shrink about ten times. This is safe with HTTPS: no
// page sends back a text taken from its URL, which the BREACH attack needs.
builder.Services.AddResponseCompression(o =>
{
    o.EnableForHttps = true;
    o.MimeTypes = [.. ResponseCompressionDefaults.MimeTypes, "text/calendar"];
});

builder.Services.AddAuthentication(BasicAuthenticationHandler.SchemeName)
    .AddScheme<AuthenticationSchemeOptions, BasicAuthenticationHandler>(BasicAuthenticationHandler.SchemeName, null);
builder.Services.AddAuthorizationBuilder()
    .AddPolicy(AccountEndpoints.AdminPolicy, p => p.RequireClaim(BasicAuthenticationHandler.AdminClaim, "true"));

builder.Services.AddRequestLimits(config);

// A missing or null field in the body of a request is an error of the client (400).
builder.Services.ConfigureHttpJsonOptions(o =>
{
    o.SerializerOptions.RespectNullableAnnotations = true;
    o.SerializerOptions.RespectRequiredConstructorParameters = true;
});

// Well above the largest event: the web server cuts the connection of a client
// that sends more, before it can read why its event is refused.
builder.WebHost.ConfigureKestrel(k => k.Limits.MaxRequestBodySize =
    10 * 1024 * 1024 + config.GetValue<long>("CalDav:MaxResourceSize"));

var app = builder.Build();

// `dotnet TimeFix.Server.dll reset-password <username>` gives a new password to
// an account, for an administrator who lost theirs.
if (args is ["reset-password", var account])
{
    using var scope = app.Services.CreateScope();
    var password = await scope.ServiceProvider.GetRequiredService<UserService>().ResetPasswordAsync(account);
    Console.WriteLine(password is null ? $"No account '{account}'." : $"New password of '{account}': {password}");
    return password is null ? 1 : 0;
}

await DatabaseSetup.MigrateAsync(app.Services, app.Logger);
using (var scope = app.Services.CreateScope())
{
    await scope.ServiceProvider.GetRequiredService<UserService>().BootstrapAdminAsync(app.Logger);
}

app.UseReverseProxy();
if (config["PathBase"] is { Length: > 0 } pathBase) app.UsePathBase(pathBase);
app.UseResponseCompression();
// Most answers hold text written by clients: a browser must not guess its type.
app.Use((ctx, next) =>
{
    ctx.Response.Headers.XContentTypeOptions = "nosniff";
    return next();
});
app.UseAuthentication();
app.UseRateLimiter();
app.UseAuthorization();

app.MapGet("/health", () => Results.Text("ok"));
app.MapGet("/", () => Results.Text("TimeFix CalDAV server. CalDAV endpoint: /dav/"));

// RFC 6764 service discovery, and PROPFIND for the clients that ask the address
// given by the user: under a path, "/.well-known" belongs to another site.
static IResult RedirectToDav(HttpContext ctx) => Results.Redirect(ctx.Request.PathBase + "/dav/", permanent: true);
app.MapMethods("/.well-known/caldav", ["GET", "HEAD", "PROPFIND", "OPTIONS"], RedirectToDav);
app.MapMethods("/", ["PROPFIND"], RedirectToDav);

app.MapMethods("/dav/{**path}", ["OPTIONS"], CalDavHandler.Options);
app.MapMethods("/dav/{**path}", CalDavHandler.Methods,
        (HttpContext ctx, string? path, CalDavHandler handler) => handler.HandleAsync(ctx, path))
    .RequireAuthorization();

app.MapAccountEndpoints();

app.Run();
return 0;

public partial class Program;
