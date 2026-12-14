//! FSKit mount recovery accepts only the workspace's own Cairn volume.

import Foundation
import Testing

@testable import CairnExternalFramework

#if os(macOS)
  import Darwin

  @Suite("FSKit mount recovery")
  struct FSKitProjectionTests {
    /// Run against a disposable mounted workspace with the signed extension.
    /// A single resident symlink used to interrupt refresh with EINVAL.
    @available(macOS 27.0, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_TEST_FSKIT_ROOT"] != nil))
    func refreshWithResidentSymbolicLinks() throws {
      let path = try #require(ProcessInfo.processInfo.environment["CAIRN_TEST_FSKIT_ROOT"])
      let physical = try #require(realpath(path, nil))
      defer { free(physical) }
      let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
      try #require(mountEntry(at: root)?.type == fsKitShortName)
      let folder = root.appendingPathComponent("refresh-\(UUID().uuidString)", isDirectory: true)
      let files = FileManager.default
      try files.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? files.removeItem(at: folder) }
      let target = folder.appendingPathComponent("target")
      let content = Data("live".utf8)
      try content.write(to: target)
      let handle = try FileHandle(forReadingFrom: target)
      defer { try? handle.close() }
      let links = 1_000
      for i in 0..<links {
        let link = folder.appendingPathComponent("link-\(i)")
        let destination = i.isMultiple(of: 2) ? "target" : "missing"
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
        try #require(try files.destinationOfSymbolicLink(atPath: link.path) == destination)
      }
      var reply: UInt8 = 0
      let elapsed = try ContinuousClock().measure {
        let count = getxattr(root.path, FSKitProjection.refreshAttribute, &reply, 1, 0, 0)
        if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try #require(count == 1 && reply == 1)
      }
      print("FSKit cache refresh with \(links) symbolic links took \(elapsed)")
      #expect(try handle.readToEnd() == content)
      #expect(try Data(contentsOf: folder.appendingPathComponent("link-0")) == content)
    }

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

    @Test func kernelFileURLsIdentifyOnlyTheMatchingBacking() throws {
      let directory = try backingFolder("workspace with spaces")
      defer { try? FileManager.default.removeItem(at: directory) }
      let other = directory.appendingPathComponent("other", isDirectory: true)
      try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
      #expect(isCairnMount(type: fsKitShortName, source: directory.absoluteString, backing: directory))
      #expect(!isCairnMount(type: fsKitShortName, source: other.absoluteString, backing: directory))
      #expect(!isCairnMount(type: fsKitShortName, source: "file://elsewhere/volume", backing: directory))
    }

    @Test func theExtensionChecksTheRegisteredBackingBeforeLoading() throws {
      let directory = try backingFolder("registry")
      defer { try? FileManager.default.removeItem(at: directory) }
      let store = LocalStore(home: directory)
      let projection = FSKitProjection(store: store)
      let files = store.workspacesDirectory.appendingPathComponent("abcd.files", isDirectory: true)
      try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
      var state = WorkspaceState(
        id: "abcd", repo: "repo", root: directory.appendingPathComponent("root").path,
        base: 1, files: files.path, projection: .fskit)
      try store.saveWorkspace(state)
      #expect(projection.workspace(forBackingFolder: files)?.id == state.id)
      let other = directory.appendingPathComponent("abcd.files", isDirectory: true)
      try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
      #expect(projection.workspace(forBackingFolder: other) == nil)
      state.projection = .folder
      try store.saveWorkspace(state)
      #expect(projection.workspace(forBackingFolder: files) == nil)
    }

    @Test func failedRemountLeavesLocalFilesVisible() async throws {
      let directory = try backingFolder("occupied")
      defer { try? FileManager.default.removeItem(at: directory) }
      let store = LocalStore(home: directory)
      let projection = FSKitProjection(store: store)
      let files = store.workspacesDirectory.appendingPathComponent("abcd.files", isDirectory: true)
      let root = directory.appendingPathComponent("occupied", isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let local = root.appendingPathComponent("edit")
      try Data("keep".utf8).write(to: local)
      let state = WorkspaceState(id: "abcd", repo: "repo", root: root.path, base: 1, files: files.path, projection: .fskit)
      let mount = Workspace(api: HistoryApi([:]), cache: BlobCache(directory: store.blobsDirectory),
        state: state, platform: projection, store: store)
      await #expect(throws: ClientError.self) { _ = try await projection.connect(workspace: mount) }
      #expect(try Data(contentsOf: local) == Data("keep".utf8))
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
