import SwiftUI
import WidgetKit

/// The widget with its background, which the system may replace.
struct WeekEntryView: View {
  let entry: WeekEntry

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let palette = WeekPalette(isDark: colorScheme == .dark)
    if #available(iOS 17.0, *) {
      RenderedWeek(entry: entry)
        .containerBackground(for: .widget) { palette.surface }
    } else {
      WeekWidgetView(entry: entry, palette: palette)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.surface)
    }
  }
}

/// The week in the colors of the home screen it is on.
@available(iOS 17.0, *)
private struct RenderedWeek: View {
  let entry: WeekEntry

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.widgetRenderingMode) private var renderingMode

  var body: some View {
    WeekWidgetView(
      entry: entry, palette: WeekPalette(isDark: colorScheme == .dark, isFlat: renderingMode != .fullColor))
  }
}
