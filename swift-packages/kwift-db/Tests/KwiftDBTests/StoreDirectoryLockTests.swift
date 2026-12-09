import Foundation
@testable import KwiftDB
import Testing
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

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

  #if !os(Windows) && !os(WASI)
    @Test("a closed store frees its directory even while a spawning child holds a copy of the lock")
    func closeFreesDirectoryWhileLockDescriptorIsShared() async throws {
      let root = FileManager.default.temporaryDirectory.appending(path: "store-lock-shared-\(UUID().uuidString)")
      defer {
        do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
      }
      let store = try Store(directory: root)
      // A child process being spawned holds a copy of every descriptor until
      // its exec closes it; a duplicate is that copy, held as long as needed.
      let descriptor = try #require(await store.directoryLockDescriptor)
      let copy = dup(descriptor)
      #expect(copy >= 0)
      defer { _ = close(copy) }
      try await store.close()
      let reopened = try Store(directory: root)
      try await reopened.close()
    }
  #endif
}
