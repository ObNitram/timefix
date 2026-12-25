using System.Net;

namespace TimeFix.Server.Auth;

/// <summary>Identifies the client of a request, for every limit that is counted per client.</summary>
public static class ClientAddress
{
    public static string Key(HttpContext context) => Key(context.Connection.RemoteIpAddress);

    /// <summary>
    /// An IPv4 address, or the /64 network of an IPv6 address: a provider gives
    /// at least a whole /64 to each customer, who can pick a new address in it
    /// for every request.
    /// </summary>
    public static string Key(IPAddress? address)
    {
        if (address is null) return "unknown";
        // "::ffff:a.b.c.d" is an IPv4 client seen by a dual-stack socket. All
        // of them share the same /64.
        if (address.IsIPv4MappedToIPv6) address = address.MapToIPv4();
        var bytes = address.GetAddressBytes();
        if (bytes.Length == 4) return address.ToString();
        bytes.AsSpan(8).Clear();
        return $"{new IPAddress(bytes)}/64";
    }
}
