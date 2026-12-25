using System.Net.Http.Headers;
using System.Text;

namespace TimeFix.Server.CalDav;

/// <summary>
/// Text of an uploaded calendar object. <paramref name="Altered"/> is true when
/// it is not what the client sent byte for byte: the client must then download
/// it again, so it gets no ETag (RFC 4791 §5.3.4).
/// </summary>
public sealed record CalendarUpload(string Text, bool Altered)
{
    private static readonly Encoding StrictUtf8 = new UTF8Encoding(false, throwOnInvalidBytes: true);

    static CalendarUpload() => Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);

    /// <exception cref="DavException">Wrong type, too large, or not readable as text.</exception>
    public static async Task<CalendarUpload> ReadAsync(HttpRequest request, long maxBytes, CancellationToken ct)
    {
        var encoding = StrictUtf8;
        if (request.ContentType is { Length: > 0 } contentType)
        {
            if (!MediaTypeHeaderValue.TryParse(contentType, out var type) ||
                !"text/calendar".Equals(type.MediaType, StringComparison.OrdinalIgnoreCase))
                throw new DavException(415, Ns.CalDav + "supported-calendar-data");
            encoding = FindEncoding(type.CharSet?.Trim('"'));
        }

        var bytes = await DavXml.ReadBytesAsync(request, maxBytes, ct) ??
                    throw new DavException(403, Ns.CalDav + "max-resource-size");
        string received;
        try
        {
            received = encoding.GetString(bytes);
        }
        catch (DecoderFallbackException)
        {
            // Storing it with replacement characters would destroy the accents for good.
            throw new DavException(403, Ns.CalDav + "valid-calendar-data");
        }
        var text = IcsText.RemoveInvalidCharacters(received.StartsWith('\uFEFF') ? received[1..] : received);
        return new CalendarUpload(text, encoding != StrictUtf8 || text.Length != received.Length);
    }

    private static Encoding FindEncoding(string? charset)
    {
        // ASCII is a part of UTF-8, and is often announced for a text that is not ASCII.
        if (charset is null || charset.Equals("utf-8", StringComparison.OrdinalIgnoreCase) ||
            charset.Equals("us-ascii", StringComparison.OrdinalIgnoreCase)) return StrictUtf8;
        try
        {
            return Encoding.GetEncoding(charset, EncoderFallback.ExceptionFallback, DecoderFallback.ExceptionFallback);
        }
        catch (Exception e) when (e is ArgumentException or NotSupportedException)
        {
            throw new DavException(415, Ns.CalDav + "supported-calendar-data");
        }
    }
}
