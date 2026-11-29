import Foundation
import KwiftDB
import Testing

/// Opening a database directory is exclusive across every opener, including
/// another store in this same process.
@Suite("Store directory lock")
struct StoreDirectoryLockTests {
  @Test("a second store in the same process refuses the directory")
  func sameProcessSecondStoreRefused() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-lock-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    let first = try Database(directory: root)
    #expect(throws: KwiftDBError.self) { _ = try Database(directory: root) }
    try await first.close()
    let reopened = try Database(directory: root)
    try await reopened.close()
  }
}
