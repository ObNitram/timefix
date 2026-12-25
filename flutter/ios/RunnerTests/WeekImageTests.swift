import SwiftUI
import XCTest

/// Draws the widget as on a home screen. The images are attached to the
/// results, and written in the folder WIDGET_IMAGES for the CI.
@available(iOS 16.0, *)
@MainActor
final class WeekImageTests: XCTestCase {
  private let morning = "2026-11-11 10:20"

  func testEachSize() throws {
    for (name, size) in Example.sizes {
      try draw(name, size: size, page: Example.page(at: morning))
    }
  }

  func testEachLook() throws {
    let page = try Example.page(at: morning)
    for name in ["iphone-medium", "iphone-large", "ipad-extra-large"] {
      let size = try XCTUnwrap(Example.sizes[name])
      try draw("\(name)-dark", size: size, page: page, isDark: true)
      try draw("\(name)-tinted", size: size, page: page, isDark: true, isFlat: true)
      try draw("\(name)-large-text", size: size, page: page, textSize: .accessibility3)
      try draw("\(name)-english", size: size, page: page, texts: Example.english)
      try draw("\(name)-other-week", size: size, page: Example.page(at: morning, chosen: "2026-12-28"))
      try draw("\(name)-evening", size: size, now: "2026-11-13 21:10", page: Example.page(at: "2026-11-13 21:10"))
      try draw("\(name)-no-data", size: size, page: nil)
    }
  }

  private func draw(
    _ name: String, size: CGSize, now: String = "2026-11-11 10:20", page: WeekPage?,
    texts: WeekTexts = Example.french, isDark: Bool = false, isFlat: Bool = false,
    textSize: DynamicTypeSize = .large
  ) throws {
    let palette = WeekPalette(isDark: isDark, isFlat: isFlat)
    let entry = WeekEntry(date: Example.date(now), page: page, texts: texts)
    let view = WeekWidgetView(entry: entry, palette: palette)
      .frame(width: size.width, height: size.height)
      // The wallpaper that is seen through a tinted widget.
      .background(isFlat ? Color(red: 0.15, green: 0.25, blue: 0.35) : palette.surface)
      .clipShape(RoundedRectangle(cornerRadius: 22))
      .environment(\.colorScheme, isDark ? .dark : .light)
      .environment(\.dynamicTypeSize, textSize)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 3
    let image = try XCTUnwrap(renderer.uiImage, name)
    XCTAssertEqual(image.size.width, size.width, accuracy: 1, name)
    XCTAssertEqual(image.size.height, size.height, accuracy: 1, name)

    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    if let folder = ProcessInfo.processInfo.environment["WIDGET_IMAGES"] {
      let png = try XCTUnwrap(image.pngData())
      try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
  }
}
