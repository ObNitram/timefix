using System.Text;

namespace TimeFix.Server.CalDav;

/// <summary>One unfolded content line, NAME;PARAM=x:value (RFC 5545 §3.1).</summary>
public sealed class IcsProperty(string line)
{
    private readonly (string Name, string Params, string Value) _parts = IcsText.ParseLine(line);

    public string Line => line;

    /// <summary>Upper-case name.</summary>
    public string Name => _parts.Name;

    public string Value => _parts.Value;

    /// <summary>First value of a parameter, without its quotes.</summary>
    public string? Parameter(string name) =>
        Parameters().Where(p => p.Name == name).Select(p => p.Value).FirstOrDefault();

    public IEnumerable<(string Name, string Value)> Parameters()
    {
        foreach (var part in IcsText.SplitUnquoted(_parts.Params, ';'))
        {
            var equal = part.IndexOf('=');
            if (equal > 0) yield return (part[..equal].Trim().ToUpperInvariant(), part[(equal + 1)..].Replace("\"", ""));
        }
    }
}

/// <summary>
/// A calendar component as a tree. Lines are kept as they were received, so
/// that a component can be written back without losing anything.
/// </summary>
public sealed class IcsComponent(string name)
{
    /// <summary>Real files nest three or four components; a hostile one could nest a hundred thousand.</summary>
    private const int MaxDepth = 16;

    private const int MaxLineBytes = 75;

    /// <summary>Upper-case name, e.g. VEVENT.</summary>
    public string Name { get; } = name;

    public List<IcsProperty> Properties { get; } = [];
    public List<IcsComponent> Components { get; } = [];

    public IcsProperty? Property(string name) => Properties.FirstOrDefault(p => p.Name == name);
    public bool Has(string name) => Property(name) is not null;

    /// <summary>Number of characters, without the folding of long lines.</summary>
    public int Length => Properties.Sum(p => p.Line.Length + 2) + Components.Sum(c => c.Length);

    /// <summary>Parses a resource made of exactly one VCALENDAR.</summary>
    public static IcsComponent Parse(string data)
    {
        IcsComponent? root = null;
        var stack = new Stack<IcsComponent>();
        foreach (var line in IcsText.Unfold(data))
        {
            if (line.Length == 0) continue;
            var property = new IcsProperty(line);
            switch (property.Name)
            {
                case "BEGIN":
                    var component = new IcsComponent(property.Value.Trim().ToUpperInvariant());
                    if (stack.TryPeek(out var parent)) parent.Components.Add(component);
                    else if (root is not null) throw new InvalidCalendarDataException("Expected a single VCALENDAR");
                    else if (component.Name != "VCALENDAR") throw new InvalidCalendarDataException("Expected BEGIN:VCALENDAR");
                    else root = component;
                    if (stack.Count == MaxDepth) throw new InvalidCalendarDataException("Too many nested components");
                    stack.Push(component);
                    break;
                case "END":
                    var name = property.Value.Trim().ToUpperInvariant();
                    if (!stack.TryPop(out var closed) || closed.Name != name)
                        throw new InvalidCalendarDataException($"Unbalanced END:{name}");
                    break;
                default:
                    if (stack.TryPeek(out var current)) current.Properties.Add(property);
                    break;
            }
        }
        if (root is null || stack.Count != 0) throw new InvalidCalendarDataException("Malformed VCALENDAR");
        return root;
    }

    public override string ToString()
    {
        var sb = new StringBuilder();
        WriteTo(sb);
        return sb.ToString();
    }

    /// <summary>Writes the component with CRLF line ends and lines folded at 75 bytes.</summary>
    public void WriteTo(StringBuilder sb)
    {
        sb.Append("BEGIN:").Append(Name).Append("\r\n");
        foreach (var p in Properties) WriteLine(sb, p.Line);
        foreach (var c in Components) c.WriteTo(sb);
        sb.Append("END:").Append(Name).Append("\r\n");
    }

    public static void WriteLine(StringBuilder sb, string line)
    {
        var bytes = 0;
        foreach (var rune in line.EnumerateRunes())
        {
            if (bytes + rune.Utf8SequenceLength > MaxLineBytes)
            {
                sb.Append("\r\n ");
                bytes = 1;
            }
            bytes += rune.Utf8SequenceLength;
            if (rune.IsBmp) sb.Append((char)rune.Value);
            else sb.Append(rune.ToString());
        }
        sb.Append("\r\n");
    }
}
