/// iCalendar text (RFC 5545) as a tree that loses nothing: every line the app
/// does not understand is still there when the file is written again.
library;

import 'dart:convert';

/// A property line of an iCalendar file: `NAME;PARAM=VALUE:value`.
class IcsProperty {
  IcsProperty(this.name, this.params, this.value, this.raw);

  /// Null when [line] is not a property.
  static IcsProperty? parse(String line) {
    var colon = line.indexOf(':');
    if (colon < 0) return null;
    final quote = line.indexOf('"');
    if (quote >= 0 && quote < colon) colon = _indexOutsideQuotes(line, colon);
    final params = <String, String>{};
    final segments = _splitParams(line.substring(0, colon));
    for (final segment in segments.skip(1)) {
      final eq = segment.indexOf('=');
      if (eq <= 0) continue;
      var v = segment.substring(eq + 1);
      if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
        v = v.substring(1, v.length - 1);
      }
      params[segment.substring(0, eq).trim().toUpperCase()] = v;
    }
    return IcsProperty(
        segments.first.trim().toUpperCase(), params, line.substring(colon + 1), line);
  }

  final String name;
  final Map<String, String> params;
  final String value;

  /// The unfolded content line, as written in the file.
  final String raw;

  String? param(String key) => params[key];

  /// The same line with another value.
  String withValue(String v) => '${raw.substring(0, raw.length - value.length)}$v';

  /// The parameters as they are written, except those called [names].
  List<String> paramsExcept(Set<String> names) => [
        for (final s in _splitParams(raw.substring(0, raw.length - value.length - 1)).skip(1))
          if (!names.contains(s.split('=').first.trim().toUpperCase())) s,
      ];

  /// First colon outside of quotes; [fallback] when a quote is never closed.
  static int _indexOutsideQuotes(String line, int fallback) {
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final c = line.codeUnitAt(i);
      if (c == 0x22) inQuotes = !inQuotes;
      if (c == 0x3A && !inQuotes) return i;
    }
    return fallback;
  }

  static List<String> _splitParams(String head) {
    if (!head.contains('"')) return head.split(';');
    final out = <String>[];
    var inQuotes = false, start = 0;
    for (var i = 0; i < head.length; i++) {
      final c = head.codeUnitAt(i);
      if (c == 0x22) inQuotes = !inQuotes;
      if (c == 0x3B && !inQuotes) {
        out.add(head.substring(start, i));
        start = i + 1;
      }
    }
    return out..add(head.substring(start));
  }
}

/// What a component contains: lines and other components, in file order.
sealed class IcsNode {}

class IcsLine extends IcsNode {
  IcsLine(this.raw);

  /// Unfolded, without its line break.
  final String raw;

  late final IcsProperty? property = IcsProperty.parse(raw);
}

/// A block between `BEGIN:NAME` and `END:NAME`.
class IcsComponent extends IcsNode {
  IcsComponent(this.name, [Iterable<IcsNode> nodes = const []]) : nodes = [...nodes];

  /// A component without children made of [lines].
  IcsComponent.ofLines(this.name, Iterable<String> lines) : nodes = [for (final l in lines) IcsLine(l)];

  final String name;
  final List<IcsNode> nodes;

  Iterable<IcsProperty> get properties =>
      nodes.whereType<IcsLine>().map((l) => l.property).nonNulls;

  Iterable<IcsComponent> components(String name) =>
      nodes.whereType<IcsComponent>().where((c) => c.name.toUpperCase() == name);

  /// First property called [name].
  IcsProperty? property(String name) {
    for (final p in properties) {
      if (p.name == name) return p;
    }
    return null;
  }

  Iterable<IcsProperty> allOf(String name) => properties.where((p) => p.name == name);

  /// Puts the line [raw] in place of the property [name], or removes that
  /// property when [raw] is null. A new property goes after [after], or after
  /// the other ones.
  void setLine(String name, String? raw, {String? after}) {
    final old = nodes.indexWhere((n) => _isProperty(n, name));
    nodes.removeWhere((n) => _isProperty(n, name));
    if (raw == null) return;
    if (old >= 0) {
      nodes.insert(old, IcsLine(raw));
    } else {
      addLine(raw, after: [?after]);
    }
  }

  /// Adds a line after the last property called like the first of [after]
  /// there is, or after the other properties.
  void addLine(String raw, {List<String> after = const []}) {
    for (final name in after) {
      final previous = nodes.lastIndexWhere((n) => _isProperty(n, name));
      if (previous >= 0) return nodes.insert(previous + 1, IcsLine(raw));
    }
    final child = nodes.indexWhere((n) => n is IcsComponent);
    nodes.insert(child < 0 ? nodes.length : child, IcsLine(raw));
  }

  /// Replaces this very line, or removes it when [raw] is null.
  void replaceLine(IcsProperty line, String? raw) {
    final i = nodes.indexWhere((n) => n is IcsLine && identical(n.property, line));
    nodes.replaceRange(i, i + 1, [if (raw != null) IcsLine(raw)]);
  }

  void removeAll(Iterable<String> names) {
    for (final name in names) {
      nodes.removeWhere((n) => _isProperty(n, name));
    }
  }

  static bool _isProperty(IcsNode n, String name) => n is IcsLine && n.property?.name == name;

  IcsComponent clone() => IcsComponent(name, [
        for (final n in nodes)
          switch (n) {
            IcsLine() => n,
            IcsComponent() => n.clone(),
          },
      ]);

  /// The unfolded lines of the component, with its `BEGIN` and `END`.
  Iterable<String> get lines sync* {
    yield 'BEGIN:$name';
    for (final n in nodes) {
      switch (n) {
        case IcsLine():
          yield n.raw;
        case IcsComponent():
          yield* n.lines;
      }
    }
    yield 'END:$name';
  }
}

/// A whole file.
class IcsDocument {
  IcsDocument(this.nodes);

  /// Reads [text], with any kind of line break. A component whose `END` is
  /// missing ends with the one around it.
  factory IcsDocument.parse(String text) {
    final roots = <IcsNode>[];
    final open = <IcsComponent>[];
    for (final line in unfoldLines(text)) {
      final marker = _marker.matchAsPrefix(line);
      if (marker == null) {
        if (line.trim().isNotEmpty) (open.lastOrNull?.nodes ?? roots).add(IcsLine(line));
        continue;
      }
      final name = marker.group(2)!;
      if (marker.group(1)!.toUpperCase() == 'BEGIN') {
        final component = IcsComponent(name);
        (open.lastOrNull?.nodes ?? roots).add(component);
        open.add(component);
      } else {
        final i = open.lastIndexWhere((c) => c.name.toUpperCase() == name.toUpperCase());
        if (i >= 0) open.length = i;
      }
    }
    return IcsDocument(roots);
  }

  static final _marker = RegExp(r'\s*(BEGIN|END)\s*:\s*(\S+)\s*$', caseSensitive: false);

  final List<IcsNode> nodes;

  Iterable<IcsComponent> get calendars =>
      nodes.whereType<IcsComponent>().where((c) => c.name.toUpperCase() == 'VCALENDAR');

  /// The text to send: CRLF line breaks, lines folded at 75 octets, without
  /// the characters that neither iCalendar nor XML (CalDAV) allows.
  @override
  String toString() {
    final out = StringBuffer();
    for (final n in nodes) {
      for (final line in switch (n) { IcsLine() => [n.raw], IcsComponent() => n.lines }) {
        out
          ..write(foldLine(line.replaceAll(_illegal, '')))
          ..write('\r\n');
      }
    }
    return out.toString();
  }
}

/// Control characters but the tab, non-characters and lone surrogates.
final _illegal = RegExp('[\\x00-\\x08\\x0A-\\x1F\\x7F\\uFFFE\\uFFFF]'
    '|[\\uD800-\\uDBFF](?![\\uDC00-\\uDFFF])'
    '|(?<![\\uD800-\\uDBFF])[\\uDC00-\\uDFFF]');

/// Joins folded lines (lines starting with a space or tab continue the
/// previous one).
List<String> unfoldLines(String text) {
  final out = <String>[];
  StringBuffer? current;
  for (final line in const LineSplitter().convert(text)) {
    if (current != null && (line.startsWith(' ') || line.startsWith('\t'))) {
      current.write(line.substring(1));
      continue;
    }
    if (current != null) out.add(current.toString());
    // Some feeds start with a byte order mark.
    current = StringBuffer(out.isEmpty && line.startsWith('\uFEFF') ? line.substring(1) : line);
  }
  if (current != null) out.add(current.toString());
  return out;
}

/// Folds a content line at 75 octets without splitting UTF-8 sequences.
String foldLine(String line) {
  if (line.length <= 25) return line; // at most 3 octets per code unit
  final out = StringBuffer();
  var start = 0, octets = 0, limit = 75;
  for (var i = 0; i < line.length;) {
    final unit = line.codeUnitAt(i);
    final isPair = unit & 0xFC00 == 0xD800 && i + 1 < line.length;
    final size = unit < 0x80 ? 1 : (unit < 0x800 ? 2 : (isPair ? 4 : 3));
    if (octets + size > limit) {
      out
        ..write(line.substring(start, i))
        ..write('\r\n ');
      start = i;
      octets = 0;
      limit = 74; // the leading space counts
    }
    octets += size;
    i += isPair ? 2 : 1;
  }
  return (out..write(line.substring(start))).toString();
}

/// Value of a TEXT property. Every kind of line break (Word pastes vertical
/// tabs) becomes the only one iCalendar knows.
String escapeText(String v) => v
    .replaceAll('\\', '\\\\')
    .replaceAll(';', '\\;')
    .replaceAll(',', '\\,')
    .replaceAll(_lineBreak, '\\n')
    .replaceAll(_illegal, '');

final _lineBreak = RegExp('\\r\\n|[\\n\\r\\x0B\\x0C\\u0085\\u2028\\u2029]');

String unescapeText(String v) {
  if (!v.contains('\\')) return v;
  final buf = StringBuffer();
  for (var i = 0; i < v.length; i++) {
    final c = v[i];
    if (c == '\\' && i + 1 < v.length) {
      final n = v[++i];
      buf.write(n == 'n' || n == 'N' ? '\n' : n);
    } else {
      buf.write(c);
    }
  }
  return buf.toString();
}
