using System.Net;
using Microsoft.AspNetCore.HttpOverrides;
using IPNetwork = System.Net.IPNetwork;

namespace TimeFix.Server.Auth;

/// <summary>
/// Behind an HTTPS reverse proxy (Caddy, Traefik, nginx…), every request comes
/// from the address of the proxy. With <c>ReverseProxy:Enabled</c>, the address
/// of the client is read from X-Forwarded-For, but only when the request comes
/// from one of <c>ReverseProxy:KnownNetworks</c>: otherwise a client that reaches
/// the server directly could choose its address and escape every limit.
/// </summary>
public static class ReverseProxy
{
    /// <summary>
    /// Loopback and private networks: a proxy on the same machine, in another
    /// container or on the local network.
    /// </summary>
    private const string PrivateNetworks =
        "127.0.0.0/8, ::1, 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, fc00::/7, fe80::/10";

    public static void UseReverseProxy(this WebApplication app)
    {
        if (!app.Configuration.GetValue("ReverseProxy:Enabled", false))
        {
            if (!app.Environment.IsDevelopment())
            {
                app.Logger.LogWarning(
                    "Passwords are sent in clear text unless an HTTPS reverse proxy is in front of this server. " +
                    "If there is one, set ReverseProxy__Enabled=true so that the limits apply to each client " +
                    "and not to all of them together.");
            }
            return;
        }

        var options = new ForwardedHeadersOptions
        {
            ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto,
            ForwardLimit = 1,
        };
        options.KnownProxies.Clear();
        options.KnownIPNetworks.Clear();
        var networks = app.Configuration["ReverseProxy:KnownNetworks"];
        foreach (var network in ParseNetworks(string.IsNullOrWhiteSpace(networks) ? PrivateNetworks : networks))
        {
            options.KnownIPNetworks.Add(network);
        }
        app.UseForwardedHeaders(options);
    }

    /// <summary>Addresses and networks in CIDR notation, separated by commas or spaces.</summary>
    public static IEnumerable<IPNetwork> ParseNetworks(string list)
    {
        foreach (var item in list.Split([',', ' '], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (IPNetwork.TryParse(item, out var network)) yield return network;
            else if (IPAddress.TryParse(item, out var address))
            {
                yield return new IPNetwork(address, address.GetAddressBytes().Length * 8);
            }
            else
            {
                throw new InvalidOperationException(
                    $"ReverseProxy:KnownNetworks contains '{item}', which is not a network such as 172.18.0.0/16.");
            }
        }
    }
}
