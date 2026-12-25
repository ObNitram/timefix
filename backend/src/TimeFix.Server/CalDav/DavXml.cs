using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace TimeFix.Server.CalDav;

public static class Ns
{
    public static readonly XNamespace Dav = "DAV:";
    public static readonly XNamespace CalDav = "urn:ietf:params:xml:ns:caldav";
    public static readonly XNamespace CalServer = "http://calendarserver.org/ns/";
    public static readonly XNamespace Apple = "http://apple.com/ns/ical/";

    /// <summary>Prefixes declared on the root of every response.</summary>
    public static readonly (string Prefix, XNamespace Namespace)[] Prefixes =
        [("d", Dav), ("c", CalDav), ("cs", CalServer), ("ical", Apple)];
}

public static class DavXml
{
    public const int MaxXmlBodyBytes = 1024 * 1024;

    /// <summary>
    /// No WebDAV request nests this deep. Building the tree of a body with a
    /// hundred thousand levels would take minutes.
    /// </summary>
    private const int MaxDepth = 32;

    private static readonly XmlReaderSettings ReaderSettings = new()
    {
        DtdProcessing = DtdProcessing.Prohibit,
        XmlResolver = null,
        Async = true,
    };

    // UTF-8 without byte order mark, which some clients reject.
    private static readonly XmlWriterSettings WriterSettings = new()
    {
        Async = true,
        Encoding = new UTF8Encoding(false),
        NewLineChars = "\n",
    };

    /// <summary>Reads an XML request body safely (no DTD, no external entities). Returns null for an empty body.</summary>
    public static async Task<XDocument?> ReadBodyAsync(HttpRequest request, CancellationToken ct)
    {
        var body = await ReadBytesAsync(request, MaxXmlBodyBytes, ct) ??
                   throw new BadRequestException("Request body too large");
        if (body.Length == 0) return null;
        try
        {
            using (var reader = XmlReader.Create(new MemoryStream(body), ReaderSettings))
            {
                while (await reader.ReadAsync())
                {
                    if (reader.Depth > MaxDepth) throw new BadRequestException("XML nested too deep");
                }
            }
            using (var reader = XmlReader.Create(new MemoryStream(body), ReaderSettings))
            {
                return await XDocument.LoadAsync(reader, LoadOptions.None, ct);
            }
        }
        catch (XmlException e)
        {
            throw new BadRequestException($"Invalid XML: {e.Message}");
        }
    }

    /// <summary>Reads a request body, or returns null as soon as it is larger than <paramref name="maxBytes"/>.</summary>
    public static async Task<byte[]?> ReadBytesAsync(HttpRequest request, long maxBytes, CancellationToken ct)
    {
        if (request.ContentLength > maxBytes) return null;
        using var buffer = new MemoryStream();
        var chunk = new byte[16 * 1024];
        int read;
        while ((read = await request.Body.ReadAsync(chunk, ct)) > 0)
        {
            if (buffer.Length + read > maxBytes) return null;
            buffer.Write(chunk, 0, read);
        }
        return buffer.ToArray();
    }

    /// <summary>A &lt;response&gt; grouping properties by status code.</summary>
    public static XElement Response(string href, IEnumerable<(XElement Prop, int Status)> props) =>
        new(Ns.Dav + "response", new XElement(Ns.Dav + "href", href), PropStats(props));

    public static IEnumerable<XElement> PropStats(IEnumerable<(XElement Prop, int Status)> props) =>
        props.GroupBy(p => p.Status).OrderBy(g => g.Key).Select(g => new XElement(Ns.Dav + "propstat",
            new XElement(Ns.Dav + "prop", g.Select(p => p.Prop)),
            new XElement(Ns.Dav + "status", StatusLine(g.Key))));

    public static XElement StatusResponse(string href, int status, XName? error = null) =>
        new(Ns.Dav + "response",
            new XElement(Ns.Dav + "href", href),
            new XElement(Ns.Dav + "status", StatusLine(status)),
            error is null ? null : new XElement(Ns.Dav + "error", new XElement(error)));

    public static string StatusLine(int status) => status switch
    {
        200 => "HTTP/1.1 200 OK",
        403 => "HTTP/1.1 403 Forbidden",
        404 => "HTTP/1.1 404 Not Found",
        424 => "HTTP/1.1 424 Failed Dependency",
        507 => "HTTP/1.1 507 Insufficient Storage",
        _ => $"HTTP/1.1 {status} Status",
    };

    /// <summary>Writes a small document, e.g. an error.</summary>
    public static async Task WriteAsync(HttpResponse response, int status, XElement root)
    {
        var writer = await StartAsync(response, status, root.Name);
        foreach (var child in root.Elements()) await child.WriteToAsync(writer, response.HttpContext.RequestAborted);
        await EndAsync(writer);
    }

    /// <summary>
    /// Writes a multistatus as its responses become available, so that a large
    /// calendar is never held in memory as a whole. <paramref name="syncToken"/>
    /// ends the answer to a sync-collection.
    /// </summary>
    public static async Task WriteMultistatusAsync(HttpResponse response, IAsyncEnumerable<XElement> responses,
        string? syncToken = null)
    {
        var ct = response.HttpContext.RequestAborted;
        var writer = await StartAsync(response, 207, Ns.Dav + "multistatus");
        await foreach (var item in responses.WithCancellation(ct)) await item.WriteToAsync(writer, ct);
        if (syncToken is not null) await new XElement(Ns.Dav + "sync-token", syncToken).WriteToAsync(writer, ct);
        await EndAsync(writer);
    }

    public static Task WriteMultistatusAsync(HttpResponse response, XElement item) =>
        WriteAsync(response, 207, new XElement(Ns.Dav + "multistatus", item));

    private static async Task<XmlWriter> StartAsync(HttpResponse response, int status, XName root)
    {
        response.StatusCode = status;
        response.ContentType = "application/xml; charset=utf-8";
        var writer = XmlWriter.Create(response.Body, WriterSettings);
        await writer.WriteStartDocumentAsync();
        var prefix = Ns.Prefixes.First(p => p.Namespace == root.Namespace).Prefix;
        await writer.WriteStartElementAsync(prefix, root.LocalName, root.NamespaceName);
        foreach (var (name, ns) in Ns.Prefixes)
            await writer.WriteAttributeStringAsync("xmlns", name, null, ns.NamespaceName);
        return writer;
    }

    /// <summary>
    /// Closes the document. Not done in a "using": after an error it would send
    /// the beginning of the document as if it were complete.
    /// </summary>
    private static async Task EndAsync(XmlWriter writer)
    {
        await writer.WriteEndDocumentAsync();
        await writer.DisposeAsync();
    }
}

/// <summary>The request is malformed: 400 with a message.</summary>
public class BadRequestException(string message) : Exception(message);

/// <summary>
/// The request is refused with a status and, when the RFCs define one, the
/// precondition that failed.
/// </summary>
public class DavException(int status, XName? precondition = null, params object[] details) : Exception(
    $"{status} {precondition?.LocalName}")
{
    public int Status => status;

    /// <summary>Body of the answer, if any.</summary>
    public XElement? Error => precondition is null
        ? null
        : new XElement(Ns.Dav + "error", new XElement(precondition, details));

    public static DavException NotFound() => new(StatusCodes.Status404NotFound);

    public static DavException PreconditionFailed() => new(StatusCodes.Status412PreconditionFailed);

    public static DavException NotAllowed() => new(StatusCodes.Status405MethodNotAllowed);

    /// <summary>RFC 4331: the user has reached a limit set by the administrator.</summary>
    public static DavException QuotaExceeded() => new(StatusCodes.Status507InsufficientStorage, Ns.Dav + "quota-not-exceeded");
}
