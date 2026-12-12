#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

#if os(macOS)
private typealias ControlLength = socklen_t
#else
private typealias ControlLength = Int
#endif

@testable import TarwinHostFolder

struct Shares: ReadOnlyShares {
  var input: [UInt8] = [], output: [UInt8] = []
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    share == 1 && length == input.count ? input : nil
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard share == 2, bytes.count <= capacity else { return false }
    output = bytes
    return true
  }
}

final class HostFolderTests: XCTestCase {
  var dir = "", outside = ""
  var v: HostFolderVolume!
  var shares = Shares()
  var nextID: UInt64 = 1

  override func setUp() {
    dir = tempDir()
    outside = tempDir()
    mkdir(dir + "/docs", 0o755)
    writeFile(dir + "/docs/a.txt", "alpha")
    writeFile(outside + "/secret", "nope")
    symlink(outside + "/secret", dir + "/docs/link")
    symlink(outside, dir + "/escape")
    v = HostFolderVolume(path: dir)
  }
  override func tearDown() {
    removeTree(dir)
    removeTree(outside)
  }

  @discardableResult
  func call(
    _ op: TarwinFsWire.FsOp, _ node: UInt64, other: UInt64 = 0, offset: UInt64 = 0,
    input: [UInt8] = [], out: UInt32 = 0, on vol: HostFolderVolume? = nil
  ) -> (FsStatus, [UInt8]) {
    shares.input = input
    shares.output = []
    let r = FsRecord(
      op: op, id: nextID, node: node, other: other, offset: offset, input: input.isEmpty ? 0 : 1,
      output: out > 0 ? 2 : 0, inputBytes: UInt32(input.count), outputBytes: out)
    nextID += 1
    let (s, n) = (vol ?? v).handle(r, shares: &shares)
    return (s, Array(shares.output.prefix(Int(n))))
  }
  func id(_ b: [UInt8]) -> UInt64 { b.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
  func withPathBytes<R>(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>) -> R) -> R {
    (bytes + [0]).withUnsafeBufferPointer {
      $0.withMemoryRebound(to: CChar.self) { body($0.baseAddress!) }
    }
  }
  func lookup(_ parent: UInt64, _ name: String) -> UInt64? {
    let (s, b) = call(.lookup, parent, input: Array(name.utf8), out: 8)
    return s == .ok ? id(b) : nil
  }

  func testLookupReadAndList() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let a = try XCTUnwrap(lookup(docs, "a.txt"))
    XCTAssertEqual(lookup(docs, "a.txt"), a, "stable node numbers")
    XCTAssertEqual(call(.read, a, offset: 1, out: 64).1, Array("lpha".utf8))
    let attr = FsEntry(bytes: call(.getAttributes, a, out: 300).1)
    XCTAssertEqual(attr, FsEntry(id: a, size: 5, directory: false, name: Array("a.txt".utf8)))
    let first = FsEntry(bytes: call(.readDirectory, docs, offset: 0, out: 300).1)
    XCTAssertEqual(first?.name, Array("a.txt".utf8))
    let linkEntry = FsEntry(bytes: call(.readDirectory, docs, offset: 1, out: 300).1)
    XCTAssertEqual(linkEntry?.name, Array("link".utf8))
    XCTAssertEqual(linkEntry?.type, .symlink)
    XCTAssertEqual(call(.readDirectory, docs, offset: 2, out: 300).1, [])
    XCTAssertEqual(call(.lookup, docs, input: Array("missing".utf8), out: 8).0, .notFound)
  }

  func testNonUTF8NamesRemainByteExact() throws {
    let invalid: [UInt8] = [0xff, 0x80]
    let full = Array(dir.utf8) + Array("/docs/".utf8) + invalid
    let fd = withPathBytes(full) { open($0, O_WRONLY | O_CREAT | O_EXCL, 0o644) }
    if fd < 0 {
      // The byte-exactness premise needs a host that stores invalid UTF-8
      // names; a host file system that refuses them at creation can never
      // show one to the server, so there is nothing to test here.
      throw XCTSkip("the host file system refuses invalid UTF-8 names")
    }
    close(fd)
    let docs = try XCTUnwrap(lookup(1, "docs"))
    XCTAssertEqual(call(.lookup, docs, input: invalid, out: 8).0, .ok)

    var entry: FsEntry?
    for offset in UInt64(0)..<8 {
      let bytes = call(.readDirectory, docs, offset: offset, out: 300).1
      if bytes.isEmpty { break }
      if let candidate = FsEntry(bytes: bytes), candidate.name == invalid { entry = candidate }
    }
    XCTAssertNotNil(entry)
    XCTAssertEqual(call(.remove, docs, input: invalid).0, .ok)
    XCTAssertEqual(call(.lookup, docs, input: invalid, out: 8).0, .notFound)
  }

  func testNeverLeavesGrantedFolder() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let link = try XCTUnwrap(lookup(docs, "link"))
    let escape = try XCTUnwrap(lookup(1, "escape"))
    XCTAssertEqual(call(.read, link, out: 64).0, .denied)
    XCTAssertEqual(call(.lookup, escape, input: Array("secret".utf8), out: 8).0, .notDirectory)
    let target = call(.readLink, link, out: 4096)
    XCTAssertEqual(target.0, .ok)
    XCTAssertEqual(target.1, Array((outside + "/secret").utf8))
    XCTAssertEqual(call(.lookup, docs, input: Array("..".utf8), out: 8).0, .invalid)
    XCTAssertEqual(call(.lookup, 1, input: Array("docs/a.txt".utf8), out: 8).0, .invalid)
    XCTAssertEqual(
      call(.create, 1, offset: 1, input: Array("../x".utf8), out: 8).0, .invalid)
    XCTAssertEqual(call(.read, 999, out: 8).0, .notFound, "unknown nodes")
    // A file swapped for a symlink after lookup is refused, not followed.
    let a = try XCTUnwrap(lookup(docs, "a.txt"))
    unlink(dir + "/docs/a.txt")
    symlink(outside + "/secret", dir + "/docs/a.txt")
    XCTAssertEqual(call(.read, a, out: 64).0, .denied)
    XCTAssertEqual(readFile(outside + "/secret"), "nope")
  }

  func testSymbolicLinkCreateReadRenameRemove() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let target = Array("../docs/a.txt".utf8)
    let payload = Array("created".utf8) + [0] + target
    let createdReply = call(.symbolicLink, docs, input: payload, out: 8)
    XCTAssertEqual(createdReply.0, .ok)
    let created = id(createdReply.1)
    XCTAssertEqual(lookup(docs, "created"), created)
    let attributes = FsEntry(bytes: call(.getAttributes, created, out: 300).1)
    XCTAssertEqual(attributes?.type, .symlink)
    XCTAssertEqual(attributes?.size, UInt64(target.count))
    XCTAssertEqual(call(.readLink, created, out: 4096).1, target)
    let short = call(.readLink, created, out: UInt32(target.count - 1))
    XCTAssertEqual(short.0, .noSpace)
    XCTAssertEqual(shares.output, [], "a short share never receives a target prefix")
    XCTAssertEqual(call(.read, created, out: 64).0, .denied)
    XCTAssertEqual(
      call(.symbolicLink, docs, input: Array("empty".utf8) + [0], out: 8).0, .invalid)
    XCTAssertEqual(
      call(.symbolicLink, docs, input: Array("bad".utf8) + [0] + Array("a".utf8) + [0] + Array("b".utf8), out: 8).0,
      .invalid)
    let ro = try XCTUnwrap(HostFolderVolume(path: dir, readOnly: true))
    let roDocs = try XCTUnwrap(
      id(call(.lookup, 1, input: Array("docs".utf8), out: 8, on: ro).1))
    XCTAssertEqual(
      call(.symbolicLink, roDocs, input: payload, out: 8, on: ro).0, .readOnly)
    XCTAssertEqual(
      call(.rename, docs, other: 1, offset: 2, input: Array("created".utf8) + [0] + Array("moved".utf8)).0,
      .ok)
    XCTAssertEqual(call(.readLink, created, out: 4096).1, target, "the node follows rename")
    XCTAssertEqual(call(.remove, 1, input: Array("moved".utf8)).0, .ok)
    XCTAssertEqual(readFile(dir + "/docs/a.txt"), "alpha", "removing a link never opens its target")
  }

  func testSpecialFilesAreNotMisrepresentedAsFiles() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    XCTAssertEqual(mkfifo(dir + "/docs/pipe", 0o644), 0)
    XCTAssertEqual(call(.lookup, docs, input: Array("pipe".utf8), out: 8).0, .denied)
    var listed = false
    for offset in UInt64(0)..<8 {
      let bytes = call(.readDirectory, docs, offset: offset, out: 300).1
      if bytes.isEmpty { break }
      if FsEntry(bytes: bytes)?.name == Array("pipe".utf8) { listed = true }
    }
    XCTAssertFalse(listed)
  }

  /// Volume sync is more than a directory flush: dirty objects remain pinned
  /// until their object synchronization succeeds, and successful sync returns
  /// every proof descriptor. The count is the volume's test instrumentation;
  /// Darwin needs the per-object evidence because it has no syncfs.
  func testSyncRetainsThenReleasesExactDirtyObjects() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("synced".utf8), out: 8).1)
    shares.input = Array("payload".utf8)
    let record = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 7, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 2)
    #endif
    XCTAssertEqual(call(.flush, f).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 1)
    #endif
    XCTAssertEqual(call(.sync, 1).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 0)
    #endif
    // Rename and unlink do not strand the proof descriptor of a later dirty
    // object either: the next successful sync releases it as well.
    shares.input = Array("after".utf8)
    let append = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: UInt64.max, input: 1, output: 0,
      inputBytes: 5, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(append, shares: &shares).0, .ok)
    XCTAssertEqual(
      call(
        .rename, 1, other: 1, offset: 2,
        input: Array("synced".utf8) + [0] + Array("moved".utf8)).0,
      .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("moved".utf8)).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 2)
    #endif
    XCTAssertEqual(call(.sync, 1).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 0)
    #endif
  }

  /// Flush is evidence about an inode, not read access to it. A host file
  /// whose mode admits only writes still accepts the operation through a
  /// writable descriptor; a read-only file remains flushable as before.
  func testFlushDoesNotRequireReadAccess() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("writeonly".utf8), out: 8).1)
    shares.input = Array("data".utf8)
    let record = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 4, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    XCTAssertEqual(chmod(dir + "/writeonly", 0o200), 0)
    XCTAssertEqual(call(.flush, f).0, .ok)
    XCTAssertEqual(chmod(dir + "/writeonly", 0o400), 0)
    XCTAssertEqual(call(.flush, f).0, .ok)
  }

  /// If an outside writer replaces the path before File.flush, that flush
  /// can only be evidence about the replacement inode. It must not discard
  /// the retained proof for the inode the server originally dirtied; volume
  /// sync still has to carry that exact object.
  func testFlushOfReplacedPathKeepsOriginalDirtyProof() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("replaced".utf8), out: 8).1)
    shares.input = Array("data".utf8)
    let record = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 4, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    XCTAssertEqual(unlink(dir + "/replaced"), 0)
    writeFile(dir + "/replaced", "replacement")
    XCTAssertEqual(call(.flush, f).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 2)
    #endif
    XCTAssertEqual(call(.sync, 1).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 0)
    #endif
  }

  /// Dirty proof is inode-keyed, not node-keyed. If an outside writer
  /// replaces the path between two writes through one volume node, the server
  /// has mutated two different inodes before the first volume sync. Retaining
  /// only the newer descriptor would drop durability evidence for the first
  /// write even though the old inode is still pinned by that descriptor.
  func testDirtyProofSurvivesOutsideReplacementBeforeSecondWrite() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("twice".utf8), out: 8).1)
    func write(_ text: String) {
      shares.input = Array(text.utf8)
      let record = FsRecord(
        op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
        inputBytes: UInt32(text.utf8.count), outputBytes: 0)
      nextID += 1
      XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    }
    write("first")
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 2)
    #endif
    XCTAssertEqual(unlink(dir + "/twice"), 0)
    writeFile(dir + "/twice", "outside")
    write("second")
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 3)
    #endif
    XCTAssertEqual(call(.sync, 1).0, .ok)
    #if os(macOS)
    XCTAssertEqual(v.syncProofDescriptors, 0)
    #endif
  }

  /// A.5 positions are u64 while the host's positional type is signed.
  /// Positions outside the signed space are exact EOF for reads, while
  /// growth there is backing exhaustion; neither is wire-malformed and
  /// neither may overflow an off_t calculation.
  func testSignedHostPositionBoundary() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("boundary".utf8), out: 8).1)
    XCTAssertEqual(call(.write, f, offset: 0, input: Array("host".utf8)).0, .ok)
    let signedMax = UInt64(Int64.max)

    let atSignedEnd = call(.read, f, offset: signedMax, out: 2)
    XCTAssertEqual(atSignedEnd.0, .ok)
    XCTAssertEqual(atSignedEnd.1, [])
    let beyondSignedSpace = call(.read, f, offset: .max, out: 1)
    XCTAssertEqual(beyondSignedSpace.0, .ok)
    XCTAssertEqual(beyondSignedSpace.1, [])

    XCTAssertEqual(call(.write, f, offset: signedMax, input: [1]).0, .noSpace)
    XCTAssertEqual(call(.write, f, offset: signedMax + 1, input: [1]).0, .noSpace)
    XCTAssertEqual(call(.write, f, offset: signedMax + 1).0, .ok, "an empty write grows nothing")
    XCTAssertEqual(readFile(dir + "/boundary"), "host")
    XCTAssertEqual(call(.setAttributes, f, offset: signedMax + 1).0, .noSpace)

    func allocate(_ offset: UInt64, _ length: UInt64, _ options: UInt32) -> FsStatus {
      var input = [UInt8]()
      for index in 0..<8 { input.append(UInt8(truncatingIfNeeded: length >> (index * 8))) }
      for index in 0..<4 { input.append(UInt8(truncatingIfNeeded: options >> (index * 8))) }
      return call(.allocate, f, offset: offset, input: input).0
    }
    // Hole and zero operations intersect only the file's bytes. Offsets or
    // lengths outside off_t therefore do not make their beyond-EOF part
    // malformed; the in-file intersection remains exact.
    XCTAssertEqual(allocate(signedMax + 1, 16, 2), .ok)
    XCTAssertEqual(allocate(1, .max, 2), .ok)
    XCTAssertEqual(Array((readFile(dir + "/boundary") ?? "").utf8), [104, 0, 0, 0])
  }

  func testCreateWriteRenameRemove() throws {
    let (s, b) = call(.create, 1, offset: 2, input: Array("new".utf8), out: 8)
    XCTAssertEqual(s, .ok)
    let newDir = id(b)
    let f = id(call(.create, newDir, offset: 1, input: Array("f".utf8), out: 8).1)
    XCTAssertEqual(call(.create, newDir, offset: 1, input: Array("f".utf8), out: 8).0, .exists)
    let written = Array("hello".utf8)
    shares.input = written
    let writeRecord = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: UInt32(written.count), outputBytes: 0)
    nextID += 1
    let writeResult = v.handle(writeRecord, shares: &shares)
    XCTAssertEqual(writeResult.0, .ok)
    XCTAssertEqual(writeResult.1, UInt32(written.count), "writes report consumed input bytes")
    let suffix = Array(" world".utf8)
    shares.input = suffix
    let appendRecord = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: UInt64.max, input: 1, output: 0,
      inputBytes: UInt32(suffix.count), outputBytes: 0)
    nextID += 1
    let appendResult = v.handle(appendRecord, shares: &shares)
    XCTAssertEqual(appendResult.0, .ok)
    XCTAssertEqual(appendResult.1, UInt32(suffix.count))
    XCTAssertEqual(readFile(dir + "/new/f"), "hello world")
    shares.input = []
    let emptyRecord = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: UInt64.max, input: 0, output: 0,
      inputBytes: 0, outputBytes: 0)
    nextID += 1
    let emptyResult = v.handle(emptyRecord, shares: &shares)
    XCTAssertEqual(emptyResult.0, .ok)
    XCTAssertEqual(emptyResult.1, 0)
    XCTAssertEqual(readFile(dir + "/new/f"), "hello world")
    XCTAssertEqual(call(.setAttributes, f, offset: 5).0, .ok)
    XCTAssertEqual(call(.flush, f).0, .ok)
    XCTAssertEqual(readFile(dir + "/new/f"), "hello")
    let docs = try XCTUnwrap(lookup(1, "docs"))
    XCTAssertEqual(
      call(.rename, newDir, other: docs, offset: 2, input: Array("f".utf8) + [0] + Array("g".utf8)).0, .ok)
    XCTAssertEqual(readFile(dir + "/docs/g"), "hello")
    XCTAssertEqual(call(.read, f, out: 16).1, Array("hello".utf8), "node follows rename")
    XCTAssertEqual(call(.remove, 1, input: Array("docs".utf8)).0, .notEmpty)
    XCTAssertEqual(call(.remove, docs, input: Array("g".utf8)).0, .ok)
    XCTAssertEqual(call(.read, f, out: 16).0, .notFound)
    XCTAssertEqual(call(.remove, 1, input: Array("new".utf8)).0, .ok)
    XCTAssertEqual(call(.sync, 1).0, .ok)
    let statistics = try XCTUnwrap(FsVolumeStatistics(bytes: call(.statFileSystem, 1, out: 64).1))
    XCTAssertEqual(statistics.blockBytes.nonzeroBitCount, 1)
    XCTAssertLessThanOrEqual(statistics.freeBlocks, statistics.totalBlocks)
    XCTAssertLessThanOrEqual(statistics.availableBlocks, statistics.freeBlocks)
    XCTAssertEqual(statistics.maxNameBytes, 255)
    XCTAssertEqual(statistics.flags & FsVolumeStatistics.readOnly, 0)
    XCTAssertEqual(call(.statFileSystem, 1, out: 16).0, .invalid)
  }

  /// The A.5 rename modes against a real file system: no-replace is atomic
  /// (renameat2 or renameatxnp, never a check-then-act emulation), exchange
  /// swaps the inode identities of two files, mode 0 is invalid, and
  /// directories are never displaced.
  func testClone() throws {
    let source = id(call(.create, 1, offset: 1, input: Array("original".utf8), out: 8).1)
    shares.input = Array("the quick brown fox".utf8)
    var record = FsRecord(
      op: .write, id: nextID, node: source, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 19, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    let destination = id(call(.create, 1, offset: 1, input: Array("copy".utf8), out: 8).1)

    // The destination's contents become the source's, or the host backing
    // cannot clone and the answer is honestly unsupported.
    let answer = call(.clone, destination, other: source).0
    #if os(Linux)
    if answer == .ok {
      XCTAssertEqual(readFile(dir + "/copy"), "the quick brown fox")
      // The clone is its own file from then on.
      writeFile(dir + "/copy", "THE quick brown fox")
      XCTAssertEqual(readFile(dir + "/original"), "the quick brown fox")
    } else {
      XCTAssertEqual(answer, .unsupported)
    }
    #else
    XCTAssertEqual(answer, .unsupported)
    #endif
    // A directory is never cloned or cloned onto.
    let docs = try XCTUnwrap(lookup(1, "docs"))
    XCTAssertEqual(call(.clone, docs, other: source).0, .invalid)
    XCTAssertEqual(call(.clone, destination, other: docs).0, .invalid)
    // A read-only server refuses the change.
    let ro = try XCTUnwrap(HostFolderVolume(path: dir, readOnly: true))
    let roCopy = try XCTUnwrap(id(call(.lookup, 1, input: Array("copy".utf8), out: 8, on: ro).1))
    let roOriginal = try XCTUnwrap(
      id(call(.lookup, 1, input: Array("original".utf8), out: 8, on: ro).1))
    XCTAssertEqual(call(.clone, roCopy, other: roOriginal, on: ro).0, .readOnly)
  }

  func testAllocate() throws {
    let f = id(call(.create, 1, offset: 1, input: Array("data".utf8), out: 8).1)
    shares.input = Array("0123456789abcdef".utf8)
    var record = FsRecord(
      op: .write, id: nextID, node: f, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 16, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)

    func allocate(_ offset: UInt64, _ length: UInt64, _ options: UInt32) -> FsStatus {
      var input = [UInt8]()
      for index in 0..<8 { input.append(UInt8(truncatingIfNeeded: length >> (index * 8))) }
      for index in 0..<4 { input.append(UInt8(truncatingIfNeeded: options >> (index * 8))) }
      return call(.allocate, f, offset: offset, input: input).0
    }
    // A zeroed range reads as zeros and the length does not change.
    #if os(Linux)
    XCTAssertEqual(allocate(2, 4, 2), .ok)
    XCTAssertEqual(readFile(dir + "/data"), "01\u{0}\u{0}\u{0}\u{0}6789abcdef")
    // A punched hole reads as zeros.
    XCTAssertEqual(allocate(10, 2, 1), .ok)
    XCTAssertEqual(readFile(dir + "/data")?.count, 16)
    // Preallocation succeeds and changes nothing observable.
    XCTAssertEqual(allocate(0, 65536, 0), .ok)
    XCTAssertEqual(readFile(dir + "/data")?.count, 16)
    #else
    XCTAssertEqual(allocate(2, 4, 2), .ok)
    XCTAssertEqual(readFile(dir + "/data"), "01\u{0}\u{0}\u{0}\u{0}6789abcdef")
    // macOS punches only exact filesystem-block ranges. Where the backing
    // volume offers F_PUNCHHOLE the size is unchanged and surrounding bytes
    // survive; where it does not the server truthfully answers unsupported.
    XCTAssertEqual(call(.setAttributes, f, offset: 8192).0, .ok)
    XCTAssertEqual(call(.write, f, offset: 4096, input: [120]).0, .ok)
    XCTAssertEqual(call(.write, f, offset: 8191, input: [121]).0, .ok)
    let punch = allocate(0, 4096, 1)
    if punch == .ok {
      let bytes = Array((readFile(dir + "/data") ?? "").utf8)
      XCTAssertEqual(bytes.count, 8192)
      XCTAssertTrue(bytes[..<4096].allSatisfy { $0 == 0 })
      XCTAssertEqual(bytes[4096], 120)
      XCTAssertEqual(bytes[8191], 121)
    } else {
      XCTAssertEqual(punch, .unsupported)
    }
    XCTAssertEqual(allocate(10, 2, 1), .unsupported)
    // Darwin can preallocate only bytes beginning exactly at EOF. That
    // backing-space operation must not move the logical length; an interior
    // range has no honest Darwin equivalent and remains unsupported.
    let sizeBefore = readFile(dir + "/data")?.count
    var backingBefore = stat()
    XCTAssertEqual(lstat(dir + "/data", &backingBefore), 0)
    let preallocate = allocate(8192, 65536, 0)
    XCTAssertEqual(preallocate, .ok)
    XCTAssertEqual(readFile(dir + "/data")?.count, sizeBefore)
    var backingAfter = stat()
    XCTAssertEqual(lstat(dir + "/data", &backingAfter), 0)
    XCTAssertGreaterThan(backingAfter.st_blocks, backingBefore.st_blocks)
    XCTAssertEqual(allocate(0, 65536, 0), .unsupported)
    XCTAssertEqual(allocate(4096, 65536, 0), .unsupported)
    #endif
    // Both options at once, a zero length and a bad input size are invalid.
    XCTAssertEqual(allocate(0, 4, 3), .invalid)
    XCTAssertEqual(allocate(0, 0, 0), .invalid)
    XCTAssertEqual(call(.allocate, f, offset: 0, input: [1, 2, 3]).0, .invalid)
  }

  func testRenameModes() throws {
    let first = id(call(.create, 1, offset: 1, input: Array("first".utf8), out: 8).1)
    shares.input = Array("one".utf8)
    var record = FsRecord(
      op: .write, id: nextID, node: first, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 3, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    let second = id(call(.create, 1, offset: 1, input: Array("second".utf8), out: 8).1)
    shares.input = Array("two".utf8)
    record = FsRecord(
      op: .write, id: nextID, node: second, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 3, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(record, shares: &shares).0, .ok)
    shares.input = []

    // Mode 0 is invalid.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 0, input: Array("first".utf8) + [0] + Array("x".utf8)).0,
      .invalid)
    // No-replace onto an existing name fails; nothing changes.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("first".utf8) + [0] + Array("second".utf8)).0,
      .exists)
    XCTAssertEqual(readFile(dir + "/first"), "one")
    XCTAssertEqual(readFile(dir + "/second"), "two")
    // No-replace onto an absent name moves.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("first".utf8) + [0] + Array("moved".utf8)).0,
      .ok)
    XCTAssertEqual(readFile(dir + "/moved"), "one")
    // Exchange swaps the two files: each name keeps its own node identity
    // in the table, and the contents trade places.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 3, input: Array("moved".utf8) + [0] + Array("second".utf8)).0,
      .ok)
    XCTAssertEqual(readFile(dir + "/moved"), "two")
    XCTAssertEqual(readFile(dir + "/second"), "one")
    // Exchange needs both names.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 3, input: Array("moved".utf8) + [0] + Array("absent".utf8)).0,
      .notFound)
    // A directory is never displaced. For no-replace, however, the occupied
    // destination is itself the failure: the answer is exists even when the
    // directory's type would also have made displacement unsupported.
    let sub = id(call(.create, 1, offset: 2, input: Array("sub".utf8), out: 8).1)
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("sub".utf8) + [0] + Array("second".utf8)).0,
      .exists)
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 2, input: Array("moved".utf8) + [0] + Array("sub".utf8)).0,
      .unsupported)
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 3, input: Array("sub".utf8) + [0] + Array("second".utf8)).0,
      .unsupported)
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 2, input: Array("sub".utf8) + [0] + Array("second".utf8)).0,
      .unsupported)
    // The type rules do not turn renaming a directory's exact name onto
    // itself into displacement: replace and exchange are already no-ops,
    // while no-replace still answers exists.
    let sameSub = Array("sub".utf8) + [0] + Array("sub".utf8)
    XCTAssertEqual(call(.rename, 1, other: 1, offset: 1, input: sameSub).0, .exists)
    XCTAssertEqual(call(.rename, 1, other: 1, offset: 2, input: sameSub).0, .ok)
    XCTAssertEqual(call(.rename, 1, other: 1, offset: 3, input: sameSub).0, .ok)
    // A directory moves to an absent destination.
    XCTAssertEqual(
      call(.rename, 1, other: 1, offset: 1, input: Array("sub".utf8) + [0] + Array("moved-dir".utf8)).0,
      .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("moved-dir".utf8)).0, .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("moved".utf8)).0, .ok)
    XCTAssertEqual(call(.remove, 1, input: Array("second".utf8)).0, .ok)
    _ = sub
  }

  /// POSIX rename of two names that already hard-link one inode is a
  /// successful no-op, never evidence that the source displaced the
  /// destination. The volume's path table must therefore keep both exact
  /// node identities; treating the answer as a move would first forget the
  /// destination path and strand every capability that still names the file.
  func testRenameBetweenHardLinksIsASuccessfulNoop() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let file = try XCTUnwrap(lookup(docs, "a.txt"))
    let sameName = Array("a.txt".utf8) + [0] + Array("a.txt".utf8)
    XCTAssertEqual(call(.rename, docs, other: docs, offset: 1, input: sameName).0, .exists)
    XCTAssertEqual(call(.rename, docs, other: docs, offset: 2, input: sameName).0, .ok)
    XCTAssertEqual(lookup(docs, "a.txt"), file, "same-name replace kept the live node")
    XCTAssertEqual(call(.read, file, out: 8).1, Array("alpha".utf8))

    XCTAssertEqual(call(.link, file, other: docs, input: Array("copy.txt".utf8)).0, .ok)
    let copy = try XCTUnwrap(lookup(docs, "copy.txt"))
    let pair = Array("a.txt".utf8) + [0] + Array("copy.txt".utf8)
    XCTAssertEqual(call(.rename, docs, other: docs, offset: 1, input: pair).0, .exists)
    XCTAssertEqual(call(.rename, docs, other: docs, offset: 2, input: pair).0, .ok)
    XCTAssertEqual(lookup(docs, "a.txt"), file, "replace no-op kept the source node")
    XCTAssertEqual(lookup(docs, "copy.txt"), copy, "replace no-op kept the destination node")
    XCTAssertEqual(call(.read, file, out: 8).1, Array("alpha".utf8))
    XCTAssertEqual(call(.read, copy, out: 8).1, Array("alpha".utf8))

    let reversed = Array("copy.txt".utf8) + [0] + Array("a.txt".utf8)
    XCTAssertEqual(call(.rename, docs, other: docs, offset: 3, input: reversed).0, .ok)
    XCTAssertEqual(lookup(docs, "a.txt"), file, "exchange no-op kept the first node")
    XCTAssertEqual(lookup(docs, "copy.txt"), copy, "exchange no-op kept the second node")
    XCTAssertEqual(readFile(dir + "/docs/a.txt"), "alpha")
    XCTAssertEqual(readFile(dir + "/docs/copy.txt"), "alpha")
  }

  func testRenameModeCapabilityFailuresAreUnsupported() {
    // macOS names ENOTSUP for a rename flag its backing filesystem cannot
    // perform; Linux can use EOPNOTSUPP or the flag interface's EINVAL, and
    // an absent syscall is ENOSYS. These are capability answers of the host,
    // not media damage. Other errno values keep their exact meanings.
    for error in [ENOTSUP, EOPNOTSUPP, ENOSYS, EINVAL] {
      XCTAssertEqual(HostFolderVolume.renameModeStatus(error), .unsupported)
    }
    XCTAssertEqual(HostFolderVolume.renameModeStatus(EEXIST), .exists)
    XCTAssertNil(HostFolderVolume.renameModeStatus(EPERM))
  }

  func testHardLinkCreatesASecondNameInsideTheGrant() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let file = try XCTUnwrap(lookup(docs, "a.txt"))
    XCTAssertEqual(call(.link, file, other: docs, input: Array("copy.txt".utf8)).0, .ok)
    let copy = try XCTUnwrap(lookup(docs, "copy.txt"))
    XCTAssertEqual(readFile(dir + "/docs/copy.txt"), "alpha")

    shares.input = Array("ALPHA".utf8)
    let writeRecord = FsRecord(
      op: .write, id: nextID, node: copy, other: 0, offset: 0, input: 1, output: 0,
      inputBytes: 5, outputBytes: 0)
    nextID += 1
    XCTAssertEqual(v.handle(writeRecord, shares: &shares).0, .ok)
    XCTAssertEqual(readFile(dir + "/docs/a.txt"), "ALPHA", "both names are one file")

    XCTAssertEqual(call(.link, file, other: docs, input: Array("copy.txt".utf8)).0, .exists)
    XCTAssertEqual(call(.link, docs, other: docs, input: Array("dircopy".utf8)).0, .invalid)
    let symlinkNode = try XCTUnwrap(lookup(docs, "link"))
    XCTAssertEqual(call(.link, symlinkNode, other: docs, input: Array("linkcopy".utf8)).0, .invalid)
    XCTAssertEqual(call(.link, file, other: file, input: Array("bad".utf8)).0, .notDirectory)
    XCTAssertEqual(call(.link, file, other: docs, input: Array("bad/name".utf8)).0, .invalid)

    let ro = try XCTUnwrap(HostFolderVolume(path: dir, readOnly: true))
    let roDocs = try XCTUnwrap(id(call(.lookup, 1, input: Array("docs".utf8), out: 8, on: ro).1))
    let roFile = try XCTUnwrap(id(call(.lookup, roDocs, input: Array("copy.txt".utf8), out: 8, on: ro).1))
    XCTAssertEqual(
      call(.link, roFile, other: roDocs, input: Array("ro-copy".utf8), on: ro).0, .readOnly)

    XCTAssertEqual(call(.remove, docs, input: Array("a.txt".utf8)).0, .ok)
    XCTAssertEqual(call(.read, file, out: 8).0, .notFound)
    XCTAssertEqual(call(.read, copy, out: 8).1, Array("ALPHA".utf8), "the surviving name keeps the file")
  }

  func testXattrsRoundTrip() throws {
    let docs = try XCTUnwrap(lookup(1, "docs"))
    let file = try XCTUnwrap(lookup(docs, "a.txt"))
    let xname = Array("user.tarwin".utf8)
    let value: [UInt8] = [0, 1, 2, 0, 255]
    let encoded = xname + [0] + value

    XCTAssertEqual(call(.setXattr, file, input: encoded).0, .ok)
    let got = call(.getXattr, file, input: xname, out: 64)
    XCTAssertEqual(got.0, .ok)
    XCTAssertEqual(got.1, value)

    XCTAssertEqual(call(.getXattr, file, input: xname, out: 2).0, .noSpace)
    XCTAssertEqual(shares.output, [], "a short share never receives a value prefix")

    let list = call(.listXattr, file, out: 256)
    XCTAssertEqual(list.0, .ok)
    XCTAssertTrue(list.1.split(separator: 0, omittingEmptySubsequences: true).contains { Array($0) == xname })

    let replacement: [UInt8] = [9, 8]
    XCTAssertEqual(call(.setXattr, file, input: xname + [0] + replacement).0, .ok)
    XCTAssertEqual(call(.getXattr, file, input: xname, out: 64).1, replacement)

    let emptyName = Array("user.empty".utf8)
    XCTAssertEqual(call(.setXattr, file, input: emptyName + [0]).0, .ok)
    let empty = call(.getXattr, file, input: emptyName, out: 8)
    XCTAssertEqual(empty.0, .ok)
    XCTAssertEqual(empty.1, [])
    XCTAssertEqual(call(.removeXattr, file, input: emptyName).0, .ok)

    let rootName = Array("user.root".utf8)
    XCTAssertEqual(call(.setXattr, HostFolderVolume.root, input: rootName + [0] + value).0, .ok)
    XCTAssertEqual(call(.getXattr, HostFolderVolume.root, input: rootName, out: 64).1, value)
    XCTAssertEqual(call(.removeXattr, HostFolderVolume.root, input: rootName).0, .ok)

    XCTAssertEqual(call(.removeXattr, file, input: xname).0, .ok)
    XCTAssertEqual(call(.getXattr, file, input: xname, out: 64).0, .notFound)
    XCTAssertEqual(call(.getXattr, file, input: [], out: 64).0, .invalid)
    XCTAssertEqual(call(.setXattr, file, input: value).0, .invalid)

    let ro = try XCTUnwrap(HostFolderVolume(path: dir, readOnly: true))
    let roDocs = try XCTUnwrap(id(call(.lookup, 1, input: Array("docs".utf8), out: 8, on: ro).1))
    let roFile = try XCTUnwrap(id(call(.lookup, roDocs, input: Array("a.txt".utf8), out: 8, on: ro).1))
    XCTAssertEqual(call(.setXattr, roFile, input: encoded, on: ro).0, .readOnly)
    XCTAssertEqual(call(.listXattr, roFile, out: 256, on: ro).0, .ok)
  }

  func testReadOnlyGrant() throws {
    let ro = try XCTUnwrap(HostFolderVolume(path: dir, readOnly: true))
    let docs = try XCTUnwrap(id(call(.lookup, 1, input: Array("docs".utf8), out: 8, on: ro).1))
    XCTAssertEqual(call(.create, docs, offset: 1, input: Array("x".utf8), out: 8, on: ro).0, .readOnly)
    XCTAssertEqual(call(.remove, docs, input: Array("a.txt".utf8), on: ro).0, .readOnly)
    let statistics = try XCTUnwrap(
      FsVolumeStatistics(bytes: call(.statFileSystem, 1, out: 64, on: ro).1))
    XCTAssertEqual(statistics.flags & FsVolumeStatistics.readOnly, FsVolumeStatistics.readOnly)
    XCTAssertEqual(readFile(dir + "/docs/a.txt"), "alpha")
  }

  func testThroughKernelRing() throws {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var kernel = FsRingSession(
      volume: 9, epoch: 17, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
      replies: m.endpoint(completion: true, producer: false)!)!
    var server = HostFolderServer(
      volume: v, epoch: 17, requests: m.endpoint(completion: false, producer: false)!,
      replies: m.endpoint(completion: true, producer: true)!)!
    shares.input = Array("docs".utf8)
    let pending = kernel.submit(
      .lookup, node: VolumeNode(volume: 9, node: 1), other: VolumeNode(volume: 0, node: 0),
      offset: 0, input: 1, inputBytes: 4, output: 2, outputBytes: 8,
      resolveShare: { id in
        FsShare(volume: 9, id: id, backing: 10, offset: id * 100, length: id == 1 ? 4 : 8,
          writable: id == 2)
      })
    guard case .ring(.transferred) = pending else { return XCTFail("rejected") }
    XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
    XCTAssertEqual(
      kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in XCTFail() }),
      .retiring)
    var status: FsStatus?
    XCTAssertEqual(
      kernel.poll(signalSpace: {}, revoke: { _ in true }, deliver: { _, d in status = d.status }),
      .completed)
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(id(shares.output), lookup(1, "docs"))
  }

  /// The fd crosses a socket with SCM_RIGHTS, as it does over XPC.
  func testServesPassedDirectoryFD() throws {
    var sv: [Int32] = [0, 0]
    #if os(macOS)
    let socketType = SOCK_STREAM
    #else
    let socketType = Int32(SOCK_STREAM.rawValue)
    #endif
    XCTAssertEqual(socketpair(AF_UNIX, socketType, 0, &sv), 0)
    defer { close(sv[0]); close(sv[1]) }
    let sent = open(dir, O_RDONLY | O_DIRECTORY)
    XCTAssertTrue(sendFD(sent, on: sv[0]))
    close(sent)
    let got = try XCTUnwrap(receiveFD(on: sv[1]))
    let vol = try XCTUnwrap(HostFolderVolume(directoryFD: got, readOnly: true))
    let docs = try XCTUnwrap(lookupOn(vol, HostFolderVolume.root, "docs"))
    XCTAssertNotNil(lookupOn(vol, docs, "a.txt"))
    let escape = try XCTUnwrap(lookupOn(vol, HostFolderVolume.root, "escape"))
    XCTAssertEqual(
      call(.lookup, escape, input: Array("secret".utf8), out: 8, on: vol).0, .notDirectory)
    XCTAssertEqual(call(.create, docs, offset: 1, input: Array("n".utf8), out: 8, on: vol).0, .readOnly)
    let file = open(dir + "/docs/a.txt", O_RDONLY)
    XCTAssertNil(HostFolderVolume(directoryFD: file))
    XCTAssertEqual(fcntl(file, F_GETFD), -1, "refused fd is closed")
  }
  func lookupOn(_ vol: HostFolderVolume, _ parent: UInt64, _ name: String) -> UInt64? {
    let (s, b) = call(.lookup, parent, input: Array(name.utf8), out: 8, on: vol)
    return s == .ok ? id(b) : nil
  }
  func sendFD(_ fd: Int32, on sock: Int32) -> Bool {
    var byte: UInt8 = 0
    let space = Int(CMSG_SPACE_INT())
    var control = [UInt8](repeating: 0, count: space)
    return withUnsafeMutablePointer(to: &byte) { bp in
      var iov = iovec(iov_base: bp, iov_len: 1)
      return withUnsafeMutablePointer(to: &iov) { iovp in
        control.withUnsafeMutableBytes { cb in
          var m = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: iovp, msg_iovlen: 1,
            msg_control: cb.baseAddress, msg_controllen: ControlLength(space), msg_flags: 0)
          let c = cb.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
          c.pointee = cmsghdr()
          c.pointee.cmsg_len = ControlLength(MemoryLayout<cmsghdr>.size + 4)
          c.pointee.cmsg_level = Int32(SOL_SOCKET)
          c.pointee.cmsg_type = Int32(SCM_RIGHTS)
          (cb.baseAddress! + MemoryLayout<cmsghdr>.size).storeBytes(of: fd, as: Int32.self)
          return sendmsg(sock, &m, 0) == 1
        }
      }
    }
  }
  func receiveFD(on sock: Int32) -> Int32? {
    var byte: UInt8 = 0
    let space = Int(CMSG_SPACE_INT())
    var control = [UInt8](repeating: 0, count: space)
    return withUnsafeMutablePointer(to: &byte) { bp in
      var iov = iovec(iov_base: bp, iov_len: 1)
      return withUnsafeMutablePointer(to: &iov) { iovp in
        control.withUnsafeMutableBytes { cb -> Int32? in
          var m = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: iovp, msg_iovlen: 1,
            msg_control: cb.baseAddress, msg_controllen: ControlLength(space), msg_flags: 0)
          guard recvmsg(sock, &m, 0) == 1 else { return nil }
          let c = cb.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
          guard c.pointee.cmsg_type == SCM_RIGHTS else { return nil }
          return (cb.baseAddress! + MemoryLayout<cmsghdr>.size).load(as: Int32.self)
        }
      }
    }
  }
  func CMSG_SPACE_INT() -> Int { (MemoryLayout<cmsghdr>.size + 4 + 7) & ~7 }
}
