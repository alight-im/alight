//! FSKit mount recovery accepts only the workspace's own Cairn volume.

import Foundation
import Testing

@testable import CairnExternalFramework

#if os(macOS)

  @Suite("FSKit mount recovery")
  struct FSKitProjectionTests {
    private func backingFolder(_ name: String) throws -> URL {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cairn-fskit-\(name)-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }

    @Test func theKernelTableReportsTheRootMount() {
      let root = mountEntry(at: URL(fileURLWithPath: "/", isDirectory: true))

      #expect(root?.type.isEmpty == false)
    }

    @Test func theBackingFoldersOwnCairnMountIsReused() throws {
      let backing = try backingFolder("own")
      defer { try? FileManager.default.removeItem(at: backing) }

      #expect(
        isCairnMount(
          type: fsKitShortName, source: backing.path(percentEncoded: false), backing: backing))
    }

    @Test func aCairnMountReachesTheSameBackingThroughALink() throws {
      let backing = try backingFolder("linked-backing")
      let link = FileManager.default.temporaryDirectory
        .appendingPathComponent("cairn-fskit-link-\(UUID().uuidString)", isDirectory: true)
      defer {
        try? FileManager.default.removeItem(at: backing)
        try? FileManager.default.removeItem(at: link)
      }
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: backing)

      #expect(
        isCairnMount(
          type: fsKitShortName, source: backing.path(percentEncoded: false), backing: link))
    }

    @Test func aCairnMountOfAnotherBackingIsNotReused() throws {
      let backing = try backingFolder("backing")
      let other = try backingFolder("other")
      defer {
        try? FileManager.default.removeItem(at: backing)
        try? FileManager.default.removeItem(at: other)
      }

      #expect(
        !isCairnMount(
          type: fsKitShortName, source: other.path(percentEncoded: false), backing: backing))
    }

    @Test func aForeignMountIsNotReused() throws {
      let backing = try backingFolder("foreign")
      defer { try? FileManager.default.removeItem(at: backing) }

      #expect(
        !isCairnMount(
          type: "apfs", source: backing.path(percentEncoded: false), backing: backing))
    }

    /// FSKit may put a synthesized resource name rather than a path in the
    /// mount table. That form cannot prove which backing folder it serves,
    /// so it must not condemn a Cairn mount whose type is right.
    @Test func aSynthesizedCairnSourceDoesNotCondemnTheMount() throws {
      let backing = try backingFolder("synthesized")
      defer { try? FileManager.default.removeItem(at: backing) }

      #expect(isCairnMount(type: fsKitShortName, source: "cairn", backing: backing))
    }
  }

#endif
