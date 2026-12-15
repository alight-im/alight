//! The file operations build tools make inside a workspace (SwiftPM,
//! swift-build, Xcode, git), through the core both file systems serve
//! (`Backing`): files removed or replaced while still open, hard links,
//! extended attributes, named pipes and sockets, preallocation, times on
//! links, executables, and renames that cost the moved subtree only.

import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Serves blobs from memory.
private actor BlobsInMemory: WorkspaceApi {
  var contents: [String: Data] = [:]
  var trees: [String: [ViewEntry]] = [:]
  private(set) var downloads = 0

  func put(_ bytes: Data) -> String {
    let id = blobId(of: bytes)
    contents[id] = bytes
    return id
  }

  func putTree(_ id: String, entries: [ViewEntry]) {
    trees[id] = entries
  }

  func get(_ path: String) async throws -> JSONValue {
    if path.contains("/trees/"), let id = path.components(separatedBy: "/trees/").last {
      return .object([
        "entries": .array((trees[id] ?? []).map { entry in
          .object([
            "name": .string(entry.name),
            "kind": .string(entry.kind),
            "id": .string(entry.id),
            "executable": .bool(entry.executable),
            "size": entry.size.map { .number(Double($0)) } ?? .null,
          ])
        })
      ])
    }
    return .null
  }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    downloads += 1
    guard let bytes = contents[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

/// A backing folder in a scratch directory, served the way the FSKit
/// volume serves it (inode numbers in memory).
private struct BackingFixture {
  let scratch: URL
  let files: URL
  let api = BlobsInMemory()
  let backing: Backing

  init() throws {
    scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-build-ops-\(UUID().uuidString)", isDirectory: true)
    files = scratch.appendingPathComponent("workspace.files", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let workspace = Workspace(
      api: api, cache: BlobCache(directory: store.blobsDirectory),
      state: WorkspaceState(
        id: "00000000000000bb", repo: "tessera", root: files.path(percentEncoded: false), base: 1),
      store: store)
    backing = Backing(workspace: workspace, files: files, persistentInodes: false)
  }

  func remove() {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove \(scratch.path(percentEncoded: false)): \(error)")
    }
  }

  /// A new file `name` at the root holding `text`; its inode.
  func makeFile(_ name: String, _ text: String, mode: UInt32 = 0o644) async throws -> UInt64 {
    let path = try await backing.create(
      Backing.rootInode, name: name, mode: mode, exclusive: true, truncate: false)
    let inode = await backing.inode(for: path)
    try await backing.write(inode, offset: 0, data: Data(text.utf8))
    return inode
  }

  func contents(of inode: UInt64) async throws -> String {
    String(decoding: try await backing.read(inode, offset: 0, size: 1 << 16), as: UTF8.self)
  }

  func exists(_ name: String) throws -> Bool {
    try FileStat.lookup(files.appendingPathComponent(name)) != nil
  }

  func orphanFiles() -> [String] {
    listDirectory(backing.orphanFolder) ?? []
  }
}

/// The POSIX code a failure carries to the kernel.
private func code(of body: () async throws -> Void) async -> Int32? {
  do {
    try await body()
    return nil
  } catch {
    return posixErrorCode(of: error)
  }
}

@Suite("build file operations")
struct BuildFileOperationsTests {
  @Test func repeatedQuarantinePreservesTheExactMarkAndCreationPolicy() {
    let name = "com.apple.quarantine"
    let mark = Data("0086;12345678;CairnFileSystem;".utf8)
    #expect(quarantineAlreadyApplied(name, mark, .set, current: mark))
    #expect(quarantineAlreadyApplied(name, mark, .replace, current: mark))
    let different = Data("0086;12345679;CairnFileSystem;".utf8)
    #expect(!quarantineAlreadyApplied(name, different, .set, current: mark))
    #expect(!quarantineAlreadyApplied(name, Data(mark.dropFirst()), .replace, current: mark))
    var reads = 0
    func missing() throws -> Data {
      reads += 1
      throw FileSystemFailure(noAttributeCode, "absent")
    }
    #expect(!quarantineAlreadyApplied(name, mark, .create, current: try missing()))
    #expect(!quarantineAlreadyApplied(name, mark, .remove, current: try missing()))
    #expect(!quarantineAlreadyApplied(name, Data(), .set, current: try missing()))
    #expect(reads == 0)
    #expect(!quarantineAlreadyApplied(name, mark, .replace, current: try missing()))
    #expect(reads == 1)
  }

  @Test func deniedCopyPreservesOnlyANewerAutomaticMarkFromTheSameProvider() {
    let name = "com.apple.quarantine"
    let source = Data("0086;6b213078;CairnFileSystem;".utf8)
    let newer = Data("0086;6b214dd2;CairnFileSystem;".utf8)
    for policy in [Backing.AttributeWrite.set, .replace] {
      #expect(preservesCairnQuarantine(name, source, policy, failure: EPERM, current: newer))
      #expect(!preservesCairnQuarantine(name, newer, policy, failure: EPERM, current: source))
    }
    for invalid in [
      "", "0086;6b214dd2;Browser;", "0086;6b214dd2;CairnFileSystem;event",
      "0087;6b214dd2;CairnFileSystem;", "0086;zzzzzzzz;CairnFileSystem;",
    ] {
      let mark = Data(invalid.utf8)
      #expect(!preservesCairnQuarantine(name, mark, .set, failure: EPERM, current: newer))
      #expect(!preservesCairnQuarantine(name, source, .set, failure: EPERM, current: mark))
    }
    #expect(!preservesCairnQuarantine(name, source, .set, failure: EIO, current: newer))
    #expect(!preservesCairnQuarantine("user.other", source, .set, failure: EPERM, current: newer))
    #expect(!preservesCairnQuarantine(name, source, .create, failure: EPERM, current: newer))
    #expect(!preservesCairnQuarantine(name, source, .remove, failure: EPERM, current: newer))
    func unreadable() throws -> Data { throw FileSystemFailure(EIO, "unreadable") }
    #expect(!preservesCairnQuarantine(name, source, .set, failure: EPERM, current: try unreadable()))
  }

  @Test func quarantineComparisonAtScale() {
    let mark = Data("0086;12345678;CairnFileSystem;".utf8)
    var reads = 0
    func read() -> Data {
      reads += 1
      return mark
    }
    var matched = 0
    let elapsed = ContinuousClock().measure {
      for i in 0..<100_000 {
        let name = i.isMultiple(of: 2) ? "com.apple.quarantine" : "user.example"
        if quarantineAlreadyApplied(name, mark, .set, current: read()) { matched += 1 }
      }
    }
    #expect(matched == 50_000)
    #expect(reads == matched)
    print("Extended attribute comparisons \(elapsed)")
    let newer = Data("0086;12345679;CairnFileSystem;".utf8)
    var preserved = 0
    let denied = ContinuousClock().measure {
      for _ in 0..<50_000 {
        if preservesCairnQuarantine("com.apple.quarantine", mark, .set, failure: EPERM, current: newer) {
          preserved += 1
        }
      }
    }
    #expect(preserved == 50_000)
    print("Denied quarantine comparisons \(denied)")
  }

  @Test func aRestrictiveCreationModeDoesNotRevokeTheCreatingWrite() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let backing = fixture.backing
    let path = try await backing.create(Backing.rootInode, name: "moving", mode: 0,
                                        exclusive: true, truncate: false, keepCreationOpen: true)
    let inode = await backing.inode(for: path)
    try await backing.write(inode, offset: 0, data: Data("contents".utf8))
    try await backing.set(inode, size: 7, mode: nil, accessed: nil, modified: nil)
    await backing.finishCreation(inode)
    if getuid() != 0 {
      await #expect(throws: FileSystemFailure.self) {
        try await backing.write(inode, offset: 0, data: Data("x".utf8))
      }
    }
    try await backing.set(inode, size: nil, mode: 0o600, accessed: nil, modified: nil)
    #expect(try await fixture.contents(of: inode) == "content")
  }

  // MARK: removed while open

  /// FSKit: `removeItem` takes the name only; the item reads, writes and
  /// reports its size until it is let go, and nothing is left after.
  @Test func testRemovedFileKeepsItsContentsUntilReleased() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("scratch.o", "abc")
    try await fixture.backing.remove(Backing.rootInode, name: "scratch.o", keeping: .keepUntilReleased)

    #expect(try !fixture.exists("scratch.o"), "the name is gone at once")
    #expect(await fixture.backing.linkCount(ofInode: inode) == 0)
    try await fixture.backing.write(inode, offset: 3, data: Data("def".utf8))
    #expect(try await fixture.contents(of: inode) == "abcdef")
    let orphan = try await fixture.backing.location(ofInode: inode)
    #expect(orphan.path == nil)
    #expect(try FileStat.lookup(orphan.full)?.size == 6, "fstat still sees the file")
    try await fixture.backing.set(inode, size: 2, mode: 0o600, accessed: nil, modified: nil)
    #expect(try await fixture.contents(of: inode) == "ab")

    await fixture.backing.releaseOrphan(inode)
    #expect(fixture.orphanFiles().isEmpty, "the contents go once the item is let go")
    #expect(await code { _ = try await fixture.backing.location(ofInode: inode) } == ENOENT)
  }

  /// FUSE: a file removed while open keeps its contents until the last
  /// `release`; one not open goes at once.
  @Test func testUnlinkWhileOpenKeepsContentsUntilTheLastRelease() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let open = try await fixture.makeFile("open.txt", "still here")
    let closed = try await fixture.makeFile("closed.txt", "gone")
    try await fixture.backing.open(open)
    try await fixture.backing.open(open)

    try await fixture.backing.unlink(Backing.rootInode, name: "open.txt")
    try await fixture.backing.unlink(Backing.rootInode, name: "closed.txt")
    #expect(try !fixture.exists("open.txt"))
    #expect(fixture.orphanFiles() == ["\(open)"], "only the open file waits")
    #expect(await code { _ = try await fixture.backing.location(ofInode: closed) } == ENOENT)

    await fixture.backing.release(open)
    #expect(try await fixture.contents(of: open) == "still here", "one open is left")
    await fixture.backing.release(open)
    #expect(fixture.orphanFiles().isEmpty)
  }

  /// FUSE's kernel lookup references are independent of opens: forgetting
  /// the last reference does not remove the orphan while an open remains,
  /// and the final open release does.
  @Test func testARemovedFileSurvivesForgetWhileOpen() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("used.txt", "still here")
    await fixture.backing.retainInode(inode)
    try await fixture.backing.open(inode)
    try await fixture.backing.unlink(Backing.rootInode, name: "used.txt", keeping: .keepWhileUsed)

    await fixture.backing.releaseInode(inode, lookups: 1)
    let afterForget = fixture.orphanFiles()
    await fixture.backing.release(inode)

    #expect(afterForget == ["\(inode)"] && fixture.orphanFiles().isEmpty)
  }

  /// The same race in the other order: the final close does not remove a
  /// file the kernel still references; its later forget does.
  @Test func testARemovedFileSurvivesCloseWhileReferenced() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("referenced.txt", "still here")
    await fixture.backing.retainInode(inode)
    try await fixture.backing.open(inode)
    try await fixture.backing.unlink(
      Backing.rootInode, name: "referenced.txt", keeping: .keepWhileUsed)

    await fixture.backing.release(inode)
    let afterClose = fixture.orphanFiles()
    await fixture.backing.releaseInode(inode, lookups: 1)

    #expect(afterClose == ["\(inode)"] && fixture.orphanFiles().isEmpty)
  }

  /// Lookup references balance by count: forgetting one of two does not
  /// finish the inode, forgetting the second does.
  @Test func testForgetReleasesOnlyTheLastLookupReference() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("counted.txt", "still here")
    await fixture.backing.retainInode(inode)
    await fixture.backing.retainInode(inode)
    try await fixture.backing.unlink(Backing.rootInode, name: "counted.txt", keeping: .keepWhileUsed)

    await fixture.backing.releaseInode(inode, lookups: 1)
    let afterFirstForget = fixture.orphanFiles()
    await fixture.backing.releaseInode(inode, lookups: 1)

    #expect(afterFirstForget == ["\(inode)"] && fixture.orphanFiles().isEmpty)
  }

  /// The kernel's batch forget finishes every inode it holds, as one batch.
  @Test func testABatchForgetReleasesEveryFinishedOrphan() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    var batch: [(inode: UInt64, lookups: UInt64)] = []
    for index in 0..<8 {
      let name = "batch-\(index).o"
      let inode = try await fixture.makeFile(name, "still here")
      await fixture.backing.retainInode(inode)
      try await fixture.backing.unlink(Backing.rootInode, name: name, keeping: .keepWhileUsed)
      batch.append((inode: inode, lookups: 1))
    }

    await fixture.backing.releaseInodes(batch)

    #expect(fixture.orphanFiles().isEmpty)
  }

  /// An atomic save (`rename` over a file someone has open) leaves the
  /// reader on the old contents and the name on the new; the replacement
  /// is still a single `rename`.
  @Test func testRenameOverAnOpenFileKeepsTheReplacedContents() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let old = try await fixture.makeFile("Module.swiftmodule", "old")
    let staged = try await fixture.makeFile("Module.swiftmodule.tmp", "new")

    try await fixture.backing.rename(
      Backing.rootInode, name: "Module.swiftmodule.tmp", toParent: Backing.rootInode,
      name: "Module.swiftmodule", keeping: .keepUntilReleased)

    #expect(try await fixture.contents(of: old) == "old")
    #expect(try await fixture.contents(of: staged) == "new")
    #expect(await fixture.backing.inode(for: "Module.swiftmodule") == staged)
    #expect(try !fixture.exists("Module.swiftmodule.tmp"))
    await fixture.backing.releaseOrphan(old)
    #expect(fixture.orphanFiles().isEmpty)

    // Without a reader to keep it for, a replaced file just goes.
    let third = try await fixture.makeFile("next.tmp", "third")
    try await fixture.backing.rename(
      Backing.rootInode, name: "next.tmp", toParent: Backing.rootInode,
      name: "Module.swiftmodule", keeping: .discard)
    #expect(fixture.orphanFiles().isEmpty)
    #expect(try await fixture.contents(of: third) == "third")
    #expect(await code { _ = try await fixture.backing.location(ofInode: staged) } == ENOENT)
  }

  /// Renaming a dataless tree is metadata only: the sparse files and their
  /// blob markers move together, and reading one afterwards downloads it
  /// under its new name. Hydrating the whole tree first would make moving a
  /// large build tree cost its full contents and can wedge behind a dead
  /// server even though no byte needed to move.
  @Test func testRenameOfAPlaceholderTreeMovesItWithoutDownloading() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let contents = Data("object bytes".utf8)
    let id = await fixture.api.put(contents)
    let source = fixture.files.appendingPathComponent("tree", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try writePlaceholders(
      in: source,
      entries: [ViewEntry(name: "inner.o", kind: "file", id: id, size: UInt64(contents.count))])
    let inode = await fixture.backing.inode(for: "tree/inner.o")

    try await fixture.backing.rename(
      Backing.rootInode, name: "tree", toParent: Backing.rootInode, name: "moved")

    let moved = fixture.files.appendingPathComponent("moved/inner.o")
    #expect(placeholderBlob(moved) == id)
    #expect(await fixture.api.downloads == 0)
    #expect(await fixture.backing.inode(for: "moved/inner.o") == inode)
    #expect(try await fixture.backing.read(inode, offset: 0, size: UInt32(contents.count)) == contents)
    #expect(await fixture.api.downloads == 1)
  }

  /// An unfilled folder's tree id is immutable, so it survives a rename.
  /// Enumerating it at the new name fills that same tree; listing the new
  /// repository path instead would invent an empty folder where the move
  /// destination does not exist at the base.
  @Test func testRenamedUnfilledFolderFillsByImmutableTreeId() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let contents = Data("nested object".utf8)
    let blob = await fixture.api.put(contents)
    let tree = String(repeating: "a", count: 64)
    await fixture.api.putTree(tree, entries: [
      ViewEntry(name: "inner.o", kind: "file", id: blob, size: UInt64(contents.count))
    ])
    let source = fixture.files.appendingPathComponent("tree", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try setXattr(source, BackingAttributes.unfilled, Data(tree.utf8))

    try await fixture.backing.rename(
      Backing.rootInode, name: "tree", toParent: Backing.rootInode, name: "moved")
    try await fixture.backing.fill("moved")

    #expect(placeholderBlob(fixture.files.appendingPathComponent("moved/inner.o")) == blob)
    #expect(!hasXattr(fixture.files.appendingPathComponent("moved", isDirectory: true), BackingAttributes.unfilled))
  }

  /// A new mount starts with no orphans left from the last one.
  @Test func testClearingOrphansRemovesWhatAnEarlierMountLeft() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    _ = try await fixture.makeFile("left.txt", "x")
    try await fixture.backing.unlink(Backing.rootInode, name: "left.txt", keeping: .keepUntilReleased)
    #expect(fixture.orphanFiles().count == 1)
    try fixture.backing.clearOrphans()
    #expect(fixture.orphanFiles().isEmpty)
    try fixture.backing.clearOrphans()
  }

  // MARK: hard links

  /// `link`: both names are one file; removing the first keeps the second.
  @Test func testHardLinkSharesContentsAndOutlivesTheFirstName() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("objects.pack", "pack")
    let linkPath = try await fixture.backing.link(inode, toParent: Backing.rootInode, name: "linked.pack")
    #expect(linkPath == "linked.pack")
    #expect(await fixture.backing.inode(for: "linked.pack") == inode, "one item, two names")
    #expect(await fixture.backing.linkCount(ofInode: inode) == 2)
    #expect(try FileStat.lookup(fixture.files.appendingPathComponent("linked.pack"))?.links == 2)

    try await fixture.backing.write(inode, offset: 4, data: Data("-1".utf8))
    let linkedData = try Data(contentsOf: fixture.files.appendingPathComponent("linked.pack"))
    #expect(String(decoding: linkedData, as: UTF8.self) == "pack-1")

    try await fixture.backing.unlink(Backing.rootInode, name: "objects.pack", keeping: .keepUntilReleased)
    #expect(fixture.orphanFiles().isEmpty, "another name still holds the file")
    #expect(try await fixture.backing.path(ofInode: inode) == "linked.pack")
    #expect(try await fixture.contents(of: inode) == "pack-1")
    #expect(await code {
      _ = try await fixture.backing.link(Backing.rootInode, toParent: Backing.rootInode, name: "root")
    } == EPERM, "folders have no hard links")
    #expect(await code {
      _ = try await fixture.backing.link(inode, toParent: Backing.rootInode, name: "linked.pack")
    } == EEXIST)
  }

  /// A placeholder comes down before it gains a second name, so both names
  /// share the real file.
  @Test func testHardLinkOfAPlaceholderDownloadsItFirst() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let contents = Data("let x = 1\n".utf8)
    let id = await fixture.api.put(contents)
    try writePlaceholders(
      in: fixture.files,
      entries: [ViewEntry(name: "x.swift", kind: "file", id: id, size: UInt64(contents.count))])
    let inode = await fixture.backing.inode(for: "x.swift")
    _ = try await fixture.backing.link(inode, toParent: Backing.rootInode, name: "y.swift")
    #expect(placeholderBlob(fixture.files.appendingPathComponent("x.swift")) == nil)
    #expect(try Data(contentsOf: fixture.files.appendingPathComponent("y.swift")) == contents)
  }

  // MARK: extended attributes

  /// Attributes live on the backing file (no AppleDouble `._` files), keep
  /// `setxattr`'s create and replace rules, and Cairn's own stay hidden.
  @Test func testExtendedAttributesLiveOnTheBackingFileAndHideCairnsOwn() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("build", "")
    let value = Data("1".utf8)
    let name = "user.com.example.build"
    try await fixture.backing.setExtendedAttribute(named: name, to: value, ofInode: inode, .create)
    #expect(try await fixture.backing.extendedAttribute(named: name, ofInode: inode) == value)
    let names = try await fixture.backing.extendedAttributeNames(ofInode: inode)
    #expect(names.contains(name))
    #expect(!names.contains(where: Backing.isReservedAttribute))
    #expect(try !fixture.exists("._build"))
    #expect(await code {
      try await fixture.backing.setExtendedAttribute(named: name, to: value, ofInode: inode, .create)
    } == EEXIST)
    #expect(await code {
      try await fixture.backing.setExtendedAttribute(named: "user.com.example.absent", to: value, ofInode: inode, .replace)
    } == noAttributeCode)
    try await fixture.backing.setExtendedAttribute(named: name, to: nil, ofInode: inode, .remove)
    #expect(await code {
      _ = try await fixture.backing.extendedAttribute(named: name, ofInode: inode)
    } == noAttributeCode)

    #expect(await code {
      try await fixture.backing.setExtendedAttribute(
        named: BackingAttributes.blob, to: value, ofInode: inode, .set)
    } == EPERM)
    let contents = Data("data".utf8)
    let id = await fixture.api.put(contents)
    try writePlaceholders(
      in: fixture.files,
      entries: [ViewEntry(name: "remote.txt", kind: "file", id: id, size: UInt64(contents.count))])
    let placeholder = await fixture.backing.inode(for: "remote.txt")
    #expect(
      !(try await fixture.backing.extendedAttributeNames(ofInode: placeholder))
        .contains(where: Backing.isReservedAttribute))
    #expect(await code {
      _ = try await fixture.backing.extendedAttribute(named: BackingAttributes.blob, ofInode: placeholder)
    } == noAttributeCode)
  }

  /// A placeholder's attributes come along when it is downloaded.
  @Test func testDownloadingAPlaceholderKeepsItsExtendedAttributes() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let contents = Data("data".utf8)
    let id = await fixture.api.put(contents)
    try writePlaceholders(
      in: fixture.files,
      entries: [ViewEntry(name: "tagged.txt", kind: "file", id: id, size: UInt64(contents.count))])
    let inode = await fixture.backing.inode(for: "tagged.txt")
    try await fixture.backing.setExtendedAttribute(
      named: "user.com.example.tag", to: Data("t".utf8), ofInode: inode, .set)
    try await fixture.backing.write(inode, offset: 4, data: Data("!".utf8))
    #expect(placeholderBlob(fixture.files.appendingPathComponent("tagged.txt")) == nil)
    #expect(try await fixture.contents(of: inode) == "data!")
    #expect(
      try await fixture.backing.extendedAttribute(named: "user.com.example.tag", ofInode: inode)
        == Data("t".utf8))
  }

  // MARK: pipes, sockets, preallocation, times, modes

  /// Pipes and socket names keep their kind and permissions in the backing folder.
  @Test func testNamedPipesAndSocketsAreNodes() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let pipe = try await fixture.backing.makeNode(Backing.rootInode, name: "pipe", kind: .fifo, mode: 0o600)
    let socket = try await fixture.backing.makeNode(
      Backing.rootInode, name: "daemon.sock", kind: .socket, mode: 0o700)
    for (path, kind, mode) in [(pipe, SpecialNode.fifo, 0o600), (socket, .socket, 0o700)] {
      var raw = stat()
      let full = fixture.files.appendingPathComponent(path)
      #expect(lstat(full.path(percentEncoded: false), &raw) == 0)
      #expect(Int(raw.st_mode & 0o7777) == mode)
      #expect(Backing.specialNode(at: full, fileType: raw.st_mode & S_IFMT) == kind)
    }
    let socketInode = await fixture.backing.inode(for: socket)
    #expect(
      !(try await fixture.backing.extendedAttributeNames(ofInode: socketInode))
        .contains(Backing.socketAttribute), "the socket mark is Cairn's own")
    #expect(await code {
      _ = try await fixture.backing.makeNode(Backing.rootInode, name: "pipe", kind: .fifo, mode: 0o600)
    } == EEXIST)
    // `touch` on a pipe sets its times without opening it.
    let pipeInode = await fixture.backing.inode(for: pipe)
    let when = Date(timeIntervalSince1970: 1_000_000_000)
    try await fixture.backing.set(pipeInode, size: nil, mode: nil, accessed: when, modified: when)
    #expect(try FileStat.lookup(fixture.files.appendingPathComponent(pipe))?.modifiedSeconds == 1_000_000_000)
  }

  /// `F_PREALLOCATE` reserves space without changing the size.
  @Test func testPreallocationReservesSpaceAndKeepsTheSize() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("output.o", "header")
    let reserved = try await fixture.backing.preallocate(
      inode, length: 1 << 20, allOrNothing: true, contiguous: false)
    #expect(reserved >= 1 << 20)
    #expect(try FileStat.lookup(fixture.files.appendingPathComponent("output.o"))?.size == 6)
  }

  /// Times set on a symbolic link set the link's own, never its target's.
  @Test func testSettingTimesOnALinkLeavesItsTarget() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let target = try await fixture.makeFile("target.txt", "t")
    let before = try #require(try FileStat.lookup(fixture.files.appendingPathComponent("target.txt")))
    let link = try await fixture.backing.symlink(Backing.rootInode, name: "debug", target: "target.txt")
    let linkInode = await fixture.backing.inode(for: link)
    let when = Date(timeIntervalSince1970: 1_234_567_890)
    try await fixture.backing.set(linkInode, size: nil, mode: nil, accessed: when, modified: when)
    #expect(try FileStat.lookup(fixture.files.appendingPathComponent("debug"))?.modifiedSeconds == 1_234_567_890)
    #expect(
      try FileStat.lookup(fixture.files.appendingPathComponent("target.txt"))?.modifiedSeconds
        == before.modifiedSeconds)
    #expect(try await fixture.contents(of: target) == "t")
  }

  /// A linker's output keeps its executable mode (no umask in between) and
  /// runs; an exclusive create of a name that is there fails with EEXIST.
  @Test func testCreatedExecutablesKeepTheirModeAndRun() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    let inode = try await fixture.makeFile("tool", "#!/bin/sh\nexit 7\n", mode: 0o775)
    let full = fixture.files.appendingPathComponent("tool")
    #expect(try FileStat.lookup(full)?.mode == 0o775)
    let process = Process()
    process.executableURL = full
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 7)
    #expect(await code {
      _ = try await fixture.backing.create(
        Backing.rootInode, name: "tool", mode: 0o644, exclusive: true, truncate: false)
    } == EEXIST)
    let folder = try await fixture.backing.mkdir(Backing.rootInode, name: "Products", mode: 0o750)
    #expect(try FileStat.lookup(fixture.files.appendingPathComponent(folder))?.mode == 0o750)
    #expect(try await fixture.contents(of: inode).hasPrefix("#!"))
  }

  /// Build folders nest deep and use long names.
  @Test func testDeepTreesAndLongNames() async throws {
    let fixture = try BackingFixture()
    defer { fixture.remove() }
    var parentInode = Backing.rootInode
    for level in 0 ..< 30 {
      let path = try await fixture.backing.mkdir(parentInode, name: "Intermediates-\(level)", mode: 0o755)
      parentInode = await fixture.backing.inode(for: path)
    }
    let longName = String(repeating: "n", count: 255)
    let path = try await fixture.backing.create(
      parentInode, name: longName, mode: 0o644, exclusive: true, truncate: false)
    #expect(path.split(separator: "/").count == 31)
    #expect(try FileStat.lookup(fixture.backing.fullPath(path)) != nil)
  }

  // MARK: renames at scale

  /// A rename moves the numbers under it, wherever a folder on the way has
  /// no number of its own.
  @Test func testInodeJournalRenameReachesPathsUnderUnnumberedFolders() async {
    let journal = InodeJournal(journal: nil)
    let deep = await journal.number(for: "a/b/c.o")
    let near = await journal.number(for: "a/d.o")
    await journal.rename(from: "a", to: "z")
    #expect(await journal.path(of: deep) == "z/b/c.o")
    #expect(await journal.path(of: near) == "z/d.o")
    #expect(await journal.existingNumber(for: "a/b/c.o") == nil)
    await journal.forget("z/b/c.o")
    await journal.rename(from: "z", to: "y")
    #expect(await journal.path(of: near) == "y/d.o")
  }

  /// With a large workspace already numbered, each rename costs what it
  /// moves: thousands of renames stay fast however many paths are known.
  @Test func testInodeJournalRenameCostIsIndependentOfKnownPaths() async {
    let journal = InodeJournal(journal: nil)
    for folder in 0 ..< 400 {
      for file in 0 ..< 500 {
        _ = await journal.number(for: "Sources/Module\(folder)/File\(file).swift")
      }
    }
    var numbers: [UInt64] = []
    for index in 0 ..< 2_000 {
      numbers.append(await journal.number(for: ".build/out/object-\(index).o.tmp"))
    }
    let clock = ContinuousClock()
    let elapsed = await clock.measure {
      for index in 0 ..< 2_000 {
        await journal.rename(from: ".build/out/object-\(index).o.tmp", to: ".build/out/object-\(index).o")
      }
    }
    #expect(await journal.path(of: numbers[1_999]) == ".build/out/object-1999.o")
    // Scanning 200,000 known paths per rename took minutes for these.
    #expect(elapsed < .seconds(2), "2,000 renames took \(elapsed)")
  }
}
