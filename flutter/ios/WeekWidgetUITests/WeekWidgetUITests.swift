import XCTest

/// Adds the large widget to the home screen of a simulator in English, then
/// taps it: only there does iOS itself draw the widget and open its links.
/// The images are attached to the results, and written in the folder
/// WIDGET_IMAGES for the CI.
@MainActor
final class WeekWidgetUITests: XCTestCase {
  private let app = XCUIApplication()
  private let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")

  func testTheWidgetOnTheHomeScreen() throws {
    do {
      try writeExample()
      try addWidget()
      try useWidget()
    } catch {
      try capture("home-failure")
      try save(Data(home.debugDescription.utf8), as: "home-failure.txt")
      throw error
    }
  }

  /// The app writes its own week when it starts: the example replaces it, and
  /// the app stays closed until a tap in the widget.
  private func writeExample() throws {
    app.launch()
    // Permissions asked at the first start would cover the home screen.
    for _ in 0..<3 where home.alerts.firstMatch.waitForExistence(timeout: 5) {
      home.alerts.buttons.firstMatch.tap()
    }
    app.terminate()

    let data = try XCTUnwrap(ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"])
    let groups = URL(fileURLWithPath: data).appendingPathComponent("Containers/Shared/AppGroup")
    let folder = try FileManager.default.contentsOfDirectory(at: groups, includingPropertiesForKeys: nil).first {
      let metadata = $0.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
      return NSDictionary(contentsOf: metadata)?["MCMMetadataIdentifier"] as? String == WeekStore.group
    }
    let example = try CurrentExample.text(at: Date())
    let store = WeekStore(folder: try XCTUnwrap(folder, "No App Group"))
    _ = store.write(example)
    XCTAssertEqual(store.read(), Data(example.utf8))
  }

  private func addWidget() throws {
    XCUIDevice.shared.press(.home)
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)).press(forDuration: 2)
    // The menu of the icon, when there was one here.
    if let edit = find(home.buttons, "Edit Home Screen", timeout: 3) { edit.tap() }
    // Until iOS 17 "Add Widget" is on the screen, then in the menu "Edit".
    if let edit = find(home.buttons, "Edit", timeout: 3) { edit.tap() }
    try XCTUnwrap(find(home.buttons, "Add Widget"), "No button to add a widget").tap()

    let search = home.searchFields.firstMatch
    XCTAssert(search.waitForExistence(timeout: 20))
    search.tap()
    search.typeText("TimeFix")
    let result = find(home.cells, "TimeFix") ?? find(home.staticTexts, "TimeFix")
    try XCTUnwrap(result, "Not in the gallery").tap()

    // The sizes are pages, the largest one is the last.
    XCTAssertNotNil(find(home.buttons, "Add Widget"))
    home.swipeLeft()
    home.swipeLeft()
    try capture("home-gallery")
    try XCTUnwrap(find(home.buttons, "Add Widget"), "No button to add this size").tap()
    if let done = find(home.buttons, "Done") { done.tap() } else { XCUIDevice.shared.press(.home) }
  }

  private func useWidget() throws {
    let next = try XCTUnwrap(find(home.descendants(matching: .any), "Next week", timeout: 60), "No widget")
    try capture("home-week")

    tap(next)
    let back = find(home.descendants(matching: .any), "Back to this week", timeout: 30)
    try capture("home-next-week")
    tap(try XCTUnwrap(back, "The arrow does nothing"))

    let event = find(home.descendants(matching: .any), "Dentiste, ", timeout: 30)
    tap(try XCTUnwrap(event, "No event"))
    XCTAssert(app.wait(for: .runningForeground, timeout: 60), "An event does not open the app")
    // Flutter draws its first page after the start.
    sleep(10)
    try capture("app-event")

    // The same with the app already running.
    XCUIDevice.shared.press(.home)
    let today = find(home.descendants(matching: .any), "Today, ", timeout: 30)
    tap(try XCTUnwrap(today, "No header for today"))
    XCTAssert(app.wait(for: .runningForeground, timeout: 60), "A day does not open the app")
    sleep(5)
    try capture("app-day")
  }

  /// The first visible element whose label is `label` (alone, after a space as
  /// in " Add Widget", or as the beginning of a longer text ending in ", ").
  private func find(_ query: XCUIElementQuery, _ label: String, timeout: TimeInterval = 10) -> XCUIElement? {
    let format = label.hasSuffix(", ") ? "label BEGINSWITH %@" : "label MATCHES[c] %@"
    let value = label.hasSuffix(", ") ? label : "\\s*\(label)\\s*"
    let matches = query.matching(NSPredicate(format: format, value))
    guard matches.firstMatch.waitForExistence(timeout: timeout) else { return nil }
    return matches.allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch
  }

  /// At a point: what is in a widget is not always said to be ready for a tap.
  private func tap(_ element: XCUIElement) {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
  }

  private func capture(_ name: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    try save(screenshot.pngRepresentation, as: "\(name).png")
  }

  private func save(_ data: Data, as name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["WIDGET_IMAGES"] else { return }
    try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
  }
}
