import SwiftUI

/// Colors of the widget: those of lib/ui/theme.dart, or only shades when the
/// system draws the widget in a single color.
struct WeekPalette {
  let surface: Color
  let text: Color
  let muted: Color
  let accent: Color
  let onAccent: Color
  let cell: Color
  let todayCell: Color
  let now: Color

  private let isDark: Bool
  private let isFlat: Bool

  /// `isFlat`: the home screen is tinted or transparent (iOS 18 and later).
  /// There, only the opacity of a color is kept: a filled block with its text
  /// would be a plain rectangle.
  init(isDark: Bool, isFlat: Bool = false) {
    self.isDark = isDark
    self.isFlat = isFlat
    if isFlat {
      surface = .primary.opacity(0.2)
      text = .primary
      muted = .primary.opacity(0.75)
      accent = .primary.opacity(0.3)
      onAccent = .primary
      cell = .primary.opacity(0.06)
      todayCell = .primary.opacity(0.13)
      now = .primary
    } else {
      surface = Color(hex: isDark ? "#111318" : "#F9F9FF")
      text = Color(hex: isDark ? "#E2E2E9" : "#1A1B20")
      muted = Color(hex: isDark ? "#C4C6D0" : "#44474F")
      accent = Color(hex: isDark ? "#A8C7FA" : "#0B57D0")
      onAccent = Color(hex: isDark ? "#0F2F60" : "#FFFFFF")
      cell = Color(hex: isDark ? "#262932" : "#DDE3F1")
      todayCell = Color(hex: isDark ? "#2F333F" : "#CDD8EF")
      now = Color(hex: "#EA4335")
    }
  }

  /// Weekday of today: where only shades are left, `accent` is pale enough to
  /// have a text on it.
  var accentText: Color { isFlat ? text : accent }

  /// How an event is drawn: see lib/ui/widgets/event_look.dart.
  struct Look {
    let fill: Color
    let text: Color

    /// Only for a declined event, which is not filled.
    var outline: Color?
  }

  func look(of event: any WeekEvent, colors: [WeekSnapshot.EventColor], isOver: Bool) -> Look {
    let color: Color
    let onColor: Color
    if isFlat {
      color = .primary.opacity(isOver ? 0.15 : 0.35)
      onColor = isOver ? muted : text
    } else {
      let shown = colors[event.color]
      let past = isDark ? shown.pastDark : shown.pastLight
      color = Color(hex: isOver ? past.fill : shown.fill)
      onColor = Color(hex: isOver ? past.text : shown.text)
    }
    if event.declined == true { return Look(fill: isFlat ? .clear : surface, text: text, outline: color) }
    return Look(fill: color, text: onColor)
  }
}

extension Color {
  /// "#RRGGBB".
  fileprivate init(hex: String) {
    let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
    self.init(
      .sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
      blue: Double(value & 0xFF) / 255)
  }
}
