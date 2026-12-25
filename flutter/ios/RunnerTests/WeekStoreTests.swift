import XCTest

final class WeekStoreTests: XCTestCase {
  private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  func testOnlyANewTextIsWritten() throws {
    let store = WeekStore(folder: folder)
    XCTAssertNil(store.read())
    XCTAssert(store.write("été"))
    XCTAssertEqual(store.read(), Data("été".utf8))
    XCTAssertFalse(store.write("été"))
    XCTAssert(store.write("{}"))
    let file = folder.appendingPathComponent("week.json")
    XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
  }

  func testWithoutTheAppGroup() {
    let store = WeekStore(folder: nil)
    XCTAssertNil(store.read())
    XCTAssertFalse(store.write("{}"))
  }
}
