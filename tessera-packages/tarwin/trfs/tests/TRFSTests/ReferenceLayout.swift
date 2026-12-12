import Foundation
import XCTest

@testable import TRFS

/// The writer's image read back by the dependency-free Python implementation
/// of the format in external-reference/tools. This is not a host-path or
/// constant test: the checker authenticates the anchors, chain, data
/// references, index shape and index/chain equality of the image produced here.
final class ReferenceLayoutTests: XCTestCase {
  private final class Disk: TrfsMedia {
    var sectors: [Data]
    init(count: Int) { sectors = Array(repeating: Data(count: 4096), count: count) }
    var blocks: UInt64 { UInt64(sectors.count) }
    func read(_ block: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
      guard block < blocks, output.count == 4096 else { return false }
      sectors[Int(block)].copyBytes(to: output)
      return true
    }
    func write(_ block: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
      guard block < blocks, input.count == 4096 else { return false }
      sectors[Int(block)] = Data(input)
      return true
    }
    func flush() -> Bool { true }
  }

  private func python() -> String? {
    if let pinned = ProcessInfo.processInfo.environment["TRFS_XREF_PYTHON"],
      FileManager.default.isExecutableFile(atPath: pinned)
    { return pinned }
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
      let candidate = String(directory) + "/python3"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }

  private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func digestHex(_ snapshot: TrfsSnapshot) -> String {
    var root = [UInt8](repeating: 0, count: 32)
    _ = root.withUnsafeMutableBytes { snapshot.digest.encode(into: $0) }
    return hex(root)
  }

  private func retainedArgument(_ snapshot: TrfsSnapshot) -> String {
    "\(snapshot.block):\(digestHex(snapshot))"
  }

  private func put64(_ value: UInt64, into sector: inout [UInt8], at offset: Int) {
    for byte in 0..<8 { sector[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8)) }
  }

  private func put16(_ value: UInt16, into sector: inout [UInt8], at offset: Int) {
    for byte in 0..<2 { sector[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt16(byte * 8)) }
  }

  private func putRef(index: Int, digest: [UInt8], into sector: inout [UInt8], at offset: Int) {
    put64(UInt64(index), into: &sector, at: offset)
    sector.replaceSubrange((offset + 8)..<(offset + 40), with: digest)
  }

  private func record(
    object: UInt64, key: UInt64, value: UInt64, tag: UInt8, subtype: UInt8,
    previous: (index: Int, digest: [UInt8])? = nil,
    blob: (index: Int, digest: [UInt8])? = nil,
    name: [UInt8] = [],
    indexRef: (index: Int, digest: [UInt8])? = nil
  ) -> [UInt8] {
    var sector = [UInt8](repeating: 0, count: 4096)
    sector.replaceSubrange(0..<8, with: [0x54, 0x52, 0x46, 0x4e, 0, 0, 1, 0])
    put64(object, into: &sector, at: 8)
    put64(key, into: &sector, at: 16)
    put64(value, into: &sector, at: 24)
    if let previous { putRef(index: previous.index, digest: previous.digest, into: &sector, at: 32) }
    if let blob { putRef(index: blob.index, digest: blob.digest, into: &sector, at: 72) }
    sector[112] = tag
    sector[113] = subtype
    sector[114] = UInt8(name.count)
    sector.replaceSubrange(128..<(128 + name.count), with: name)
    if let indexRef {
      putRef(index: indexRef.index, digest: indexRef.digest, into: &sector, at: 4056)
    }
    return sector
  }

  private func anchor(
    generation: UInt64, tail: UInt64, sectors: UInt64, head: (index: Int, digest: [UInt8])
  ) -> [UInt8] {
    var sector = [UInt8](repeating: 0, count: 4096)
    sector.replaceSubrange(0..<8, with: [0x54, 0x52, 0x46, 0x53, 0, 0, 1, 0])
    put64(generation, into: &sector, at: 8)
    put64(tail, into: &sector, at: 16)
    put64(sectors, into: &sector, at: 24)
    putRef(index: head.index, digest: head.digest, into: &sector, at: 32)
    let digest = TestSHA256.hash(Array(sector[0..<4064]))
    sector.replaceSubrange(4064..<4096, with: digest)
    return sector
  }

  /// A minimal chain volume whose file has one page. `pageSector` chooses
  /// what the page reference names; the control uses a real data sector and
  /// the malformed image uses the file's own metadata-record sector.
  private func syntheticChainImage(pageSector: Int) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 6)
    for byte in 0..<4096 { sectors[3][byte] = UInt8(truncatingIfNeeded: byte &* 5 &+ 3) }
    let inode = record(object: 2, key: 0, value: 4096, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let dataDigest = TestSHA256.hash(sectors[pageSector])
    let head = record(
      object: 2, key: 0, value: 0, tag: 3, subtype: 0,
      previous: (2, inodeDigest), blob: (pageSector, dataDigest))
    sectors[4] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 6, sectors: 6, head: (4, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// A minimal chain volume whose one root symlink has `targetSector` as its
  /// authenticated backing and `length` as its inode's declared target length.
  private func syntheticSymlinkImage(
    targetSector: [UInt8], length: UInt64
  ) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 5)
    sectors[2] = targetSector
    let targetDigest = TestSHA256.hash(targetSector)
    let inode = record(
      object: 3, key: 0, value: length, tag: 2, subtype: 3, blob: (2, targetDigest))
    sectors[3] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let head = record(
      object: 1, key: 0, value: 3, tag: 1, subtype: 0,
      previous: (3, inodeDigest), name: [108])
    sectors[4] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 5, sectors: 5, head: (4, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// A minimal chain volume whose head is one truncate barrier at `key`.
  private func syntheticTruncateImage(key: UInt64) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 4)
    let inode = record(object: 2, key: 0, value: 0, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let head = record(
      object: 2, key: key, value: 0, tag: 4, subtype: 0,
      previous: (2, inodeDigest))
    sectors[3] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 4, sectors: 4, head: (3, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// A minimal chain volume whose head maps one data page at `key`.
  private func syntheticPageImage(key: UInt64) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 5)
    for byte in 0..<4096 { sectors[3][byte] = UInt8(truncatingIfNeeded: byte &* 11 &+ 7) }
    // UInt64.max ends 4,095 bytes into the boundary page; the byte after its end is zero.
    sectors[3][4095] = 0
    let inode = record(object: 2, key: 0, value: UInt64.max, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let dataDigest = TestSHA256.hash(sectors[3])
    let head = record(
      object: 2, key: key, value: 0, tag: 3, subtype: 0,
      previous: (2, inodeDigest), blob: (3, dataDigest))
    sectors[4] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 5, sectors: 5, head: (4, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// A leaf containing the fixture file inode and one page entry.
  private func pageIndexLeaf(leafPageKey: UInt64, dataDigest: [UInt8]) -> [UInt8] {
    var leaf = [UInt8](repeating: 0, count: 4096)
    leaf.replaceSubrange(0..<8, with: [0x54, 0x52, 0x46, 0x58, 0, 0, 1, 0])
    put16(2, into: &leaf, at: 10)
    put16(144, into: &leaf, at: 12)
    put64(2, into: &leaf, at: 32)
    leaf[48] = 2
    leaf[49] = 1
    put64(UInt64.max, into: &leaf, at: 56)
    let pageEntry = 104
    put64(2, into: &leaf, at: pageEntry)
    put64(leafPageKey, into: &leaf, at: pageEntry + 8)
    leaf[pageEntry + 16] = 3
    putRef(index: 3, digest: dataDigest, into: &leaf, at: pageEntry + 32)
    return leaf
  }

  /// A minimal indexed volume whose chain maps the boundary page. The chain
  /// key is always representable; `leafPageKey` varies only the index entry
  /// so index-leaf validation is the malformed input.
  private func syntheticIndexedPageImage(leafPageKey: UInt64) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 6)
    for byte in 0..<4096 { sectors[3][byte] = UInt8(truncatingIfNeeded: byte &* 13 &+ 5) }
    sectors[3][4095] = 0
    let boundary = UInt64.max / 4096
    let inode = record(object: 2, key: 0, value: UInt64.max, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let dataDigest = TestSHA256.hash(sectors[3])
    let leaf = pageIndexLeaf(leafPageKey: leafPageKey, dataDigest: dataDigest)
    sectors[4] = leaf
    let leafDigest = TestSHA256.hash(leaf)

    let head = record(
      object: 2, key: boundary, value: 0, tag: 3, subtype: 0,
      previous: (2, inodeDigest), blob: (3, dataDigest), indexRef: (4, leafDigest))
    sectors[5] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 6, sectors: 6, head: (5, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// The same indexed mapping arranged with a level-one root before the head
  /// but its child leaf after the head. The leaf is below the volume tail, so
  /// only the publishing record's history bound rejects this arrangement.
  private func syntheticForwardIndexedImage() -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 7)
    for byte in 0..<4096 { sectors[3][byte] = UInt8(truncatingIfNeeded: byte &* 13 &+ 5) }
    sectors[3][4095] = 0
    let boundary = UInt64.max / 4096
    let inode = record(object: 2, key: 0, value: UInt64.max, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let dataDigest = TestSHA256.hash(sectors[3])
    let leaf = pageIndexLeaf(leafPageKey: boundary, dataDigest: dataDigest)
    sectors[6] = leaf
    let leafDigest = TestSHA256.hash(leaf)

    var rootNode = [UInt8](repeating: 0, count: 4096)
    rootNode.replaceSubrange(0..<8, with: [0x54, 0x52, 0x46, 0x58, 0, 0, 1, 0])
    rootNode[8] = 1
    put16(1, into: &rootNode, at: 10)
    putRef(index: 6, digest: leafDigest, into: &rootNode, at: 56)
    sectors[4] = rootNode
    let rootDigest = TestSHA256.hash(rootNode)

    let head = record(
      object: 2, key: boundary, value: 0, tag: 3, subtype: 0,
      previous: (2, inodeDigest), blob: (3, dataDigest), indexRef: (4, rootDigest))
    sectors[5] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 3, tail: 7, sectors: 7, head: (5, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// A minimal chain volume with sector 4 reserved as the file's extent.
  /// `pageSector` chooses whether its one file page is independent data
  /// (sector 3) or reuse inside that extent (sector 4).
  private func syntheticExtentImage(pageSector: Int) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 7)
    for byte in 0..<4096 { sectors[3][byte] = UInt8(truncatingIfNeeded: byte &* 7 &+ 1) }
    let inode = record(object: 2, key: 0, value: 4096, tag: 2, subtype: 1)
    sectors[2] = inode
    let inodeDigest = TestSHA256.hash(inode)
    let extent = record(
      object: 2, key: 4, value: 1, tag: 5, subtype: 0,
      previous: (2, inodeDigest))
    sectors[5] = extent
    let extentDigest = TestSHA256.hash(extent)
    let dataDigest = TestSHA256.hash(sectors[pageSector])
    let head = record(
      object: 2, key: 0, value: 0, tag: 3, subtype: 0,
      previous: (5, extentDigest), blob: (pageSector, dataDigest))
    sectors[6] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 5, tail: 7, sectors: 7, head: (6, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// Two one-sector reservations before their metadata records. Sectors 4
  /// and 5 are deliberately unwritten reservation space; `secondFirst` is
  /// 5 in the disjoint control and 4 in the overlapping malformed image.
  private func syntheticTwoExtentImage(secondFirst: UInt64) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 8)
    let firstInode = record(object: 2, key: 0, value: 0, tag: 2, subtype: 1)
    sectors[2] = firstInode
    let firstInodeDigest = TestSHA256.hash(firstInode)
    let secondInode = record(
      object: 3, key: 0, value: 0, tag: 2, subtype: 1,
      previous: (2, firstInodeDigest))
    sectors[3] = secondInode
    let secondInodeDigest = TestSHA256.hash(secondInode)
    let firstExtent = record(
      object: 2, key: 4, value: 1, tag: 5, subtype: 0,
      previous: (3, secondInodeDigest))
    sectors[6] = firstExtent
    let firstExtentDigest = TestSHA256.hash(firstExtent)
    let head = record(
      object: 3, key: secondFirst, value: 1, tag: 5, subtype: 0,
      previous: (6, firstExtentDigest))
    sectors[7] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 7, tail: 8, sectors: 8, head: (7, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  /// Directories 2 and 3. The control puts 2 under the root and 3 under 2;
  /// the malformed image instead puts 2 under 3, making a parent cycle.
  private func syntheticDirectoryCycleImage(cyclic: Bool) -> (image: Data, root: [UInt8]) {
    var sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4096), count: 6)
    let firstInode = record(object: 2, key: 0, value: 0, tag: 2, subtype: 2)
    sectors[2] = firstInode
    let firstInodeDigest = TestSHA256.hash(firstInode)
    let secondInode = record(
      object: 3, key: 0, value: 0, tag: 2, subtype: 2,
      previous: (2, firstInodeDigest))
    sectors[3] = secondInode
    let secondInodeDigest = TestSHA256.hash(secondInode)
    let firstEntry = record(
      object: 2, key: 0, value: 3, tag: 1, subtype: 0,
      previous: (3, secondInodeDigest), name: Array("a".utf8))
    sectors[4] = firstEntry
    let firstEntryDigest = TestSHA256.hash(firstEntry)
    let head = record(
      object: cyclic ? 3 : 1, key: 0, value: 2, tag: 1, subtype: 0,
      previous: (4, firstEntryDigest), name: Array("b".utf8))
    sectors[5] = head
    let headDigest = TestSHA256.hash(head)
    sectors[1] = anchor(generation: 5, tail: 6, sectors: 6, head: (5, headDigest))
    return (sectors.reduce(into: Data()) { $0.append(contentsOf: $1) }, headDigest)
  }

  private func runChecker(
    python: String, script: String, image: URL, expect: URL, root: String,
    retained: [String] = []
  ) throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    var arguments = [script, "check", image.path, "--root", root, "--expect", expect.path]
    for pinned in retained { arguments += ["--retained", pinned] }
    process.arguments = arguments
    let output = Pipe(), error = Pipe()
    process.standardOutput = output
    process.standardError = error
    try process.run()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    let err = error.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: out + err, as: UTF8.self))
  }

  func testPythonFormatReferenceValidatesAComprehensiveIndexedImage() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 1024)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())

    func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
    let docs = try XCTUnwrap(volume.create(1, name: bytes("docs"), kind: .directory))
    let report = try XCTUnwrap(volume.create(docs, name: bytes("report.bin"), kind: .file))
    let copy = try XCTUnwrap(volume.create(docs, name: bytes("copy"), kind: .file))
    // Long names fill leaves in a few entries, so this small image crosses
    // leaf splits and has an internal index node whose separators and bounds
    // the Python reader must validate.
    for ordinal in 0..<40 {
      let longName = String(repeating: "x", count: 236) + String(format: "%04d", ordinal)
      XCTAssertNotNil(volume.create(docs, name: bytes(longName), kind: .file))
    }

    let page0 = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
    XCTAssertTrue(page0.withUnsafeBytes { volume.writePage(report, index: 0, bytes: $0) })
    let tail = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 1) })
    XCTAssertTrue(tail.withUnsafeBytes { volume.writePage(report, index: 2, bytes: $0) })
    XCTAssertTrue(volume.cloneFile(copy, from: report))
    XCTAssertEqual(volume.resize(report, to: 5000, limit: 1 << 20, isUnmapped: { _ in true }), .ok)
    XCTAssertTrue(volume.moveFile(docs, name: bytes("report.bin"), to: docs, as: bytes("renamed")))
    XCTAssertTrue(volume.unlinkFile(docs, name: bytes("copy")))
    XCTAssertNotNil(volume.reserveExtent(report, sectors: 2))
    let latest = try XCTUnwrap(volume.createSymlink(1, name: bytes("latest"), target: bytes("docs/renamed")))
    let deep = try XCTUnwrap(volume.create(1, name: bytes("deep"), kind: .directory))
    let inner = try XCTUnwrap(volume.create(deep, name: bytes("inner"), kind: .file))
    XCTAssertNotNil(volume.createSymlink(deep, name: bytes("up"), target: bytes("../docs/renamed")))
    XCTAssertNotNil(volume.createSymlink(deep, name: bytes("local"), target: bytes("inner")))
    XCTAssertNotNil(volume.createSymlink(docs, name: bytes("bounded"), target: bytes("../docs/renamed")))
    XCTAssertNotNil(volume.createSymlink(deep, name: bytes("root"), target: bytes("..")))
    XCTAssertNotNil(volume.createSymlink(deep, name: bytes("escape"), target: bytes("../../renamed")))
    XCTAssertNotNil(volume.createSymlink(1, name: bytes("loop"), target: bytes("loop")))
    var linkTarget = "docs/renamed"
    for ordinal in 1...41 {
      let name = "link\(ordinal)"
      XCTAssertNotNil(volume.createSymlink(1, name: bytes(name), target: bytes(linkTarget)))
      linkTarget = name
    }
    let longTarget = (0..<16).map { _ in String(repeating: "a", count: 255) }.joined(separator: "/")
    XCTAssertEqual(longTarget.count, 4095)
    XCTAssertNotNil(volume.createSymlink(1, name: bytes("overflow"), target: bytes(longTarget)))
    let edgeTarget = String(repeating: "./", count: 2041) + "docs/renamed"
    XCTAssertEqual(edgeTarget.count, 4094)
    XCTAssertNotNil(volume.createSymlink(1, name: bytes("edge"), target: bytes(edgeTarget)))

    let snapshot = try XCTUnwrap(volume.snapshot)
    let walkBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: TrfsWalkStorage.byteCount, alignment: 8)
    defer { walkBytes.deallocate() }
    let walkStorage = try XCTUnwrap(TrfsWalkStorage(bytes: walkBytes))
    func resolve(_ path: String, _ followLinks: Bool, from start: UInt64 = 1) -> Walk {
      volume.resolve(
        from: start, relative: bytes(path), followLinks: followLinks,
        storage: walkStorage, in: snapshot)
    }
    XCTAssertEqual(resolve("latest", false), .found(latest))
    XCTAssertEqual(resolve("latest", true), .found(report))
    XCTAssertEqual(resolve("deep/up", true), .found(report))
    XCTAssertEqual(resolve("deep/root", true), .found(1))
    XCTAssertEqual(resolve("deep/escape", true), .escape)
    XCTAssertEqual(resolve("loop", true), .loop)
    XCTAssertEqual(resolve("link40", true), .found(report))
    XCTAssertEqual(resolve("link41", true), .loop)
    XCTAssertEqual(resolve("overflow/x", true), .invalid)
    XCTAssertEqual(resolve("edge", true), .found(report))
    XCTAssertEqual(resolve("edge/x", true), .notDirectory)
    XCTAssertEqual(resolve("../outside", false), .invalid)
    XCTAssertEqual(resolve("latest/inside", false), .notDirectory)
    XCTAssertEqual(resolve("absent", false), .notFound)
    XCTAssertEqual(resolve("docs/bounded", true), .found(report))
    XCTAssertEqual(resolve("bounded", true, from: docs), .escape)
    XCTAssertEqual(resolve("up", true, from: deep), .escape)
    XCTAssertEqual(resolve("inner", false, from: deep), .found(inner))
    XCTAssertEqual(resolve("local", true, from: deep), .found(inner))
    XCTAssertEqual(resolve("", false, from: report), .found(report))
    XCTAssertEqual(resolve("inside", false, from: report), .notDirectory)
    XCTAssertEqual(resolve("anything", false, from: 4096), .damaged)
    XCTAssertEqual(resolve("", false, from: 4096), .damaged)

    var root = [UInt8](repeating: 0, count: 32)
    _ = root.withUnsafeMutableBytes { snapshot.digest.encode(into: $0) }
    let image = disk.sectors.reduce(into: Data()) { $0.append($1) }
    let fileBytes = page0 + Data(count: 904)
    let expected: [[String: Any]] = [
      ["path": "docs", "kind": "directory"],
      [
        "path": "docs/renamed", "kind": "file",
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      [
        "path": "latest", "kind": "symlink",
        "sha256": hex(TestSHA256.hash(bytes("docs/renamed"))),
      ],
      [
        "path": "latest", "kind": "file", "follow": true,
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      [
        "path": "deep/up", "kind": "file", "follow": true,
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      ["path": "deep/root", "kind": "directory", "follow": true],
      ["path": "deep/escape", "error": "escape", "follow": true],
      ["path": "loop", "error": "loop", "follow": true],
      [
        "path": "link40", "kind": "file", "follow": true,
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      ["path": "link41", "error": "loop", "follow": true],
      ["path": "overflow/x", "error": "invalid", "follow": true],
      [
        "path": "edge", "kind": "file", "follow": true,
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      ["path": "edge/x", "error": "notDirectory", "follow": true],
      ["path": "../outside", "error": "invalid"],
      ["path": "latest/inside", "error": "notDirectory"],
      ["path": "absent", "error": "notFound"],
      [
        "path": "docs/bounded", "kind": "file", "follow": true,
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      ["path": "bounded", "root": Int(docs), "error": "escape", "follow": true],
      ["path": "up", "root": Int(deep), "error": "escape", "follow": true],
      ["path": "inner", "root": Int(deep), "kind": "file"],
      ["path": "local", "root": Int(deep), "kind": "file", "follow": true],
      [
        "path": "", "root": Int(report), "kind": "file",
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      ["path": "inside", "root": Int(report), "error": "notDirectory"],
      ["path": "anything", "root": 4096, "error": "damaged"],
      ["path": "", "root": 4096, "error": "damaged"],
    ]

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try image.write(to: imageURL)
    try JSONSerialization.data(withJSONObject: expected).write(to: expectURL)
    let rootHex = hex(root)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    let good = try runChecker(python: python, script: script, image: imageURL, expect: expectURL, root: rootHex)
    XCTAssertEqual(good.0, 0, good.1)
    XCTAssertTrue(good.1.contains("\"records\""), good.1)

    let wrongRoot = String(repeating: "0", count: 64)
    let bad = try runChecker(python: python, script: script, image: imageURL, expect: expectURL, root: wrongRoot)
    XCTAssertNotEqual(bad.0, 0, "a root the boot set did not pin must not authorize the image")

    // The first transaction's records remain backward references in the
    // selected chain. Flipping one byte must fail their authentication even
    // though the externally pinned head digest is unchanged.
    var corrupted = image
    corrupted[3 * 4096] ^= 1
    let corruptedURL = temporary.appendingPathComponent("corrupted.img")
    try corrupted.write(to: corruptedURL)
    let corrupt = try runChecker(python: python, script: script, image: corruptedURL, expect: expectURL, root: rootHex)
    XCTAssertNotEqual(corrupt.0, 0, "a corrupted chain sector must not authenticate")
  }

  func testPythonFormatReferenceValidatesSymlinkTargetBytesAndPadding() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-link-target-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
    func backing(_ raw: [UInt8], corruptPaddingAt paddingIndex: Int? = nil) -> [UInt8] {
      var sector = [UInt8](repeating: 0, count: 4096)
      sector.replaceSubrange(0..<raw.count, with: raw)
      if let paddingIndex { sector[paddingIndex] = 120 }
      return sector
    }
    func image(
      _ raw: [UInt8], length: UInt64? = nil, corruptPaddingAt paddingIndex: Int? = nil
    ) -> (image: Data, root: [UInt8]) {
      syntheticSymlinkImage(
        targetSector: backing(raw, corruptPaddingAt: paddingIndex),
        length: length ?? UInt64(raw.count))
    }

    let controlURL = temporary.appendingPathComponent("control.img")
    func accept(_ raw: [UInt8], because reason: String) throws {
      let control = image(raw)
      try control.image.write(to: controlURL)
      let accepted = try runChecker(
        python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
      XCTAssertEqual(accepted.0, 0, "\(reason): \(accepted.1)")
    }
    try accept(bytes("../docs/file"), because: "dot-dot components are valid link contents")
    let maximumTarget = (0..<17).map { _ in String(repeating: "a", count: 240) }.joined(separator: "/")
    XCTAssertEqual(maximumTarget.count, 4096)
    try accept(bytes(maximumTarget), because: "a 4096-byte target of valid components is valid")

    let malformedURL = temporary.appendingPathComponent("malformed.img")
    func refuse(
      _ raw: [UInt8], length: UInt64? = nil, corruptPaddingAt paddingIndex: Int? = nil,
      because reason: String
    ) throws {
      let malformed = image(raw, length: length, corruptPaddingAt: paddingIndex)
      try malformed.image.write(to: malformedURL)
      let refused = try runChecker(
        python: python, script: script, image: malformedURL, expect: expectURL,
        root: hex(malformed.root))
      XCTAssertNotEqual(refused.0, 0, reason)
    }
    try refuse(bytes("/docs/file"), because: "an absolute target is outside the relative-link format")
    try refuse(bytes("docs//file"), because: "an empty target component is malformed")
    try refuse(bytes("docs/"), because: "a trailing slash makes an empty target component")
    try refuse([97, 1, 98], because: "a control byte is not link content")
    try refuse(
      [UInt8](repeating: 97, count: 256), because: "a target component is at most 255 bytes")
    try refuse(bytes("a"), length: 0, because: "a link inode cannot declare an empty target")
    try refuse(
      bytes("a"), length: 4097, because: "a link target cannot exceed its target sector")
    try refuse(
      bytes("a"), corruptPaddingAt: 1,
      because: "bytes after the declared target length are padding and must be zero")
  }

  /// A multi-page frame publishes every page in one transaction. The first
  /// page copies its index leaf into the transaction and the second revises
  /// that unpublished leaf in place, so the leaf sector can be lower than a
  /// page it names even though both are below the committed tail.
  func testPythonFormatReferenceAcceptsInPlaceIndexRevisionFromMultiPageTransaction() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 64)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())
    let file = try XCTUnwrap(volume.create(1, name: Array("frames.bin".utf8), kind: .file))
    let frame = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 17) })
    XCTAssertTrue(
      frame.withUnsafeBytes {
        volume.writeFrame(file, index: 0, bytes: $0, expected: volume.publication!)
      })
    let snapshot = try XCTUnwrap(volume.snapshot)

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-frame-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try disk.sectors.reduce(into: Data()) { $0.append($1) }.write(to: imageURL)
    let expected: [[String: Any]] = [[
      "path": "frames.bin", "kind": "file",
      "sha256": hex(TestSHA256.hash(Array(frame))),
    ]]
    try JSONSerialization.data(withJSONObject: expected).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let result = try runChecker(
      python: python, script: script, image: imageURL, expect: expectURL, root: digestHex(snapshot))
    XCTAssertEqual(result.0, 0, result.1)
  }

  /// A sparse file may reach the last representable page without ever making
  /// that page's full frame part of its byte range. The independent checker
  /// validates the production writer's chain and index for that boundary
  /// arrangement; the expectation is empty because materializing and hashing
  /// the sparse multi-exabyte byte range is not a bounded checker operation.
  func testPythonFormatReferenceAcceptsAValidLastRepresentablePage() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 64)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())
    let file = try XCTUnwrap(volume.create(1, name: Array("boundary.bin".utf8), kind: .file))
    let boundary = UInt64.max / 4096
    let finalBytes = Data((0..<4095).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 13) })
    XCTAssertTrue(finalBytes.withUnsafeBytes { volume.writePage(file, index: boundary, bytes: $0) })
    let snapshot = try XCTUnwrap(volume.snapshot)
    XCTAssertEqual(volume.length(file, in: snapshot), UInt64.max)

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-boundary-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try disk.sectors.reduce(into: Data()) { $0.append($1) }.write(to: imageURL)
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let result = try runChecker(
      python: python, script: script, image: imageURL, expect: expectURL, root: digestHex(snapshot))
    XCTAssertEqual(result.0, 0, result.1)
  }

  /// Holes contribute their exact zero bytes to a file digest without the
  /// independent checker joining the whole sparse byte stream in memory.
  func testPythonFormatReferenceStreamsSparseFileDigests() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 64)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())
    let file = try XCTUnwrap(volume.create(1, name: Array("sparse.bin".utf8), kind: .file))
    let first = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 2) })
    let last = Data((0..<17).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
    XCTAssertTrue(first.withUnsafeBytes { volume.writePage(file, index: 0, bytes: $0) })
    XCTAssertTrue(last.withUnsafeBytes { volume.writePage(file, index: 3, bytes: $0) })
    let snapshot = try XCTUnwrap(volume.snapshot)
    var logical = first
    logical.append(Data(repeating: 0, count: 8192))
    logical.append(last)

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-sparse-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try disk.sectors.reduce(into: Data()) { $0.append($1) }.write(to: imageURL)
    let expected: [[String: Any]] = [[
      "path": "sparse.bin", "kind": "file",
      "sha256": hex(TestSHA256.hash(Array(logical))),
    ]]
    try JSONSerialization.data(withJSONObject: expected).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let result = try runChecker(
      python: python, script: script, image: imageURL, expect: expectURL, root: digestHex(snapshot))
    XCTAssertEqual(result.0, 0, result.1)
  }

  /// The production writer's copy-on-write branches read back through the
  /// independent implementation: divergent chains, independently reserved
  /// extents in those branches, a chain restarted from the empty root and the
  /// shared prefix are validated in one role-use universe.
  func testPythonFormatReferenceValidatesSnapshotBranchesAndEmptyRootChain() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 256)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())

    func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
    func page(multiply: Int, add: Int) -> Data {
      Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* multiply &+ add) })
    }
    let directory = try XCTUnwrap(volume.create(1, name: bytes("branch"), kind: .directory))
    let base = try XCTUnwrap(volume.create(directory, name: bytes("base.bin"), kind: .file))
    let basePage0 = page(multiply: 3, add: 5)
    XCTAssertTrue(basePage0.withUnsafeBytes { volume.writePage(base, index: 0, bytes: $0) })
    let baseRoot = try XCTUnwrap(volume.snapshot)

    XCTAssertNotNil(volume.reserveExtent(base, sectors: 1))
    let abandoned = try XCTUnwrap(volume.create(directory, name: bytes("abandoned.bin"), kind: .file))
    let abandonedPage = page(multiply: 5, add: 7)
    XCTAssertTrue(abandonedPage.withUnsafeBytes { volume.writePage(abandoned, index: 0, bytes: $0) })
    XCTAssertTrue(page(multiply: 7, add: 9).withUnsafeBytes { volume.writePage(base, index: 1, bytes: $0) })
    let abandonedRoot = try XCTUnwrap(volume.snapshot)

    XCTAssertTrue(volume.branch(from: baseRoot))
    XCTAssertNotNil(volume.reserveExtent(base, sectors: 1))
    let forked = try XCTUnwrap(volume.create(directory, name: bytes("fork.bin"), kind: .file))
    let forkPage = page(multiply: 11, add: 13)
    XCTAssertTrue(forkPage.withUnsafeBytes { volume.writePage(forked, index: 0, bytes: $0) })
    let forkBasePage = page(multiply: 13, add: 15)
    XCTAssertTrue(forkBasePage.withUnsafeBytes { volume.writePage(base, index: 1, bytes: $0) })
    let forkRoot = try XCTUnwrap(volume.snapshot)

    XCTAssertTrue(volume.branch(from: .empty))
    let isolated = try XCTUnwrap(volume.create(1, name: bytes("isolated.bin"), kind: .file))
    XCTAssertTrue(page(multiply: 17, add: 19).withUnsafeBytes { volume.writePage(isolated, index: 0, bytes: $0) })
    let isolatedRoot = try XCTUnwrap(volume.snapshot)
    XCTAssertTrue(volume.branch(from: forkRoot))
    XCTAssertEqual(volume.snapshot, forkRoot)

    let image = disk.sectors.reduce(into: Data()) { $0.append($1) }
    let finalBase = basePage0 + forkBasePage
    let expected: [[String: Any]] = [
      ["path": "branch", "kind": "directory"],
      [
        "path": "branch/base.bin", "kind": "file",
        "sha256": hex(TestSHA256.hash(Array(finalBase))),
      ],
      [
        "path": "branch/fork.bin", "kind": "file",
        "sha256": hex(TestSHA256.hash(Array(forkPage))),
      ],
    ]

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-branch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try image.write(to: imageURL)
    try JSONSerialization.data(withJSONObject: expected).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let retained = [baseRoot, abandonedRoot, isolatedRoot].map(retainedArgument)
    let result = try runChecker(
      python: python, script: script, image: imageURL, expect: expectURL,
      root: digestHex(forkRoot), retained: retained)
    XCTAssertEqual(result.0, 0, result.1)

    // Damage in a page belonging only to the abandoned branch is outside the
    // final head's chain, but it is not outside the retained snapshot's
    // authentication. The retained arguments are therefore part of the boot
    // evidence, not decorative metadata.
    let abandonedSector = try XCTUnwrap(disk.sectors.firstIndex(of: abandonedPage))
    var corrupted = image
    corrupted[abandonedSector * 4096] ^= 1
    let corruptedURL = temporary.appendingPathComponent("corrupted.img")
    try corrupted.write(to: corruptedURL)
    let unreachable = try runChecker(
      python: python, script: script, image: corruptedURL, expect: expectURL,
      root: digestHex(forkRoot))
    XCTAssertEqual(unreachable.0, 0, unreachable.1)
    let retainedResult = try runChecker(
      python: python, script: script, image: corruptedURL, expect: expectURL,
      root: digestHex(forkRoot), retained: retained)
    XCTAssertNotEqual(
      retainedResult.0, 0,
      "a pinned branch must not authenticate after its unique file page is corrupted")
  }

  func testPythonFormatReferenceRejectsMetadataReuseAsFileData() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-reuse-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    // A real data sector makes the same minimal chain valid, so the reused
    // metadata sector below is the behavior under test rather than the shape
    // of the synthetic image.
    let control = syntheticChainImage(pageSector: 3)
    let controlURL = temporary.appendingPathComponent("control.img")
    try control.image.write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let confused = syntheticChainImage(pageSector: 2)
    let confusedURL = temporary.appendingPathComponent("confused.img")
    try confused.image.write(to: confusedURL)
    let refused = try runChecker(
      python: python, script: script, image: confusedURL, expect: expectURL, root: hex(confused.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "a sector already committed as a metadata record must not also authenticate as file data")
  }

  func testPythonFormatReferenceRejectsAuthenticatedDataInsideAReservedExtent() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-extent-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    let control = syntheticExtentImage(pageSector: 3)
    let controlURL = temporary.appendingPathComponent("control.img")
    try control.image.write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let overlapping = syntheticExtentImage(pageSector: 4)
    let overlappingURL = temporary.appendingPathComponent("overlapping.img")
    try overlapping.image.write(to: overlappingURL)
    let refused = try runChecker(
      python: python, script: script, image: overlappingURL, expect: expectURL, root: hex(overlapping.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "an authenticated file page inside the file's rewriteable reserved extent must be damage")

    let disjoint = syntheticTwoExtentImage(secondFirst: 5)
    let disjointURL = temporary.appendingPathComponent("disjoint.img")
    try disjoint.image.write(to: disjointURL)
    let disjointResult = try runChecker(
      python: python, script: script, image: disjointURL, expect: expectURL, root: hex(disjoint.root))
    XCTAssertEqual(disjointResult.0, 0, disjointResult.1)

    let overlappingExtents = syntheticTwoExtentImage(secondFirst: 4)
    let overlapURL = temporary.appendingPathComponent("overlapping-extents.img")
    try overlappingExtents.image.write(to: overlapURL)
    let overlapResult = try runChecker(
      python: python, script: script, image: overlapURL, expect: expectURL, root: hex(overlappingExtents.root))
    XCTAssertNotEqual(
      overlapResult.0, 0,
      "two files must not own rewriteable reservations over the same sector")
  }

  func testPythonFormatReferenceRejectsADirectoryParentCycle() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-cycle-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    let acyclic = syntheticDirectoryCycleImage(cyclic: false)
    let acyclicURL = temporary.appendingPathComponent("acyclic.img")
    try acyclic.image.write(to: acyclicURL)
    let accepted = try runChecker(
      python: python, script: script, image: acyclicURL, expect: expectURL, root: hex(acyclic.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let cyclic = syntheticDirectoryCycleImage(cyclic: true)
    let cyclicURL = temporary.appendingPathComponent("cyclic.img")
    try cyclic.image.write(to: cyclicURL)
    let refused = try runChecker(
      python: python, script: script, image: cyclicURL, expect: expectURL, root: hex(cyclic.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "a valid writer's move check can never publish a directory parent cycle")
  }

  func testPythonFormatReferenceRejectsANonemptyGenerationOneAnchor() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-generation-one-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    let emptyDigest = [UInt8](repeating: 0, count: 32)
    var blank = Data(count: 8192)
    blank.replaceSubrange(
      4096..<8192,
      with: anchor(generation: 1, tail: 2, sectors: 2, head: (0, emptyDigest)))
    let blankURL = temporary.appendingPathComponent("blank.img")
    try blank.write(to: blankURL)
    let blankRoot = hex(emptyDigest)
    let acceptedBlank = try runChecker(
      python: python, script: script, image: blankURL, expect: expectURL, root: blankRoot)
    XCTAssertEqual(acceptedBlank.0, 0, acceptedBlank.1)

    let malformedBase = syntheticChainImage(pageSector: 3)
    let malformedURL = temporary.appendingPathComponent("malformed.img")
    func refuse(
      tail: UInt64, head: (index: Int, digest: [UInt8]), root rootHex: String? = nil,
      because reason: String
    ) throws {
      var malformed = malformedBase.image
      malformed.replaceSubrange(
        4096..<8192,
        with: anchor(generation: 1, tail: tail, sectors: 6, head: head))
      try malformed.write(to: malformedURL)
      let refused = try runChecker(
        python: python, script: script, image: malformedURL, expect: expectURL,
        root: rootHex ?? hex(malformedBase.root))
      XCTAssertNotEqual(refused.0, 0, reason)
    }
    try refuse(
      tail: 2, head: (4, malformedBase.root),
      because: "generation 1 cannot already name a written chain head")
    try refuse(
      tail: 6, head: (0, emptyDigest), root: blankRoot,
      because: "generation 1 cannot move the first unused sector beyond the formatted end")
    try refuse(
      tail: 6, head: (4, malformedBase.root),
      because: "generation 1 is the formatter's empty head at tail 2, never a written chain")
  }

  func testPythonFormatReferenceRejectsABackwardHighWaterMark() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-high-water-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let base = syntheticChainImage(pageSector: 3)

    func imageWithNewerAnchor(tail: UInt64) -> Data {
      var image = base.image
      let newer = anchor(generation: 4, tail: tail, sectors: 6, head: (4, base.root))
      image.replaceSubrange(0..<4096, with: newer)
      return image
    }

    let controlURL = temporary.appendingPathComponent("control.img")
    try imageWithNewerAnchor(tail: 6).write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(base.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let backwardURL = temporary.appendingPathComponent("backward.img")
    try imageWithNewerAnchor(tail: 5).write(to: backwardURL)
    let refused = try runChecker(
      python: python, script: script, image: backwardURL, expect: expectURL, root: hex(base.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "a newer anchor must not move the append-only high-water mark backward")
  }

  func testPythonFormatReferenceRejectsAnUnrepresentablePageMapping() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-page-key-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let boundary = UInt64.max / 4096

    let control = syntheticPageImage(key: boundary)
    let controlURL = temporary.appendingPathComponent("control.img")
    try control.image.write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let malformed = syntheticPageImage(key: boundary + 1)
    let malformedURL = temporary.appendingPathComponent("malformed.img")
    try malformed.image.write(to: malformedURL)
    let refused = try runChecker(
      python: python, script: script, image: malformedURL, expect: expectURL, root: hex(malformed.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "a page mapping beyond every representable byte offset must be damage")
  }

  func testPythonFormatReferenceRejectsAnUnrepresentableIndexPageKey() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-index-key-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let boundary = UInt64.max / 4096

    let control = syntheticIndexedPageImage(leafPageKey: boundary)
    let controlURL = temporary.appendingPathComponent("control.img")
    try control.image.write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let malformed = syntheticIndexedPageImage(leafPageKey: boundary + 1)
    let malformedURL = temporary.appendingPathComponent("malformed.img")
    try malformed.image.write(to: malformedURL)
    let refused = try runChecker(
      python: python, script: script, image: malformedURL, expect: expectURL, root: hex(malformed.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "an index page key beyond every representable byte offset must be damage")
  }

  func testPythonFormatReferenceRejectsAnIndexNodeOutsidePublishingHistory() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-forward-index-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let malformed = syntheticForwardIndexedImage()
    let malformedURL = temporary.appendingPathComponent("malformed.img")
    try malformed.image.write(to: malformedURL)
    let refused = try runChecker(
      python: python, script: script, image: malformedURL, expect: expectURL, root: hex(malformed.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "an index node below the volume tail but outside the publishing history must be damage")
  }

  func testPythonFormatReferenceRejectsAnUnrepresentableTruncateBarrier() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-truncate-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let expectURL = temporary.appendingPathComponent("expect.json")
    try Data("[]".utf8).write(to: expectURL)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path
    let boundary = UInt64.max / 4096 + 1

    let control = syntheticTruncateImage(key: boundary)
    let controlURL = temporary.appendingPathComponent("control.img")
    try control.image.write(to: controlURL)
    let accepted = try runChecker(
      python: python, script: script, image: controlURL, expect: expectURL, root: hex(control.root))
    XCTAssertEqual(accepted.0, 0, accepted.1)

    let malformed = syntheticTruncateImage(key: boundary + 1)
    let malformedURL = temporary.appendingPathComponent("malformed.img")
    try malformed.image.write(to: malformedURL)
    let refused = try runChecker(
      python: python, script: script, image: malformedURL, expect: expectURL, root: hex(malformed.root))
    XCTAssertNotEqual(
      refused.0, 0,
      "a truncate barrier beyond every representable page boundary must be damage")
  }
}
