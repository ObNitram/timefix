import SwiftUI
import WidgetKit

@main
struct WeekWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WeekStore.widgetKind, provider: WeekProvider()) { entry in
      WeekEntryView(entry: entry)
    }
    .configurationDisplayName(WeekTexts().name)
    .description(WeekTexts().description)
    // Seven days do not fit in the small one.
    .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    // Each point counts: the grid has its own, thinner margins.
    .contentMarginsDisabled()
  }
}
