import Foundation
import XCTest

@testable import TRFS

private let blank4096 = Data(repeating: 0, count: 4096)
private final class NamespaceDisk: TrfsMedia {
  let blocks: UInt64
  var data: [Data]
  var failWrites = false
  var failFlush = false
  var flushCount = 0
  init(blocks: Int = 64) {
    self.blocks = UInt64(blocks)
    self.data = Array(repeating: blank4096, count: blocks)
  }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, dst.count == 4096 else { return false }
    data[Int(block)].copyBytes(to: dst)
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard !failWrites, block < blocks, src.count == 4096 else { return false }
    data[Int(block)] = Data(src)
    return true
  }
  func flush() -> Bool {
    flushCount += 1
    return !failFlush
  }
}

final class NodeCapabilityTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let walkBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  lazy var walk = TrfsWalkStorage(bytes: walkBytes)!
  deinit {
    scratch.deallocate()
    merge.deallocate()
    walkBytes.deallocate()
  }
  private func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
  private func root(
    _ namespace: TrfsNamespace, _ volume: borrowing TrfsVolume<NamespaceDisk>,
    rights: UInt64 = TrfsRights.namespaceMask
  ) throws -> TrfsNodeCapability {
    try namespace.root(in: volume, rights: rights).get()
  }

  func testLookupIsScopedRightsCappedAndRequiresTraverseOnlyForDescent() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let noTraverse = TrfsRights.namespaceMask & ~TrfsRights.traverse
    let full = TrfsRights.namespaceMask
    let everything = try root(namespace, volume, rights: full)
    let dir = try namespace.create(
      in: &volume, directory: everything, name: bytes("dir"), kind: .directory, rights: full
    ).get()
    let file = try namespace.create(
      in: &volume, directory: dir, name: bytes("file"), kind: .file, rights: full
    ).get()
    let base = try root(namespace, volume, rights: noTraverse)

    // Naming a direct child does not itself descend; descending to its child does.
    XCTAssertEqual(
      try namespace.lookup(in: volume, base: base, path: bytes("dir"), storage: walk, rights: .max).get().object,
      dir.object)
    XCTAssertEqual(
      namespace.lookup(in: volume, base: base, path: bytes("dir/file"), storage: walk, rights: .max),
      .failure(.accessDenied))

    let traversing = try root(namespace, volume)
    XCTAssertEqual(
      try namespace.lookup(in: volume, base: traversing, path: bytes("dir/file"), storage: walk, rights: .max)
        .get().object,
      file.object)
    // Requested rights are capped by the source Node, never widened.
    let narrowed = try namespace.lookup(
      in: volume, base: traversing, path: bytes("dir"), storage: walk, rights: TrfsRights.read | TrfsRights.traverse
    ).get()
    XCTAssertEqual(narrowed.rights, TrfsRights.read | TrfsRights.traverse)
    XCTAssertEqual(
      namespace.lookup(
        in: volume, base: narrowed, path: [], storage: walk, rights: TrfsRights.read | TrfsRights.write),
      .failure(.accessDenied))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: traversing, path: bytes("dir/../file"), storage: walk, rights: .max),
      .failure(.invalidPath))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: traversing, path: bytes("missing"), storage: walk, rights: .max),
      .failure(.notFound))
  }

  func testSymlinkFollowingNeedsTraverseAndCannotEscapeTheCapability() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let all = try root(namespace, volume)
    let outside = try namespace.create(
      in: &volume, directory: all, name: bytes("outside"), kind: .file, rights: .max
    ).get()
    let dir = try namespace.create(
      in: &volume, directory: all, name: bytes("dir"), kind: .directory, rights: .max
    ).get()
    let up = try namespace.createSymlink(
      in: &volume, directory: dir, name: bytes("up"), target: bytes("../outside"), rights: .max
    ).get()
    XCTAssertEqual(up.rights, dir.rights)
    XCTAssertEqual(try namespace.readLink(in: volume, node: up).get(), bytes("../outside"))
    let unreadableLink = TrfsNodeCapability(
      volume: up.volume, mount: up.mount, object: up.object, rights: up.rights & ~TrfsRights.read)
    XCTAssertEqual(namespace.readLink(in: volume, node: unreadableLink), .failure(.accessDenied))
    XCTAssertEqual(namespace.readLink(in: volume, node: outside), .failure(.invalidArgument))
    _ = try namespace.createSymlink(
      in: &volume, directory: dir, name: bytes("loop"), target: bytes("loop"), rights: .max
    ).get()
    XCTAssertEqual(
      namespace.createSymlink(
        in: &volume, directory: dir, name: bytes("absolute"), target: bytes("/outside"),
        rights: .max),
      .failure(.invalidArgument))
    XCTAssertEqual(
      namespace.createSymlink(
        in: &volume, directory: dir, name: bytes("up"), target: bytes("outside"), rights: .max),
      .failure(.alreadyExists))

    // A well-formed rights word that would widen authority beyond the
    // creating directory is a denial, never a malformed argument, exactly as
    // lookup answers the same widening; only bits outside the namespace mask
    // are argument damage. The createless directory denies creation itself
    // either way, so both refusals publish nothing.
    let createless = TrfsNodeCapability(
      volume: dir.volume, mount: dir.mount, object: dir.object,
      rights: dir.rights & ~TrfsRights.create)
    XCTAssertEqual(
      namespace.createSymlink(
        in: &volume, directory: createless, name: bytes("denied"), target: bytes("inside/copy"),
        rights: TrfsRights.namespaceMask),
      .failure(.accessDenied))
    XCTAssertEqual(
      namespace.create(
        in: &volume, directory: createless, name: bytes("denied-file"), kind: .file,
        rights: TrfsRights.namespaceMask),
      .failure(.accessDenied))
    XCTAssertEqual(
      namespace.createSymlink(
        in: &volume, directory: dir, name: bytes("garbage-rights"), target: bytes("outside"),
        rights: TrfsRights.namespaceMask &+ (1 << 40)),
      .failure(.invalidArgument))
    XCTAssertEqual(
      namespace.create(
        in: &volume, directory: dir, name: bytes("garbage-rights-file"), kind: .file,
        rights: TrfsRights.namespaceMask &+ (1 << 40)),
      .failure(.invalidArgument))
    switch volume.lookup(dir.object, name: bytes("denied"), in: try XCTUnwrap(volume.snapshot)) {
    case .absent: break
    default: XCTFail("a denied symlink creation published a name")
    }

    let noTraverse = TrfsRights.namespaceMask & ~TrfsRights.traverse
    let confined = TrfsNodeCapability(
      volume: namespace.volume, mount: namespace.mount, object: dir.object, rights: noTraverse)
    XCTAssertEqual(
      namespace.lookup(in: volume, base: confined, path: bytes("up"), storage: walk, rights: .max),
      .failure(.accessDenied))
    let unfollowed = try namespace.lookup(
      in: volume, base: confined, path: bytes("up"), storage: walk, rights: .max, followLinks: false
    ).get()
    XCTAssertEqual(unfollowed.object, up.object)
    XCTAssertEqual(try namespace.readLink(in: volume, node: unfollowed).get(), bytes("../outside"))
    let traversing = TrfsNodeCapability(
      volume: namespace.volume, mount: namespace.mount, object: dir.object,
      rights: TrfsRights.namespaceMask)
    // The target exists outside dir. Resolution remains under dir, so the
    // confined capability never obtains it.
    XCTAssertEqual(
      namespace.lookup(in: volume, base: traversing, path: bytes("up"), storage: walk, rights: .max),
      .failure(.accessDenied))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: traversing, path: bytes("loop"), storage: walk, rights: .max),
      .failure(.accessDenied))
    XCTAssertEqual(
      try namespace.lookup(in: volume, base: all, path: bytes("outside"), storage: walk, rights: .max).get().object,
      outside.object)
  }

  func testCreateListDeleteAndProtectedRootsUseIndependentRights() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let createOnly = try namespace.lookup(
      in: volume, base: base, path: [], storage: walk, rights: TrfsRights.create | TrfsRights.write
    ).get()
    let file = try namespace.create(
      in: &volume, directory: createOnly, name: bytes("file"), kind: .file, rights: .max
    ).get()
    XCTAssertEqual(file.rights, TrfsRights.create | TrfsRights.write)
    XCTAssertEqual(namespace.list(in: volume, directory: createOnly), .failure(.accessDenied))
    XCTAssertEqual(
      namespace.create(in: &volume, directory: createOnly, name: bytes("file"), kind: .file,
        rights: .max),
      .failure(.alreadyExists))
    XCTAssertEqual(
      namespace.delete(in: &volume, directory: createOnly, name: bytes("file")),
      .accessDenied)

    // Create alone does not grant data Write on the created Node unless the
    // directory capability itself carries Write.
    let madeWithoutWrite = try namespace.lookup(
      in: volume, base: base, path: [], storage: walk, rights: TrfsRights.create).get()
    let weak = try namespace.create(
      in: &volume, directory: madeWithoutWrite, name: bytes("weak"), kind: .file, rights: .max
    ).get()
    XCTAssertEqual(
      namespace.openFile(in: &volume, node: weak, mode: TrfsOpenMode.write) { _ in true },
      .failure(.accessDenied))

    // Object 1 is protected by default; a caller cannot remove the root even
    // indirectly through a non-root parent capability.
    XCTAssertEqual(namespace.delete(in: &volume, directory: base, name: bytes("")), .invalidPath)
    let listing = try namespace.list(in: volume, directory: base).get()
    XCTAssertTrue(listing.contains(where: { $0.name == bytes("file") }))
    XCTAssertNil(namespace.delete(in: &volume, directory: base, name: bytes("file")))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: base, path: bytes("file"), storage: walk, rights: .max),
      .failure(.notFound))
  }

  func testPinnedProtectedObjectsAreEnforced() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let openNamespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(openNamespace, volume)
    let file = try openNamespace.create(
      in: &volume, directory: base, name: bytes("pinned"), kind: .file, rights: .max
    ).get()

    let additional = [file.object, file.object]
    try additional.withUnsafeBufferPointer { objects in
      let namespace = try XCTUnwrap(
        TrfsNamespace(volume: 0x5150, mount: 7, protectedObjects: objects))
      XCTAssertEqual(
        namespace.delete(in: &volume, directory: base, name: bytes("pinned")),
        .protectedNode)
    }

    let zero = [UInt64(0)]
    zero.withUnsafeBufferPointer { objects in
      XCTAssertNil(TrfsNamespace(volume: 0x5150, mount: 7, protectedObjects: objects))
    }
  }

  func testOpenFileSurvivesUnlinkAndAppendAndSyncFollowDataRules() throws {
    let disk = NamespaceDisk(blocks: 192)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let node = try namespace.create(
      in: &volume, directory: base, name: bytes("data"), kind: .file, rights: .max
    ).get()
    let file = try namespace.openFile(
      in: &volume, node: node, mode: TrfsOpenMode.read | TrfsOpenMode.write | TrfsOpenMode.sync
    ) { _ in true }.get()
    let payload = Array("abcdef".utf8)
    let flushesBeforeWrite = disk.flushCount
    let written = payload.withUnsafeBytes {
      try! namespace.writeFile(in: &volume, file: file, offset: 0, bytes: $0, mergePage: merge, limit: .max).get()
    }
    XCTAssertEqual(written, payload.count)
    XCTAssertEqual(
      disk.flushCount, flushesBeforeWrite + 2,
      "Sync adds no third flush to the transaction flush plus this media's durable-write flush")
    XCTAssertNil(namespace.delete(in: &volume, directory: base, name: bytes("data")))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: base, path: bytes("data"), storage: walk, rights: .max),
      .failure(.notFound))

    var output = Data(repeating: 0, count: payload.count)
    let read = output.withUnsafeMutableBytes {
      try! namespace.readFile(in: volume, file: file, offset: 0, into: $0, mergePage: merge).get()
    }
    XCTAssertEqual(read, payload.count)
    XCTAssertEqual(Array(output), payload)
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: file).get().size, UInt64(payload.count))
    // TRFS acknowledged the write only after the transaction's flush and
    // durable anchor write. Sync therefore has no second media operation to
    // perform: its cost stays constant and a later flush failure cannot
    // invalidate data whose publication already succeeded.
    // Add publication history after unlink; even then sync scans none of it
    // and issues no catch-up media barrier.
    for iteration in 0..<32 {
      let byte = [UInt8(iteration)]
      byte.withUnsafeBytes {
        XCTAssertEqual(
          try! namespace.writeFile(
            in: &volume, file: file, offset: UInt64(6 + iteration), bytes: $0,
            mergePage: merge, limit: .max).get(), 1)
      }
    }
    let flushesBeforeSync = disk.flushCount
    XCTAssertNil(namespace.syncFile(in: volume, file: file))
    XCTAssertEqual(disk.flushCount, flushesBeforeSync)
    disk.failFlush = true
    XCTAssertNil(namespace.syncFile(in: volume, file: file))
    XCTAssertEqual(disk.flushCount, flushesBeforeSync)
    disk.failFlush = false

    let appendOnly = TrfsFileCapability(
      volume: file.volume, mount: file.mount, object: file.object,
      rights: TrfsRights.write, mode: TrfsOpenMode.append)
    payload.withUnsafeBytes {
      XCTAssertEqual(
        namespace.writeFile(in: &volume, file: appendOnly, offset: 0, bytes: $0, mergePage: merge, limit: .max),
        .failure(.invalidArgument))
    }
  }

  func testScatterGatherFileIOUsesOneRangeAndPreflightsTheSizeLimit() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let node = try namespace.create(
      in: &volume, directory: base, name: bytes("scatter"), kind: .file, rights: .max
    ).get()
    let file = try namespace.openFile(
      in: &volume, node: node, mode: TrfsOpenMode.read | TrfsOpenMode.write
    ) { _ in true }.get()

    let a = UnsafeMutableRawPointer.allocate(byteCount: 1000, alignment: 16)
    let b = UnsafeMutableRawPointer.allocate(byteCount: 1500, alignment: 16)
    defer {
      a.deallocate()
      b.deallocate()
    }
    a.initializeMemory(as: UInt8.self, repeating: 1, count: 1000)
    b.initializeMemory(as: UInt8.self, repeating: 2, count: 1500)
    let inputs = [
      UnsafeRawBufferPointer(start: a, count: 1000),
      UnsafeRawBufferPointer(start: b, count: 1500),
    ]
    inputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        namespace.writeFile(
          in: &volume, file: file, offset: 997, buffers: list, mergePage: merge, limit: 3496),
        .failure(.outOfRange))
    }
    // The hard-limit rejection is preflight over the concatenated range: not
    // even the first buffer's prefix may be published.
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: file).get().size, 0)
    try inputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        try namespace.writeFile(
          in: &volume, file: file, offset: 997, buffers: list, mergePage: merge, limit: 3497
        ).get(), 2500)
    }

    let x = UnsafeMutableRawPointer.allocate(byteCount: 2000, alignment: 16)
    let y = UnsafeMutableRawPointer.allocate(byteCount: 1000, alignment: 16)
    defer {
      x.deallocate()
      y.deallocate()
    }
    x.initializeMemory(as: UInt8.self, repeating: 0xaa, count: 2000)
    y.initializeMemory(as: UInt8.self, repeating: 0xaa, count: 1000)
    let outputs = [
      UnsafeMutableRawBufferPointer(start: x, count: 2000),
      UnsafeMutableRawBufferPointer(start: y, count: 1000),
    ]
    try outputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        try namespace.readFile(
          in: volume, file: file, offset: 997, buffers: list, mergePage: merge
        ).get(), 2500)
    }
    let xb = UnsafeBufferPointer(start: x.assumingMemoryBound(to: UInt8.self), count: 2000)
    let yb = UnsafeBufferPointer(start: y.assumingMemoryBound(to: UInt8.self), count: 1000)
    XCTAssertTrue(xb[..<1000].allSatisfy { $0 == 1 })
    XCTAssertTrue(xb[1000...].allSatisfy { $0 == 2 })
    XCTAssertTrue(yb[..<500].allSatisfy { $0 == 2 })
    XCTAssertTrue(yb[500...].allSatisfy { $0 == 0xaa })

    let readOnly = TrfsFileCapability(
      volume: file.volume, mount: file.mount, object: file.object,
      rights: TrfsRights.read, mode: TrfsOpenMode.read)
    inputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        namespace.writeFile(
          in: &volume, file: readOnly, offset: 0, buffers: list, mergePage: merge, limit: .max),
        .failure(.accessDenied))
    }

    // In Append mode the whole scatter/gather list reserves successive bytes
    // at the serialized EOF; an explicit position remains invalid.
    let c = UnsafeMutableRawPointer.allocate(byteCount: 3, alignment: 16)
    defer { c.deallocate() }
    c.initializeMemory(as: UInt8.self, repeating: 0, count: 3)
    c.storeBytes(of: 3, toByteOffset: 0, as: UInt8.self)
    c.storeBytes(of: 4, toByteOffset: 1, as: UInt8.self)
    c.storeBytes(of: 5, toByteOffset: 2, as: UInt8.self)
    let appendInputs = [
      UnsafeRawBufferPointer(start: c, count: 1),
      UnsafeRawBufferPointer(start: c.advanced(by: 1), count: 2),
    ]
    let appendOnly = TrfsFileCapability(
      volume: file.volume, mount: file.mount, object: file.object,
      rights: TrfsRights.write, mode: TrfsOpenMode.append)
    try appendInputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        namespace.writeFile(
          in: &volume, file: appendOnly, offset: 0, buffers: list, mergePage: merge, limit: .max),
        .failure(.invalidArgument))
      XCTAssertEqual(
        try namespace.writeFile(
          in: &volume, file: appendOnly, offset: .max, buffers: list, mergePage: merge,
          limit: .max
        ).get(), 3)
    }
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: file).get().size, 3500)
    var tail = Data(repeating: 0, count: 3)
    try tail.withUnsafeMutableBytes {
      XCTAssertEqual(
        try namespace.readFile(
          in: volume, file: file, offset: 3497, into: $0, mergePage: merge).get(), 3)
    }
    XCTAssertEqual(Array(tail), [3, 4, 5])
  }

  func testOpenTruncateReportsMappedRangeBusy() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 9)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let node = try namespace.create(
      in: &volume, directory: base, name: bytes("busy"), kind: .file, rights: .max
    ).get()
    let file = try namespace.openFile(in: &volume, node: node, mode: TrfsOpenMode.write) { _ in true }
      .get()
    try bytes("x").withUnsafeBytes {
      XCTAssertEqual(
        try namespace.writeFile(
          in: &volume, file: file, offset: 0, bytes: $0, mergePage: merge, limit: .max).get(), 1)
    }
    XCTAssertEqual(
      namespace.openFile(in: &volume, node: node, mode: TrfsOpenMode.write | TrfsOpenMode.truncate) {
        _ in false
      },
      .failure(.busy))
  }

  func testFileSizeLimitRejectsWholeWriteResizeAndCloneBeforePublication() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 8)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let sourceNode = try namespace.create(
      in: &volume, directory: base, name: bytes("source"), kind: .file, rights: .max
    ).get()
    let destinationNode = try namespace.create(
      in: &volume, directory: base, name: bytes("destination"), kind: .file, rights: .max
    ).get()
    let source = try namespace.openFile(
      in: &volume, node: sourceNode, mode: TrfsOpenMode.read | TrfsOpenMode.write
    ) { _ in true }.get()
    let destination = try namespace.openFile(
      in: &volume, node: destinationNode, mode: TrfsOpenMode.read | TrfsOpenMode.write
    ) { _ in true }.get()
    let six = Array("123456".utf8)
    try six.withUnsafeBytes {
      XCTAssertEqual(
        try namespace.writeFile(
          in: &volume, file: source, offset: 0, bytes: $0, mergePage: merge, limit: 6).get(), 6)
      XCTAssertEqual(
        namespace.writeFile(
          in: &volume, file: source, offset: 1, bytes: $0, mergePage: merge, limit: 6),
        .failure(.outOfRange))
    }
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: source).get().size, 6)
    XCTAssertEqual(
      namespace.resizeFile(in: &volume, file: source, size: 7, limit: 6) { _ in true },
      .outOfRange)
    XCTAssertEqual(
      namespace.cloneFile(in: &volume, destination: destination, source: source, limit: 5),
      .outOfRange)
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: destination).get().size, 0)
    XCTAssertNil(namespace.cloneFile(in: &volume, destination: destination, source: source, limit: 6))
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: destination).get().size, 6)
  }

  func testAllocateRequiresWriteAndHonorsLimitBeforePublication() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 8)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let node = try namespace.create(
      in: &volume, directory: base, name: bytes("allocated"), kind: .file, rights: .max
    ).get()
    try bytes("123456").withUnsafeBytes {
      let writer = try! namespace.openFile(
        in: &volume, node: node, mode: TrfsOpenMode.read | TrfsOpenMode.write
      ) { _ in true }.get()
      XCTAssertEqual(
        try namespace.writeFile(
          in: &volume, file: writer, offset: 0, bytes: $0, mergePage: merge, limit: 100).get(), 6)
    }
    let reader = try namespace.openFile(in: &volume, node: node, mode: TrfsOpenMode.read) {
      _ in true
    }.get()
    XCTAssertEqual(
      namespace.allocateFile(
        in: &volume, file: reader, offset: 0, length: 1, options: 0, limit: 100,
        mergePage: merge),
      .accessDenied)

    let writer = try namespace.openFile(
      in: &volume, node: node, mode: TrfsOpenMode.read | TrfsOpenMode.write
    ) { _ in true }.get()
    let before = try XCTUnwrap(volume.snapshot)
    XCTAssertEqual(
      namespace.allocateFile(
        in: &volume, file: writer, offset: 90, length: 11, options: 0, limit: 100,
        mergePage: merge),
      .outOfRange)
    XCTAssertEqual(
      namespace.allocateFile(
        in: &volume, file: writer, offset: 0, length: 1,
        options: TrfsAllocateOptions.punchHole | TrfsAllocateOptions.zeroRange, limit: 100,
        mergePage: merge),
      .invalidArgument)
    XCTAssertEqual(volume.snapshot, before)
    XCTAssertNil(namespace.allocateFile(
      in: &volume, file: writer, offset: 80, length: 20, options: 0, limit: 100,
      mergePage: merge))
    XCTAssertEqual(try namespace.fileInfo(in: volume, file: writer).get().size, 6)
    XCTAssertEqual(
      namespace.allocateFile(
        in: &volume, file: writer, offset: .max, length: 0,
        options: TrfsAllocateOptions.zeroRange, limit: 100, mergePage: merge),
      .invalidArgument)
  }

  func testGenerationExhaustionIsNoSpaceAtTheCapabilityBoundary() throws {
    let disk = NamespaceDisk(blocks: 8)
    var formatted = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(formatted.formatBlank())

    var anchor = disk.data[1]
    for index in 0..<8 {
      anchor[8 + index] = UInt8(truncatingIfNeeded: UInt64.max >> (index * 8))
    }
    let checksum = TestSHA256.hash(Array(anchor[..<4064]))
    anchor.replaceSubrange(4064..<4096, with: checksum)
    disk.data[1] = anchor

    let separateScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { separateScratch.deallocate() }
    var volume = TrfsVolume(media: disk, scratch: separateScratch)!
    XCTAssertTrue(volume.mount())
    let namespace = TrfsNamespace(volume: 0x5152, mount: 7)!
    let rootNode = try root(namespace, volume)
    XCTAssertEqual(
      namespace.create(
        in: &volume, directory: rootNode, name: bytes("file"), kind: .file, rights: .max),
      .failure(.noSpace))
    XCTAssertEqual(volume.lastFailure, .generationExhausted)
  }

  func testCapacityExhaustionIsNoSpaceAndMediaFailureIsNotMisclassified() throws {
    let disk = NamespaceDisk(blocks: 5)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    XCTAssertTrue(volume.formatBlank())
    let rootNode = try root(namespace, volume)
    let fileNode = try namespace.create(
      in: &volume, directory: rootNode, name: bytes("file"), kind: .file, rights: .max
    ).get()
    let committed = try XCTUnwrap(volume.snapshot)

    XCTAssertEqual(
      namespace.create(
        in: &volume, directory: rootNode, name: bytes("another"), kind: .file, rights: .max),
      .failure(.noSpace))
    XCTAssertEqual(volume.lastFailure, .spaceExhausted)
    XCTAssertEqual(volume.snapshot, committed)
    XCTAssertEqual(
      namespace.lookup(in: volume, base: rootNode, path: bytes("another"), storage: walk, rights: .max),
      .failure(.notFound))

    let file = try namespace.openFile(
      in: &volume, node: fileNode, mode: TrfsOpenMode.read | TrfsOpenMode.write,
      isUnmapped: { _ in true }).get()
    XCTAssertEqual(
      [33].withUnsafeBytes {
        namespace.writeFile(
          in: &volume, file: file, offset: 0, bytes: $0, mergePage: merge, limit: 4096)
      },
      .failure(.noSpace))
    XCTAssertEqual(volume.snapshot, committed)

    // Input failure is a new attempted mutation, never the stale capacity
    // failure of the write before it, and it publishes no prefix either.
    XCTAssertEqual(
      namespace.writeFile(
        in: &volume, file: file, offset: 0, count: 4096, mergePage: merge, limit: 4096
      ) { _, _ in false },
      .failure(.invalidArgument))
    XCTAssertNil(volume.lastFailure)
    XCTAssertEqual(volume.snapshot, committed)
    _ = file

    // A media refusal is not reshaped into NoSpace merely because it happens
    // during publication; callers can distinguish capacity from I/O failure.
    let mediaDisk = NamespaceDisk()
    let mediaScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { mediaScratch.deallocate() }
    var mediaVolume = TrfsVolume(media: mediaDisk, scratch: mediaScratch)!
    let mediaNamespace = TrfsNamespace(volume: 0x5151, mount: 7)!
    XCTAssertTrue(mediaVolume.formatBlank())
    mediaDisk.failWrites = true
    let mediaRoot = try root(mediaNamespace, mediaVolume)
    XCTAssertEqual(
      mediaNamespace.create(
        in: &mediaVolume, directory: mediaRoot, name: bytes("io"), kind: .file, rights: .max),
      .failure(.operationFailed))
    XCTAssertEqual(mediaVolume.lastFailure, .media)

    mediaDisk.failWrites = false
    XCTAssertNoThrow(
      try mediaNamespace.create(
        in: &mediaVolume, directory: mediaRoot, name: bytes("retry"), kind: .file, rights: .max
      ).get())
    XCTAssertNil(mediaVolume.lastFailure)
  }

  func testDirectoryRenameIsAtomicAndCannotCreateACycle() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let rootNode = try root(namespace, volume)
    let outer = try namespace.create(
      in: &volume, directory: rootNode, name: bytes("outer"), kind: .directory, rights: .max
    ).get()
    let inner = try namespace.create(
      in: &volume, directory: outer, name: bytes("inner"), kind: .directory, rights: .max
    ).get()
    let sibling = try namespace.create(
      in: &volume, directory: rootNode, name: bytes("sibling"), kind: .directory, rights: .max
    ).get()
    let before = try XCTUnwrap(volume.snapshot)

    XCTAssertNil(
      namespace.rename(
        in: &volume, fromDirectory: rootNode, fromName: bytes("outer"), toDirectory: sibling,
        toName: bytes("moved"), mode: .noReplace))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: rootNode, path: bytes("outer"), storage: walk, rights: .max),
      .failure(.notFound))
    XCTAssertEqual(
      try namespace.lookup(
        in: volume, base: rootNode, path: bytes("sibling/moved/inner"), storage: walk, rights: .max).get().object,
      inner.object)
    // The retained snapshot still describes the old tree.
    XCTAssertEqual(volume.lookup(1, name: bytes("outer"), in: before), .directory(outer.object))

    // Moving a directory beneath itself or one of its descendants would make a
    // cycle and is refused before publication. Replacing or exchanging a
    // directory is outside the v1 atomic file/link exchange rules.
    let moved = try namespace.lookup(
      in: volume, base: rootNode, path: bytes("sibling/moved"), storage: walk, rights: .max).get()
    XCTAssertEqual(
      namespace.rename(
        in: &volume, fromDirectory: sibling, fromName: bytes("moved"), toDirectory: inner,
        toName: bytes("cycle"), mode: .noReplace),
      .operationFailed)
    XCTAssertEqual(
      namespace.rename(
        in: &volume, fromDirectory: sibling, fromName: bytes("moved"), toDirectory: rootNode,
        toName: bytes("sibling"), mode: .replace),
      .unsupported)

    // A valid earlier move can make a younger directory the parent of an
    // older one. Ancestor checks must follow that live parentage rather than
    // assuming object IDs decrease toward the root.
    _ = try namespace.create(
      in: &volume, directory: rootNode, name: bytes("target"), kind: .directory, rights: .max
    ).get()
    XCTAssertNil(
      namespace.rename(
        in: &volume, fromDirectory: rootNode, fromName: bytes("target"), toDirectory: moved,
        toName: bytes("target"), mode: .noReplace))
    XCTAssertEqual(
      namespace.lookup(
        in: volume, base: rootNode, path: bytes("sibling/moved/target"), storage: walk,
        rights: .max
      ).map { _ in true },
      .success(true))

    // Replace permission does not require the destination to exist: an absent
    // destination has no displaced entry needing Delete.
    XCTAssertNil(
      namespace.rename(
        in: &volume, fromDirectory: sibling, fromName: bytes("moved"), toDirectory: rootNode,
        toName: bytes("again"), mode: .replace))
    _ = moved
  }

  func testRenameRightsAndOpenExistingRules() throws {
    let disk = NamespaceDisk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let namespace = TrfsNamespace(volume: 0x5150, mount: 7)!
    _ = disk
    XCTAssertTrue(volume.formatBlank())
    let base = try root(namespace, volume)
    let first = try namespace.create(
      in: &volume, directory: base, name: bytes("first"), kind: .file, rights: .max
    ).get()
    let second = try namespace.create(
      in: &volume, directory: base, name: bytes("second"), kind: .file, rights: .max
    ).get()
    XCTAssertNil(
      namespace.rename(
        in: &volume, fromDirectory: base, fromName: bytes("first"), toDirectory: base,
        toName: bytes("first"), mode: .exchange))
    XCTAssertEqual(
      namespace.renameEffect(
        in: &volume, fromDirectory: base, fromName: bytes("first"), toDirectory: base,
        toName: bytes("first"), mode: .exchange),
      .success(.unchanged))
    XCTAssertEqual(
      namespace.rename(
        in: &volume, fromDirectory: base, fromName: bytes("missing"), toDirectory: base,
        toName: bytes("missing"), mode: .replace), .notFound)

    let destinationRights = (TrfsRights.delete | TrfsRights.create | TrfsRights.traverse)
      & ~TrfsRights.delete
    let noDeleteDestination = TrfsNodeCapability(
      volume: namespace.volume, mount: namespace.mount, object: 1, rights: destinationRights)
    XCTAssertEqual(
      namespace.rename(
        in: &volume, fromDirectory: base, fromName: bytes("first"), toDirectory: noDeleteDestination,
        toName: bytes("second"), mode: .replace),
      .accessDenied)
    XCTAssertNil(
      namespace.rename(
        in: &volume, fromDirectory: base, fromName: bytes("first"), toDirectory: base,
        toName: bytes("second"), mode: .replace))
    XCTAssertEqual(
      try namespace.lookup(in: volume, base: base, path: bytes("second"), storage: walk, rights: .max).get().object,
      first.object)
    XCTAssertEqual(
      namespace.lookup(in: volume, base: base, path: bytes("first"), storage: walk, rights: .max),
      .failure(.notFound))

    // OpenExisting returns only an existing file and requires Read in the
    // rights the caller would receive.
    let readless = TrfsNodeCapability(
      volume: namespace.volume, mount: namespace.mount, object: 1,
      rights: TrfsRights.create | TrfsRights.write)
    XCTAssertEqual(
      namespace.create(in: &volume, directory: readless, name: bytes("second"), kind: .file,
        rights: TrfsRights.create | TrfsRights.write, openExisting: true),
      .failure(.accessDenied))
    XCTAssertEqual(
      try namespace.create(in: &volume, directory: base, name: bytes("second"), kind: .file,
        rights: TrfsRights.read, openExisting: true).get().object,
      first.object)

    // Exclusive and OpenExisting are contradictory create modes at the
    // namespace boundary too, not only in the user-side syscall validator.
    // The combination neither opens the existing file nor creates a new one.
    XCTAssertEqual(
      namespace.create(in: &volume, directory: base, name: bytes("second"), kind: .file,
        rights: TrfsRights.read, exclusive: true, openExisting: true),
      .failure(.invalidArgument))
    XCTAssertEqual(
      namespace.create(in: &volume, directory: base, name: bytes("contradictory"), kind: .file,
        rights: TrfsRights.read, exclusive: true, openExisting: true),
      .failure(.invalidArgument))
    XCTAssertEqual(
      namespace.lookup(in: volume, base: base, path: bytes("contradictory"), storage: walk,
        rights: .max),
      .failure(.notFound))
    _ = second
  }
}
