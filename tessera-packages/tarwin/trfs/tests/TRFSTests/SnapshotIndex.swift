import Foundation
import XCTest

@testable import TRFS

/// Sparse media that counts sector reads, so tests can state what an
/// operation reads rather than how long it took.
final class IndexDisk: TrfsMedia {
  let blocks: UInt64
  var cells = [UInt64: Data]()
  var reads = 0
  var stable = [UInt64: Data]()
  var cuts = [[UInt64: Data]]()
  var trace = false
  init(blocks: UInt64) { self.blocks = blocks }
  init(image: [UInt64: Data], blocks: UInt64) {
    self.blocks = blocks
    cells = image
    stable = image
  }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, dst.count == 4096 else { return false }
    reads += 1
    if let cell = cells[block] {
      cell.copyBytes(to: dst)
    } else {
      dst.initializeMemory(as: UInt8.self, repeating: 0)
    }
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, src.count == 4096 else { return false }
    let data = Data(src)
    if trace {
      // A cut before the write, a torn write, and a cut after it.
      var torn = stable
      torn[block] = data.prefix(512) + (stable[block] ?? Data(count: 4096)).dropFirst(512)
      cuts += [stable, torn]
      stable[block] = data
      cuts.append(stable)
    } else {
      stable[block] = data
    }
    cells[block] = data
    return true
  }
  func flush() -> Bool { true }
}

private struct Random {
  var state: UInt64
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
  mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

final class SnapshotIndexTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  override func tearDown() {
    scratch.deallocate()
    out.deallocate()
  }
  private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

  /// Everything a snapshot answers about the given objects and names.
  private func picture(
    _ v: borrowing TrfsVolume<IndexDisk>, _ root: TrfsSnapshot, directories: [UInt64],
    objects: [UInt64], names: [[UInt8]], pages: UInt64
  ) -> [String] {
    var lines = [String]()
    for directory in directories {
      for name in names {
        lines.append("\(directory)/\(name): \(v.lookup(directory, name: name, in: root))")
      }
      let entries = v.entries(of: directory, in: root)?
        .sorted { $0.name.lexicographicallyPrecedes($1.name) }
        .map { "\($0.name)=\($0.id):\($0.kind)" }
      lines.append("\(directory): \(String(describing: entries))")
    }
    for object in objects {
      lines.append(
        "\(object): \(String(describing: v.kind(of: object, in: root))) "
          + "\(String(describing: v.length(object, in: root))) "
          + "\(String(describing: v.readLink(object, in: root)))")
      guard v.length(object, in: root) != nil else { continue }
      for index in 0..<pages {
        let valid = v.readPage(object, index: index, in: root, into: out)
        lines.append(
          "\(object)@\(index): \(String(describing: valid)) "
            + "\(String(describing: v.pageIsMapped(object, index: index, in: root))) "
            + "\(valid == nil ? 0 : Data(out).hashValue)")
      }
    }
    return lines
  }

  /// The index and the record chain are two descriptions of one state. Run
  /// random namespace and data operations and require every answer from the
  /// index to equal the answer from the chain, for the head and for older
  /// snapshots, before and after a fresh mount.
  ///
  /// A chain answer reads the whole history, so each comparison asks about a
  /// random sample of the objects; `TRFS_INDEX_PARITY_STEPS` lengthens the run
  /// and `TRFS_INDEX_PARITY_EVERY` compares more often.
  private func parity(seed: UInt64, mask: UInt64) throws {
    let environment = ProcessInfo.processInfo.environment
    let steps = environment["TRFS_INDEX_PARITY_STEPS"].flatMap { Int($0) } ?? 110
    let every = environment["TRFS_INDEX_PARITY_EVERY"].flatMap { Int($0) } ?? 9
    let disk = IndexDisk(blocks: 1 << 16)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    v.nameKeyMask = mask
    var random = Random(state: seed)
    let names = (0..<9).map { bytes("n\($0)") }
    var directories: [UInt64] = [1]
    var objects = [UInt64]()
    var kept = [TrfsSnapshot]()
    var changed = 0
    for step in 0..<steps {
      let parent = random.pick(directories), name = random.pick(names)
      let other = random.pick(directories), second = random.pick(names)
      let before = v.snapshot
      switch random.below(13) {
      case 0, 1:
        if let id = v.create(parent, name: name, kind: .file) { objects.append(id) }
      case 2:
        if let id = v.create(parent, name: name, kind: .directory) {
          directories.append(id)
          objects.append(id)
        }
      case 3:
        if let id = v.createSymlink(parent, name: name, target: second) { objects.append(id) }
      case 4:
        let mode = random.pick([TrfsRenameMode.noReplace, .replace, .exchange])
        _ = v.moveFile(parent, name: name, to: other, as: second, mode: mode)
      case 5: _ = v.moveDirectory(parent, name: name, to: other, as: second)
      case 6: _ = v.unlinkFile(parent, name: name)
      case 7: _ = v.unlinkDirectory(parent, name: name, recursive: random.below(2) == 0)
      case 8, 9:
        guard !objects.isEmpty else { continue }
        let file = random.pick(objects), index = UInt64(random.below(5))
        let data = Data(repeating: UInt8(truncatingIfNeeded: step), count: 1 + random.below(4096))
        if let size = v.length(file, in: v.snapshot ?? .empty),
          data.count == 4096 || index * 4096 + UInt64(data.count) >= size
        {
          XCTAssertTrue(data.withUnsafeBytes { v.writePage(file, index: index, bytes: $0) })
        }
      case 10:
        guard !objects.isEmpty else { continue }
        _ = v.resize(
          random.pick(objects), to: UInt64(random.below(5 * 4096)), limit: 1 << 20,
          isUnmapped: { _ in true })
      case 11:
        guard !objects.isEmpty else { continue }
        _ = v.cloneFile(random.pick(objects), from: random.pick(objects))
      default:
        guard !objects.isEmpty else { continue }
        _ = v.allocateZeroPages(
          random.pick(objects), first: UInt64(random.below(5)), count: UInt64(1 + random.below(3)))
      }
      guard let root = v.snapshot, v.snapshot != before else { continue }
      changed += 1
      if changed % (every * 2) == 1, kept.count < 3 { kept.append(root) }
      guard changed % every == 0 || step == steps - 1 else { continue }
      let someDirectories = (0..<3).map { _ in random.pick(directories) }
      let someObjects = objects.isEmpty ? [] : (0..<5).map { _ in random.pick(objects) }
      let indexed = picture(
        v, root, directories: someDirectories, objects: someObjects, names: names, pages: 5)
      v.chainOnly = true
      let chained = picture(
        v, root, directories: someDirectories, objects: someObjects, names: names, pages: 5)
      v.chainOnly = false
      XCTAssertEqual(indexed, chained, "seed \(seed) step \(step)")
      if indexed != chained { return }
    }
    XCTAssertGreaterThan(changed, steps / 4)
    directories = Array(directories.suffix(3)) + [1]
    objects = (0..<6).map { _ in random.pick(objects) }

    var again = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(again.mount())
    again.nameKeyMask = mask
    XCTAssertEqual(again.snapshot, v.snapshot)
    for root in kept + [try XCTUnwrap(again.snapshot)] {
      let indexed = picture(
        again, root, directories: directories, objects: objects, names: names, pages: 5)
      again.chainOnly = true
      let chained = picture(
        again, root, directories: directories, objects: objects, names: names, pages: 5)
      again.chainOnly = false
      XCTAssertEqual(indexed, chained, "seed \(seed) retained root")
    }
  }

  func testIndexAnswersEqualChainAnswersUnderRandomOperations() throws {
    for seed: UInt64 in [0x9e37_79b9_7f4a_7c15, 77] {
      try parity(seed: seed, mask: .max)
    }
  }

  /// With two key bits almost every name collides with another, so names are
  /// placed after one another and removals leave gap markers.
  func testIndexAnswersEqualChainAnswersWhenNameKeysCollide() throws {
    try parity(seed: 0x1234_5678_9abc_def1, mask: 3)
    try parity(seed: 4242, mask: 0)
  }

  /// Enough names to split leaves and internal nodes several levels deep,
  /// then remove them in an order unrelated to their keys until none remain.
  func testLargeDirectoryGrowsAndEmptiesThroughSplitsAndRemovals() throws {
    let disk = IndexDisk(blocks: 1 << 18)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let directory = try XCTUnwrap(v.create(1, name: bytes("many"), kind: .directory))
    // Long names keep few entries in a leaf, so the tree is three levels
    // deep without a directory that takes minutes to build unoptimized.
    let count = 700
    func name(_ i: Int) -> [UInt8] {
      bytes("entry-\(i)-" + String(repeating: "x", count: 200 + i % 40))
    }
    var ids = [UInt64]()
    for i in 0..<count { ids.append(try XCTUnwrap(v.create(directory, name: name(i), kind: .file))) }
    let full = try XCTUnwrap(v.snapshot)
    XCTAssertGreaterThanOrEqual(try depth(of: full, in: v), 3)
    for i in stride(from: 0, to: count, by: 7) {
      XCTAssertEqual(v.lookup(directory, name: name(i), in: full), .file(ids[i]))
    }
    XCTAssertEqual(v.lookup(directory, name: bytes("entry-absent"), in: full), .absent)
    let listed = try XCTUnwrap(v.entries(of: directory, in: full))
    XCTAssertEqual(Set(listed.map(\.id)), Set(ids))
    XCTAssertEqual(listed.count, count)

    var order = Array(0..<count)
    var random = Random(state: 99)
    for i in order.indices.reversed() where i > 0 { order.swapAt(i, random.below(i + 1)) }
    for (done, i) in order.enumerated() {
      XCTAssertTrue(v.unlinkFile(directory, name: name(i)))
      if done % 97 == 0 {
        let head = try XCTUnwrap(v.snapshot)
        XCTAssertEqual(v.lookup(directory, name: name(i), in: head), .absent)
        XCTAssertEqual(try XCTUnwrap(v.entries(of: directory, in: head)).count, count - done - 1)
      }
    }
    let empty = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(try XCTUnwrap(v.entries(of: directory, in: empty)).count, 0)
    XCTAssertTrue(v.unlinkDirectory(1, name: bytes("many")))
    // The full snapshot is still whole: nothing it reads was written over.
    XCTAssertEqual(try XCTUnwrap(v.entries(of: directory, in: full)).count, count)
    XCTAssertEqual(v.lookup(directory, name: name(count - 1), in: full), .file(ids[count - 1]))
  }

  /// A large file's pages leave the index as ranges when it shrinks or is
  /// cloned over, and a clone shares every live page. The pages are allocated
  /// in one transaction, so the nodes it splits are ones it wrote itself.
  func testFilePagesFollowTruncationAndClone() throws {
    let disk = IndexDisk(blocks: 1 << 17)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: bytes("big"), kind: .file))
    let copy = try XCTUnwrap(v.create(1, name: bytes("copy"), kind: .file))
    let pages: UInt64 = 4000
    XCTAssertTrue(v.allocateZeroPages(file, first: 0, count: pages))
    XCTAssertEqual(v.resize(file, to: pages * 4096, limit: 1 << 40, isUnmapped: { _ in true }), .ok)
    XCTAssertGreaterThanOrEqual(try depth(of: try XCTUnwrap(v.snapshot), in: v), 3)
    let marked: [UInt64] = [0, 1000, 2000, 3998]
    for index in marked {
      let data = Data(repeating: UInt8(truncatingIfNeeded: index / 2 + 1), count: 4096)
      XCTAssertTrue(data.withUnsafeBytes { v.writePage(file, index: index, bytes: $0) })
    }
    XCTAssertTrue(Data([7]).withUnsafeBytes { v.writePage(copy, index: 9000, bytes: $0) })
    XCTAssertTrue(v.cloneFile(copy, from: file))
    let cloned = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.length(copy, in: cloned), v.length(file, in: cloned))
    XCTAssertEqual(v.pageIsMapped(copy, index: 9000, in: cloned), false)
    for index in marked + [1, 2001, 3999] {
      XCTAssertEqual(v.pageIsMapped(copy, index: index, in: cloned), true)
      XCTAssertEqual(v.readPage(copy, index: index, in: cloned, into: out), 4096)
      XCTAssertEqual(
        out[17], marked.contains(index) ? UInt8(truncatingIfNeeded: index / 2 + 1) : 0)
    }
    XCTAssertEqual(
      v.resize(file, to: 1000 * 4096 + 5, limit: 1 << 40, isUnmapped: { _ in true }), .ok)
    XCTAssertEqual(v.resize(file, to: pages * 4096, limit: 1 << 40, isUnmapped: { _ in true }), .ok)
    let shrunk = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.pageIsMapped(file, index: 999, in: shrunk), true)
    XCTAssertEqual(v.pageIsMapped(file, index: 1000, in: shrunk), true)
    XCTAssertEqual(v.readPage(file, index: 1000, in: shrunk, into: out), 4096)
    XCTAssertEqual(out[4], UInt8(truncatingIfNeeded: 501))
    XCTAssertEqual(out[5], 0)
    for index in [UInt64(1001), 2000, 3998, 3999] {
      XCTAssertEqual(v.pageIsMapped(file, index: index, in: shrunk), false)
      XCTAssertEqual(v.pageIsMapped(file, index: index, in: cloned), true)
      XCTAssertEqual(v.pageIsMapped(copy, index: index, in: shrunk), true)
    }
  }

  func testIndexRejectsAnUnrepresentablePageKey() throws {
    func put(_ value: UInt64, into data: inout Data, at offset: Int) {
      for index in 0..<8 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    func leaf(pageKey: UInt64) -> Data {
      var data = Data(repeating: 0, count: 4096)
      put(0x0001_0000_5846_5254, into: &data, at: 0)
      data[10] = 1
      data[12] = 72
      put(2, into: &data, at: 32)
      put(pageKey, into: &data, at: 40)
      data[48] = 3
      put(2, into: &data, at: 64)
      data.replaceSubrange(72..<104, with: TestSHA256.hash(Array(Data(repeating: 0, count: 4096))))
      return data
    }

    let disk = IndexDisk(blocks: 8)
    disk.cells[2] = Data(repeating: 0, count: 4096)
    let volume = TrfsVolume(media: disk, scratch: scratch)!
    let boundary = UInt64.max / 4096
    for (key, valid) in [(boundary, true), (boundary + 1, false)] {
      let node = leaf(pageKey: key)
      disk.cells[3] = node
      let digest = TestSHA256.hash(Array(node)).withUnsafeBytes { TrfsDigest($0)! }
      XCTAssertEqual(volume.indexNode(TrfsSnapshot(3, digest), level: 0), valid)
    }
  }

  /// Allocation is a producer of ordinary data-page mappings, so it applies
  /// the same representable-byte-position ceiling before publishing any page.
  func testZeroPageAllocationRejectsUnrepresentablePageKeys() throws {
    let disk = IndexDisk(blocks: 64)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let preallocated = try XCTUnwrap(v.create(1, name: bytes("preallocated"), kind: .file))
    let holes = try XCTUnwrap(v.create(1, name: bytes("holes"), kind: .file))
    let boundary = UInt64.max / 4096

    XCTAssertTrue(v.allocateZeroPageHoles(holes, first: boundary, last: boundary))
    XCTAssertTrue(v.allocateZeroPages(preallocated, first: boundary, count: 1))
    XCTAssertFalse(v.allocateZeroPageHoles(holes, first: boundary + 1, last: boundary + 1))
    XCTAssertFalse(v.allocateZeroPageHoles(holes, first: boundary, last: boundary + 1))
    XCTAssertFalse(v.allocateZeroPages(preallocated, first: boundary + 1, count: 1))
    XCTAssertFalse(v.allocateZeroPages(preallocated, first: boundary, count: 2))
  }

  /// Levels of the index a snapshot's head record names.
  private func depth(of root: TrfsSnapshot, in v: borrowing TrfsVolume<IndexDisk>) throws -> Int {
    XCTAssertTrue(v.read(root))
    let index = TrfsSnapshot(UnsafeRawBufferPointer(scratch), TrfsVolume<IndexDisk>.indexAt)
    XCTAssertTrue(v.indexNode(index, level: nil))
    return Int(scratch[8]) + 1
  }

  /// Index nodes written during a transaction are rewritten in place before
  /// the anchor names them. Whatever prefix of those writes reaches the
  /// media, a mount sees the old state or the new one, whole.
  func testEveryCutOfAnIndexedTransactionMountsOldOrNewState() throws {
    let disk = IndexDisk(blocks: 4096)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let directory = try XCTUnwrap(v.create(1, name: bytes("tree"), kind: .directory))
    let inner = try XCTUnwrap(v.create(directory, name: bytes("inner"), kind: .directory))
    var names = [[UInt8]]()
    for i in 0..<24 {
      names.append(bytes("file-\(i)-" + String(repeating: "y", count: 200)))
      XCTAssertNotNil(v.create(i % 2 == 0 ? directory : inner, name: names[i], kind: .file))
    }
    let file = try XCTUnwrap(v.create(1, name: bytes("data"), kind: .file))
    let old = try XCTUnwrap(v.snapshot)
    disk.trace = true
    XCTAssertTrue(
      Data(repeating: 5, count: 16384).withUnsafeBytes {
        v.writeFrame(file, index: 3, bytes: $0, expected: v.publication!)
      })
    let written = try XCTUnwrap(v.snapshot)
    XCTAssertTrue(v.unlinkDirectory(1, name: bytes("tree"), recursive: true))
    let removed = try XCTUnwrap(v.snapshot)
    disk.trace = false
    var seen = Set<UInt64>()
    for image in disk.cuts {
      var r = TrfsVolume(media: IndexDisk(image: image, blocks: 4096), scratch: scratch)!
      XCTAssertTrue(r.mount())
      let head = try XCTUnwrap(r.snapshot)
      XCTAssertTrue([old, written, removed].contains(head))
      seen.insert(head.block)
      let size = try XCTUnwrap(r.length(file, in: head))
      XCTAssertEqual(size, head == old ? 0 : 7 * 4096)
      XCTAssertEqual(r.pageIsMapped(file, index: 6, in: head), head != old)
      let top = r.lookup(1, name: bytes("tree"), in: head)
      XCTAssertEqual(top, head == removed ? .absent : .directory(directory))
      let count = try XCTUnwrap(r.entries(of: inner, in: head)).count
      XCTAssertEqual(count, head == removed ? 0 : 12)
      // The mounted state takes further writes.
      XCTAssertNotNil(r.create(1, name: bytes("after"), kind: .file))
    }
    XCTAssertEqual(seen.count, 3)
  }

  /// A damaged index node fails the lookup that reads it; it never answers
  /// "absent" for a name that exists.
  func testDamagedIndexNodeFailsClosed() throws {
    let disk = IndexDisk(blocks: 4096)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: bytes("a"), kind: .file))
    XCTAssertTrue(Data([1]).withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) })
    let root = try XCTUnwrap(v.snapshot)
    let records = Set([root.block, file])
    // Flip one byte in every sector that is not a record or an anchor: among
    // them is each index node the head names.
    let index = disk.cells.keys.filter { $0 >= 2 && !records.contains($0) }
    XCTAssertFalse(index.isEmpty)
    for block in index { disk.cells[block]![200] ^= 0x40 }
    XCTAssertEqual(v.lookup(1, name: bytes("a"), in: root), .damaged)
    XCTAssertNil(v.length(file, in: root))
    XCTAssertNil(v.readPage(file, index: 0, in: root, into: out))
    XCTAssertNil(v.entries(of: 1, in: root))
    XCTAssertNil(v.create(1, name: bytes("b"), kind: .file))
    XCTAssertEqual(v.snapshot, root)
    for block in index { disk.cells[block]![200] ^= 0x40 }
    XCTAssertEqual(v.lookup(1, name: bytes("a"), in: root), .file(file))
  }

  /// A volume whose head carries no index is read and written as a record
  /// chain, and a branch between an indexed root and a chain root keeps each
  /// root answered its own way.
  func testChainVolumesStayReadableAndWritable() throws {
    let disk = IndexDisk(blocks: 4096)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    v.chainOnly = true
    let file = try XCTUnwrap(v.create(1, name: bytes("old"), kind: .file))
    XCTAssertTrue(Data([9]).withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) })
    let chain = try XCTUnwrap(v.snapshot)

    var later = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(later.mount())
    XCTAssertEqual(later.lookup(1, name: bytes("old"), in: chain), .file(file))
    let added = try XCTUnwrap(later.create(1, name: bytes("new"), kind: .directory))
    let grown = try XCTUnwrap(later.snapshot)
    XCTAssertEqual(later.lookup(1, name: bytes("new"), in: grown), .directory(added))
    XCTAssertEqual(later.lookup(1, name: bytes("old"), in: grown), .file(file))
    XCTAssertEqual(later.readPage(file, index: 0, in: grown, into: out), 1)
    XCTAssertEqual(out[0], 9)

    // An empty root starts an index; going back to the chain root leaves it.
    XCTAssertTrue(later.branch(from: .empty))
    let fresh = try XCTUnwrap(later.create(1, name: bytes("fresh"), kind: .file))
    let indexed = try XCTUnwrap(later.snapshot)
    XCTAssertEqual(later.lookup(1, name: bytes("old"), in: indexed), .absent)
    XCTAssertEqual(later.lookup(1, name: bytes("old"), in: grown), .file(file))
    XCTAssertTrue(later.branch(from: grown))
    XCTAssertTrue(later.unlinkFile(1, name: bytes("old")))
    let head = try XCTUnwrap(later.snapshot)
    XCTAssertEqual(later.lookup(1, name: bytes("old"), in: head), .absent)
    XCTAssertEqual(later.lookup(1, name: bytes("new"), in: head), .directory(added))
    XCTAssertEqual(later.lookup(1, name: bytes("fresh"), in: indexed), .file(fresh))
    XCTAssertTrue(later.branch(from: indexed))
    XCTAssertNotNil(later.create(1, name: bytes("more"), kind: .file))
    XCTAssertEqual(later.lookup(1, name: bytes("fresh"), in: later.snapshot!), .file(fresh))
  }

  /// A transaction that runs out of space publishes nothing and leaves its
  /// sectors free: the same volume then takes a smaller transaction.
  func testFailedTransactionGivesItsSectorsBack() throws {
    let disk = IndexDisk(blocks: 24)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: bytes("f"), kind: .file))
    let root = try XCTUnwrap(v.snapshot)
    XCTAssertFalse(v.allocateZeroPages(file, first: 0, count: 40))
    XCTAssertEqual(v.lastFailure, .spaceExhausted)
    XCTAssertEqual(v.snapshot, root)
    XCTAssertTrue(v.allocateZeroPages(file, first: 0, count: 4))
    XCTAssertEqual(v.pageIsMapped(file, index: 3, in: try XCTUnwrap(v.snapshot)), true)
    XCTAssertEqual(v.pageIsMapped(file, index: 3, in: root), false)
  }

  /// A device sized by `TrfsLayout.sectorBound` takes the whole workload the
  /// bound describes, for short and longest names and for few and many pages.
  func testSectorBoundIsEnoughForTheWorkloadItDescribes() throws {
    for (files, length, pages): (Int, Int, UInt64) in [(1, 1, 1), (2, 255, 40), (150, 255, 0), (40, 9, 6)] {
      let total = UInt64(files) * pages
      let disk = IndexDisk(blocks: TrfsLayout.sectorBound(names: UInt64(files) + 1, pages: total))
      var v = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(v.formatBlank())
      let directory = try XCTUnwrap(v.create(1, name: bytes("d"), kind: .directory))
      let page = Data(repeating: 7, count: 4096)
      for file in 0..<files {
        let name = bytes(String(file) + String(repeating: "n", count: length - String(file).count))
        let id = try XCTUnwrap(
          v.create(directory, name: name, kind: .file), "\(files) files, name \(file)")
        for index in 0..<pages {
          XCTAssertTrue(
            page.withUnsafeBytes { v.writePage(id, index: index, bytes: $0) },
            "\(files) files, page \(index) of \(file)")
        }
      }
      XCTAssertNil(v.lastFailure)
    }
  }
}
