using System.Buffers;
using System.Text;

namespace TimeFix.Server.CalDav;

/// <summary>Text rules of iCalendar (RFC 5545): folding, escaping, content lines.</summary>
public static class IcsText
{
    /// <summary>
    /// Characters that XML 1.0 cannot carry, even escaped. iCalendar forbids
    /// them too, but clients do send them (e.g. the soft line break of a text
    /// pasted from Word is U+000B).
    /// </summary>
    private static readonly SearchValues<char> InvalidInXml = SearchValues.Create(
        [.. Enumerable.Range(0, 32).Select(i => (char)i).Where(c => c is not ('\t' or '\n' or '\r')), '\uFFFE', '\uFFFF']);

    /// <summary>
    /// Drops the characters a REPORT could not send back. Returns the same
    /// instance when there is nothing to remove. Surrogate pairs are kept.
    /// </summary>
    public static string RemoveInvalidCharacters(string text)
    {
        if (!text.AsSpan().ContainsAny(InvalidInXml)) return text;
        var sb = new StringBuilder(text.Length);
        foreach (var c in text)
        {
            if (!InvalidInXml.Contains(c)) sb.Append(c);
        }
        return sb.ToString();
    }

    public static IReadOnlyList<string> Unfold(string data)
    {
        var lines = new List<string>();
        string? line = null;
        // A folded attachment has thousands of parts: joining them one by one
        // would copy the whole line each time.
        StringBuilder? folded = null;
        foreach (var raw in data.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'))
        {
            if (line is not null && raw.Length > 0 && (raw[0] == ' ' || raw[0] == '\t'))
            {
                folded ??= new StringBuilder(line);
                folded.Append(raw, 1, raw.Length - 1);
                continue;
            }
            if (line is not null) lines.Add(folded?.ToString() ?? line);
            line = raw;
            folded = null;
        }
        if (line is not null) lines.Add(folded?.ToString() ?? line);
        return lines;
    }

    /// <summary>Splits "NAME;PARAM=x:value" (colons inside quoted parameters are ignored).</summary>
    public static (string Name, string Params, string Value) ParseLine(string line)
    {
        var inQuotes = false;
        for (var i = 0; i < line.Length; i++)
        {
            var ch = line[i];
            if (ch == '"') inQuotes = !inQuotes;
            else if (ch == ':' && !inQuotes)
            {
                var head = line[..i];
                var semi = head.IndexOf(';');
                var name = (semi < 0 ? head : head[..semi]).Trim().ToUpperInvariant();
                return (name, semi < 0 ? "" : head[(semi + 1)..], line[(i + 1)..]);
            }
        }
        return (line.Trim().ToUpperInvariant(), "", "");
    }

    /// <summary>Splits on a separator that is not inside double quotes.</summary>
    public static IEnumerable<string> SplitUnquoted(string text, char separator)
    {
        var start = 0;
        var inQuotes = false;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] == '"') inQuotes = !inQuotes;
            else if (text[i] == separator && !inQuotes)
            {
                yield return text[start..i];
                start = i + 1;
            }
        }
        if (start < text.Length) yield return text[start..];
    }

    public static string Escape(string s) =>
        s.Replace("\\", "\\\\").Replace(";", "\\;").Replace(",", "\\,").Replace("\n", "\\n");

    public static string Unescape(string s)
    {
        if (!s.Contains('\\')) return s;
        var sb = new StringBuilder(s.Length);
        for (var i = 0; i < s.Length; i++)
        {
            if (s[i] != '\\' || i + 1 == s.Length) sb.Append(s[i]);
            else sb.Append(s[++i] is 'n' or 'N' ? '\n' : s[i]);
        }
        return sb.ToString();
    }
}
