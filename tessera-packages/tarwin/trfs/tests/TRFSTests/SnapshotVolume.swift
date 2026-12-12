import Foundation
import XCTest

@testable import TRFS

private let zero = Data(repeating: 0, count: 4096)
private final class Disk: TrfsMedia {
  let blocks: UInt64
  var stable, live: [Data]
  var cuts = [[Data]](), trace = false, refuseFlush = false
  var unreadable: UInt64?
  var discards = [(first: UInt64, count: UInt64)]()
  var discardResult = true
  init(_ cells: [Data] = Array(repeating: zero, count: 48)) {
    stable = cells
    live = cells
    blocks = UInt64(cells.count)
  }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, block != unreadable, dst.count == 4096 else { return false }
    live[Int(block)].copyBytes(to: dst)
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, src.count == 4096 else { return false }
    let i = Int(block)
    live[i] = Data(src)
    if trace {
      var torn = stable
      torn[i].replaceSubrange(..<512, with: live[i].prefix(512))
      cuts += [stable, torn, live]
    }
    return true
  }
  func flush() -> Bool {
    if trace { cuts += [stable, live] }
    guard !refuseFlush else { return false }
    stable = live
    return true
  }
  func discard(_ first: UInt64, count: UInt64) -> Bool {
    discards.append((first, count))
    return discardResult
  }
}

private func putLE(_ value: UInt64, into data: inout Data, at offset: Int) {
  for index in 0..<8 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}
private func metadataRecord(
  object: UInt64, key: UInt64 = 0, value: UInt64 = 0, tag: UInt8, subtype: UInt8 = 0,
  name: [UInt8] = []
) -> Data {
  var record = Data(repeating: 0, count: 4096)
  putLE(0x0001_0000_4e46_5254, into: &record, at: 0)
  putLE(object, into: &record, at: 8)
  putLE(key, into: &record, at: 16)
  putLE(value, into: &record, at: 24)
  record[112] = tag
  record[113] = subtype
  record[114] = UInt8(name.count)
  record.replaceSubrange(128..<(128 + name.count), with: name)
  return record
}
private func fixtureAnchor(
  generation: UInt64, tail: UInt64, blocks: UInt64, headBlock: UInt64, headDigest: [UInt8]
) -> Data {
  var anchor = Data(repeating: 0, count: 4096)
  putLE(0x0001_0000_5346_5254, into: &anchor, at: 0)
  putLE(generation, into: &anchor, at: 8)
  putLE(tail, into: &anchor, at: 16)
  putLE(blocks, into: &anchor, at: 24)
  putLE(headBlock, into: &anchor, at: 32)
  anchor.replaceSubrange(40..<72, with: headDigest)
  let checksum = TestSHA256.hash(Array(anchor[..<4064]))
  anchor.replaceSubrange(4064..<4096, with: checksum)
  return anchor
}

private final class Frames: TrfsSnapshotFrames {
  let inode: UInt64
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 16384)
  init(_ inode: UInt64) { self.inode = inode }
  deinit { page.deallocate() }
  func file(for object: UInt64) -> UInt64? { object == 99 ? inode : nil }
  func mayWrite(_ object: UInt64) -> Bool { object == 99 }
  func acquire(_ bytes: UInt64) -> UInt64? { bytes == 16384 ? 0x4000 : nil }
  func mapping(_ physical: UInt64) -> UnsafeMutableRawBufferPointer? {
    physical == 0x4000 ? page : nil
  }
  func release(_ physical: UInt64, bytes: UInt64) {
    page.initializeMemory(as: UInt8.self, repeating: 0)
  }
}
final class SnapshotVolumeTests: XCTestCase {
  let a: [UInt8] = [97], b: [UInt8] = [98]
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let walkBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  lazy var walk = TrfsWalkStorage(bytes: walkBytes)!
  deinit {
    scratch.deallocate()
    out.deallocate()
    walkBytes.deallocate()
  }

  func testFormatterRequiresTwoReadableZeroAnchorsAndFreesOnlyTheVolumeBody() throws {
    for slot in 0...1 {
      var cells = Array(repeating: zero, count: 48)
      cells[slot][173] = 1
      let disk = Disk(cells)
      var volume = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertFalse(volume.formatBlank())
      XCTAssertTrue(disk.discards.isEmpty)
      XCTAssertEqual(disk.live[slot], cells[slot])
      XCTAssertEqual(disk.live[1 - slot], zero)

      let unreadable = Disk()
      unreadable.unreadable = UInt64(slot)
      let unreadableScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
      defer { unreadableScratch.deallocate() }
      var refused = TrfsVolume(media: unreadable, scratch: unreadableScratch)!
      XCTAssertFalse(refused.formatBlank())
      XCTAssertTrue(unreadable.discards.isEmpty)
      XCTAssertEqual(unreadable.live[slot], zero)
    }

    let disk = Disk()
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())
    XCTAssertEqual(disk.discards.count, 1)
    XCTAssertEqual(disk.discards.first?.first, 2)
    XCTAssertEqual(disk.discards.first?.count, disk.blocks - 2)
    XCTAssertEqual(disk.live[0], zero)
    XCTAssertNotEqual(disk.live[1], zero)

    // The formatting transaction is valid media state: a new mount selects the
    // generation-one anchor, while a discard refusal does not prevent it.
    var check = TrfsVolume(media: disk, scratch: out)!
    XCTAssertTrue(check.mount())
    let refusingDiscard = Disk()
    refusingDiscard.discardResult = false
    let separateScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { separateScratch.deallocate() }
    var formatted = TrfsVolume(media: refusingDiscard, scratch: separateScratch)!
    XCTAssertTrue(formatted.formatBlank())
    XCTAssertEqual(refusingDiscard.discards.count, 1)
  }

  func testMountRejectsGenerationOneWithAChainHead() throws {
    var cells = Array(repeating: zero, count: 8)
    let record = metadataRecord(object: 2, tag: 2, subtype: 1)
    cells[2] = record
    cells[1] = fixtureAnchor(
      generation: 1, tail: 3, blocks: 8, headBlock: 2,
      headDigest: TestSHA256.hash(Array(record)))
    let disk = Disk(cells)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertFalse(volume.mount())
  }

  func testMountRejectsGenerationOneBeyondTheFormattedTail() throws {
    var cells = Array(repeating: zero, count: 8)
    cells[1] = fixtureAnchor(
      generation: 1, tail: 3, blocks: 8, headBlock: 0,
      headDigest: Array(repeating: 0, count: 32))
    let disk = Disk(cells)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertFalse(volume.mount())
  }

  func testMaximumGenerationRefusesPublicationBeforeAnyWrite() throws {
    var controlCells = Array(repeating: zero, count: 8)
    controlCells[1] = fixtureAnchor(
      generation: UInt64.max - 2, tail: 2, blocks: 8, headBlock: 0,
      headDigest: Array(repeating: 0, count: 32))
    let controlDisk = Disk(controlCells)
    var control = TrfsVolume(media: controlDisk, scratch: out)!
    XCTAssertTrue(control.mount())
    let file = try XCTUnwrap(control.create(1, name: a, kind: .file))
    XCTAssertTrue(Data([7]).withUnsafeBytes { control.writePage(file, index: 0, bytes: $0) })
    let exhausted = controlDisk.live
    XCTAssertEqual(controlDisk.stable, exhausted)
    XCTAssertNil(control.create(1, name: b, kind: .file))
    XCTAssertEqual(control.lastFailure, .generationExhausted)
    XCTAssertEqual(
      control.resize(file, to: 0, limit: 1, isUnmapped: { _ in true }), .noSpace)
    XCTAssertEqual(control.lastFailure, .generationExhausted)
    XCTAssertFalse(Data([8]).withUnsafeBytes { control.writePage(file, index: 0, bytes: $0) })
    XCTAssertEqual(control.lastFailure, .generationExhausted)
    XCTAssertEqual(controlDisk.live, exhausted)
    XCTAssertEqual(controlDisk.stable, exhausted)

    var cells = Array(repeating: zero, count: 8)
    cells[1] = fixtureAnchor(
      generation: UInt64.max, tail: 2, blocks: 8, headBlock: 0,
      headDigest: Array(repeating: 0, count: 32))
    let disk = Disk(cells)
    let before = disk.live
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.mount())
    XCTAssertNil(volume.create(1, name: a, kind: .file))
    XCTAssertEqual(volume.lastFailure, .generationExhausted)
    XCTAssertEqual(disk.live, before)
    XCTAssertEqual(disk.stable, before)
  }

  func testLinksStayRelativeToTheAuthorizedNodeAndSnapshot() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let disk = Disk()
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let dir = try XCTUnwrap(v.create(1, name: a, kind: .directory))
    let child = try XCTUnwrap(v.create(dir, name: b, kind: .directory))
    let file = try XCTUnwrap(v.create(dir, name: bytes("file"), kind: .file))
    let link = try XCTUnwrap(v.createSymlink(child, name: a, target: bytes("../file")))
    _ = try XCTUnwrap(v.createSymlink(dir, name: bytes("step"), target: bytes("./b")))
    let old = try XCTUnwrap(v.snapshot)
    let path = bytes("step/a")
    XCTAssertEqual(v.resolve(from: dir, relative: path, followLinks: true, storage: walk, in: old), .found(file))
    XCTAssertEqual(v.resolve(from: child, relative: a, followLinks: true, storage: walk, in: old), .escape)
    XCTAssertEqual(v.resolve(from: child, relative: a, followLinks: false, storage: walk, in: old), .found(link))
    XCTAssertEqual(v.resolve(from: dir, relative: path, followLinks: false, storage: walk, in: old), .notDirectory)
    XCTAssertNil(v.length(link, in: old))
    XCTAssertTrue(v.moveFile(child, name: a, to: dir, as: bytes("moved")))
    XCTAssertEqual(v.resolve(from: dir, relative: bytes("moved"), followLinks: true, storage: walk,
      in: v.snapshot!), .escape)
    XCTAssertTrue(v.unlinkFile(dir, name: bytes("moved")))
    XCTAssertEqual(v.lookup(dir, name: bytes("file"), in: v.snapshot!), .file(file))
    _ = try XCTUnwrap(v.createSymlink(child, name: a, target: a))
    XCTAssertEqual(v.resolve(from: child, relative: a, followLinks: true, storage: walk, in: v.snapshot!), .loop)
    XCTAssertTrue(v.branch(from: old))
    var pinned = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(pinned.mount(expected: old.digest))
    XCTAssertEqual(pinned.resolve(from: dir, relative: path, followLinks: true, storage: walk, in: old),
      .found(file))
    XCTAssertNil(pinned.createSymlink(dir, name: bytes("another"), target: b))
  }

  func testDirectoryEnumerationUsesNewestEntriesWhiteoutsAndSnapshot() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let disk = Disk()
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: bytes("keep"), kind: .file))
    let doomed = try XCTUnwrap(v.create(1, name: bytes("doomed"), kind: .file))
    let directory = try XCTUnwrap(v.create(1, name: bytes("child"), kind: .directory))
    let link = try XCTUnwrap(v.createSymlink(1, name: bytes("link"), target: bytes("keep")))
    let before = try XCTUnwrap(v.snapshot)
    let initial = try XCTUnwrap(v.entries(of: 1, in: before))
    XCTAssertEqual(initial.count, 4)
    XCTAssertEqual(
      Set(initial.map(\.name)),
      [bytes("link"), bytes("child"), bytes("doomed"), bytes("keep")])
    XCTAssertTrue(initial.contains(TrfsDirectoryEntry(id: file, kind: .file, name: bytes("keep"))))
    XCTAssertTrue(initial.contains(TrfsDirectoryEntry(id: doomed, kind: .file, name: bytes("doomed"))))
    XCTAssertTrue(initial.contains(TrfsDirectoryEntry(
      id: directory, kind: .directory, name: bytes("child"))))
    XCTAssertTrue(initial.contains(TrfsDirectoryEntry(id: link, kind: .symlink, name: bytes("link"))))

    XCTAssertTrue(v.unlinkFile(1, name: bytes("doomed")))
    let after = try XCTUnwrap(v.snapshot)
    let live = try XCTUnwrap(v.entries(of: 1, in: after))
    XCTAssertEqual(live.count, 3)
    XCTAssertFalse(live.contains(where: { $0.name == bytes("doomed") }))
    XCTAssertEqual(try XCTUnwrap(v.entries(of: 1, in: before)).count, 4)

    let replacement = try XCTUnwrap(v.create(1, name: bytes("replacement"), kind: .file))
    XCTAssertTrue(v.moveFile(1, name: bytes("replacement"), to: 1, as: bytes("keep"), mode: .replace))
    let replaced = try XCTUnwrap(v.entries(of: 1, in: try XCTUnwrap(v.snapshot)))
    let keeps = replaced.filter { $0.name == bytes("keep") }
    XCTAssertEqual(keeps.map(\.id), [replacement])
    XCTAssertFalse(replaced.contains(where: { $0.name == bytes("replacement") }))

    disk.unreadable = after.block
    XCTAssertNil(v.entries(of: 1, in: after))
    disk.unreadable = nil
    XCTAssertNil(v.entries(of: file, in: after))
  }

  func testLinkCommitCrashCutsAndTargetIntegrity() throws {
    let disk = Disk()
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    for invalid: [UInt8] in [[], [47, 97], [97, 47], [97, 0], [97, 47, 47, 98],
      Array(repeating: 97, count: 256), Array(repeating: 97, count: 4097)] {
      XCTAssertNil(v.createSymlink(1, name: b, target: invalid))
    }
    XCTAssertNil(v.create(1, name: b, kind: .symlink))
    disk.trace = true
    let id = try XCTUnwrap(v.createSymlink(1, name: b, target: a))
    let root = try XCTUnwrap(v.snapshot)
    var absent = false, present = false
    for cut in disk.cuts {
      var read = TrfsVolume(media: Disk(cut), scratch: scratch)!
      XCTAssertTrue(read.mount())
      switch read.resolve(from: 1, relative: b, followLinks: true, storage: walk, in: read.snapshot!) {
      case .found(file): present = true
      case .notFound: absent = true
      default: XCTFail("torn link")
      }
    }
    XCTAssertTrue(absent && present)
    disk.live[Int(id - 1)][0] ^= 1
    XCTAssertEqual(v.resolve(from: 1, relative: b, followLinks: true, storage: walk, in: root), .damaged)
    XCTAssertEqual(v.lookup(1, name: a, in: root), .file(file))
  }

  func testAllWriteAndFlushCutsOfRenameGiveExactlyOneName() throws {
    let disk = Disk()
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    disk.trace = true
    XCTAssertTrue(v.moveFile(1, name: a, to: 1, as: b))
    XCTAssertFalse(disk.cuts.isEmpty)
    var old = false
    var new = false
    for image in disk.cuts {
      let d = Disk(image)
      var reopened = TrfsVolume(media: d, scratch: scratch)!
      XCTAssertTrue(reopened.mount())
      let root = try XCTUnwrap(reopened.snapshot)
      switch (reopened.lookup(1, name: a, in: root), reopened.lookup(1, name: b, in: root)) {
      case (.file(file), .absent): old = true
      case (.absent, .file(file)): new = true
      default: XCTFail("rename exposed a hybrid namespace")
      }
    }
    XCTAssertTrue(old && new)
  }

  func testAtomicReplaceAndExchangeOfFileAndLinkAcrossDirectoryCrashCuts() throws {
    for mode: TrfsRenameMode in [.replace, .exchange] {
      let disk = Disk()
      var writer = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(writer.formatBlank())
      let dir = try XCTUnwrap(writer.create(1, name: b, kind: .directory))
      let file = try XCTUnwrap(writer.create(1, name: a, kind: .file))
      let link = try XCTUnwrap(writer.createSymlink(dir, name: b, target: a))
      let old = try XCTUnwrap(writer.snapshot)
      XCTAssertFalse(writer.moveFile(1, name: a, to: dir, as: b))
      XCTAssertFalse(writer.moveFile(1, name: a, to: dir, as: a, mode: .exchange))
      XCTAssertFalse(writer.moveFile(1, name: a, to: 1, as: b, mode: mode))
      XCTAssertTrue(writer.moveFile(1, name: a, to: 1, as: a, mode: mode))
      XCTAssertEqual(writer.snapshot, old)
      disk.trace = true
      XCTAssertTrue(writer.moveFile(1, name: a, to: dir, as: b, mode: mode))
      let new = try XCTUnwrap(writer.snapshot)
      XCTAssertNotEqual(old, new)
      var sawOld = false, sawNew = false
      for cut in disk.cuts {
        var recovered = TrfsVolume(media: Disk(cut), scratch: scratch)!
        XCTAssertTrue(recovered.mount())
        let root = try XCTUnwrap(recovered.snapshot)
        let source = recovered.lookup(1, name: a, in: root)
        let target = recovered.lookup(dir, name: b, in: root)
        if root == old {
          sawOld = true
          XCTAssertEqual(source, .file(file))
          XCTAssertEqual(target, .symlink(link))
        } else {
          sawNew = true
          XCTAssertEqual(root, new)
          XCTAssertEqual(source, mode == .exchange ? .symlink(link) : .absent)
          XCTAssertEqual(target, .file(file))
        }
      }
      XCTAssertTrue(sawOld && sawNew)
      XCTAssertEqual(writer.lookup(dir, name: b, in: old), .symlink(link))
    }
  }

  func testReplacePreservesOpenInodeAndFailsClosedOnCorruptDestination() throws {
    let disk = Disk()
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    // Written as a record chain without an index, so each name's newest
    // record is its own sector and one name can be damaged alone.
    v.chainOnly = true
    let second = try XCTUnwrap(v.create(1, name: b, kind: .file))
    XCTAssertTrue(Data([211]).withUnsafeBytes { v.writePage(second, index: 0, bytes: $0) })
    let first = try XCTUnwrap(v.create(1, name: a, kind: .file))
    let head = try XCTUnwrap(v.snapshot)
    disk.unreadable = second + 1
    XCTAssertEqual(v.lookup(1, name: a, in: head), .file(first))
    XCTAssertEqual(v.lookup(1, name: b, in: head), .damaged)
    XCTAssertFalse(v.moveFile(1, name: a, to: 1, as: b, mode: .replace))
    XCTAssertEqual(v.snapshot, head)
    disk.unreadable = nil
    XCTAssertTrue(v.moveFile(1, name: a, to: 1, as: b, mode: .replace))
    let changed = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.lookup(1, name: b, in: changed), .file(first))
    XCTAssertEqual(v.readPage(second, index: 0, in: changed, into: out), 1)
    XCTAssertEqual(out[0], 211)
    XCTAssertTrue(v.moveFile(1, name: b, to: 1, as: a, mode: .replace))
  }

  func testResizeIsSparseAndDoesNotResurrectRemovedBytesAfterRemount() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    let fill = Data(repeating: 0xa5, count: 4096)
    for i: UInt64 in [0, 2] {
      XCTAssertTrue(fill.withUnsafeBytes { v.writePage(file, index: i, bytes: $0) })
    }
    let full = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.resize(file, to: 5, limit: .max) { range in
      XCTAssertEqual(range, 5..<12288); return false
    }, .busy)
    XCTAssertEqual(v.resize(file, to: 4097, limit: 4096) { _ in XCTFail(); return true }, .outOfRange)
    XCTAssertEqual(v.snapshot, full)
    XCTAssertEqual(v.resize(file, to: 5, limit: .max) { _ in true }, .ok)
    XCTAssertEqual(v.resize(file, to: .max, limit: .max) { _ in XCTFail(); return false }, .ok)
    var cold = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(cold.mount())
    let root = try XCTUnwrap(cold.snapshot)
    XCTAssertEqual(cold.readPage(file, index: 0, in: root, into: out), 4096)
    XCTAssertTrue(out.prefix(5).allSatisfy { $0 == 0xa5 })
    XCTAssertTrue(out.dropFirst(5).allSatisfy { $0 == 0 })
    for i: UInt64 in [1, 2, .max / 4096] {
      XCTAssertEqual(cold.readPage(file, index: i, in: root, into: out), i == .max / 4096 ? 4095 : 4096)
      XCTAssertTrue(out.allSatisfy { $0 == 0 })
    }
    XCTAssertEqual(cold.readPage(file, index: 2, in: full, into: out), 4096)
    XCTAssertEqual(Data(out), fill)
    XCTAssertTrue(fill.withUnsafeBytes { cold.writePage(file, index: 2, bytes: $0) })
    XCTAssertEqual(cold.readPage(file, index: 2, in: cold.snapshot!, into: out), 4096)
    XCTAssertEqual(Data(out), fill)
    XCTAssertEqual(cold.resize(file, to: 0, limit: .max) { _ in true }, .ok)
    XCTAssertEqual(cold.resize(file, to: 12288, limit: .max) { _ in XCTFail(); return false }, .ok)
    XCTAssertEqual(cold.readPage(file, index: 2, in: cold.snapshot!, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 0 })
  }

  func testPartialTruncateCrashNeverExposesMixedLengthAndData() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let id = try XCTUnwrap(v.create(1, name: a, kind: .file))
    XCTAssertTrue(Data(repeating: 29, count: 4096).withUnsafeBytes {
      v.writePage(id, index: 0, bytes: $0)
    })
    let old = try XCTUnwrap(v.snapshot)
    d.trace = true
    XCTAssertEqual(v.resize(id, to: 10, limit: 4096) { _ in true }, .ok)
    let new = try XCTUnwrap(v.snapshot)
    var before = false, after = false
    for cut in d.cuts {
      var cold = TrfsVolume(media: Disk(cut), scratch: scratch)!
      XCTAssertTrue(cold.mount())
      let head = try XCTUnwrap(cold.snapshot)
      let valid = try XCTUnwrap(cold.readPage(id, index: 0, in: head, into: out))
      if head == old {
        before = true; XCTAssertEqual(valid, 4096)
      } else {
        after = true; XCTAssertEqual(head, new); XCTAssertEqual(valid, 10)
      }
      XCTAssertTrue(out.prefix(valid).allSatisfy { $0 == 29 })
      XCTAssertTrue(out.dropFirst(valid).allSatisfy { $0 == 0 })
    }
    XCTAssertTrue(before && after)
  }

  func testWriteCrashCutsPreserveWholeDataAndSize() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    XCTAssertTrue(Data([11]).withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) })
    d.trace = true
    XCTAssertTrue(
      Data(repeating: 33, count: 4096).withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) })
    XCTAssertFalse(d.cuts.isEmpty)
    for image in d.cuts {
      var r = TrfsVolume(media: Disk(image), scratch: scratch)!
      XCTAssertTrue(r.mount())
      let n = try XCTUnwrap(r.readPage(file, index: 0, in: r.snapshot!, into: out))
      if n == 1 {
        XCTAssertEqual(out[0], 11)
        XCTAssertTrue(out.dropFirst().allSatisfy { $0 == 0 })
      } else {
        XCTAssertEqual(n, 4096)
        XCTAssertTrue(out.allSatisfy { $0 == 33 })
      }
    }
  }

  func testBranchPinsOldBytesAndVerifiedMountRefusesMutations() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let dir = try XCTUnwrap(v.create(1, name: a, kind: .directory))
    let file = try XCTUnwrap(v.create(dir, name: b, kind: .file))
    let contents = Data([7, 8, 9])
    XCTAssertTrue(contents.withUnsafeBytes { v.writePage(file, index: 1, bytes: $0) })
    let old = v.snapshot!
    XCTAssertTrue(v.unlinkFile(dir, name: b))
    let unlinked = v.snapshot!
    XCTAssertEqual(v.lookup(dir, name: b, in: unlinked), .absent)
    XCTAssertTrue(v.branch(from: old))
    XCTAssertEqual(v.lookup(dir, name: b, in: v.snapshot!), .file(file))
    XCTAssertEqual(v.readPage(file, index: 0, in: old, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 0 })
    XCTAssertEqual(v.readPage(file, index: 1, in: old, into: out), 3)
    XCTAssertEqual(Data(out.prefix(3)), contents)
    XCTAssertEqual(v.readPage(file, index: 2, in: old, into: out), 0)
    // Persist an actual disk image and reopen without any allocator state.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try d.stable.reduce(into: Data()) { $0.append($1) }.write(to: url)
    let bytes = try Data(contentsOf: url)
    let cells = stride(from: 0, to: bytes.count, by: 4096).map {
      bytes.subdata(in: $0..<($0 + 4096))
    }
    let disk = Disk(cells)
    var boot = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertFalse(boot.mount(expected: unlinked.digest))
    XCTAssertTrue(boot.mount(expected: old.digest))
    XCTAssertNil(boot.create(dir, name: a, kind: .file))
    XCTAssertFalse(boot.branch(from: old))
    XCTAssertEqual(boot.lookup(dir, name: b, in: old), .file(file))
    XCTAssertEqual(boot.lookup(dir, name: b, in: unlinked), .damaged)
    XCTAssertNil(boot.readPage(file, index: 1, in: unlinked, into: out))
    let frames = Frames(file)
    withUnsafePointer(to: &boot) { pointer in
      let store = TrfsSnapshotStore(volume: pointer, root: old, frames: frames)
      XCTAssertFalse(store.mayFault(object: 99, write: true))
      XCTAssertFalse(store.mayFault(object: file, write: false))
      XCTAssertFalse(store.load(object: 99, offset: 0, valid: 4096, into: 0x4000))
      XCTAssertTrue(store.load(object: 99, offset: 0, valid: 4099, into: 0x4000))
      XCTAssertEqual(Data(frames.page[4096..<4099]), contents)
    }
  }

  func testMutableFrameHasOneCommitAndRejectsStaleBindings() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    XCTAssertTrue(Data([1]).withUnsafeBytes { v.writePage(file, index: 3, bytes: $0) })
    let old = try XCTUnwrap(v.snapshot)
    let frames = Frames(file)
    try withUnsafeMutablePointer(to: &v) { ptr in
      var mount = try XCTUnwrap(TrfsSnapshotStore(writer: ptr, frames: frames))
      var stale = try XCTUnwrap(TrfsSnapshotStore(writer: ptr, frames: frames))
      XCTAssertTrue(mount.load(object: 99, offset: 0, valid: 12289, into: 0x4000))
      frames.page.initializeMemory(as: UInt8.self, repeating: 0x63)
      XCTAssertFalse(mount.store(object: file, offset: 0, valid: 12289, from: 0x4000))
      XCTAssertFalse(mount.store(object: 99, offset: 0, valid: 16384, from: 0x4000))
      d.trace = true
      XCTAssertTrue(mount.store(object: 99, offset: 0, valid: 12289, from: 0x4000))
      XCTAssertFalse(stale.mayFault(object: 99, write: true))
      XCTAssertFalse(stale.store(object: 99, offset: 0, valid: 12289, from: 0x4000))
      XCTAssertTrue(mount.mayFault(object: 99, write: true))
    }
    let current = try XCTUnwrap(v.snapshot)
    for image in d.cuts {
      var m = TrfsVolume(media: Disk(image), scratch: scratch)!
      XCTAssertTrue(m.mount())
      let root = try XCTUnwrap(m.snapshot)
      XCTAssertTrue(root == old || root == current)
      for index in UInt64(0)...3 {
        let count = index == 3 ? 1 : 4096
        XCTAssertEqual(m.readPage(file, index: index, in: root, into: out), count)
        let expected: UInt8 = root == current ? 0x63 : index == 3 ? 1 : 0
        XCTAssertTrue(out.prefix(count).allSatisfy { $0 == expected })
        XCTAssertTrue(out.dropFirst(count).allSatisfy { $0 == 0 })
      }
    }
    let raw = UnsafeMutableRawBufferPointer(rebasing: out[..<32])
    XCTAssertTrue(current.digest.encode(into: raw))
    let diskRoot = try XCTUnwrap(TrfsDigest(.init(raw)))
    var boot = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(boot.mount(expected: diskRoot))
    withUnsafeMutablePointer(to: &boot) {
      XCTAssertNil(TrfsSnapshotStore(writer: $0, frames: frames))
    }
  }

  func testFailedWideFrameLoadScrubsEveryAuthenticatedPrefixBeforeReturn() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    XCTAssertTrue(Data(repeating: 0x5a, count: 4096).withUnsafeBytes {
      v.writePage(file, index: 0, bytes: $0)
    })
    XCTAssertTrue(Data([1, 2, 3]).withUnsafeBytes { v.writePage(file, index: 1, bytes: $0) })
    let root = try XCTUnwrap(v.snapshot)
    let frames = Frames(file)
    try withUnsafePointer(to: &v) { pointer in
      let store = TrfsSnapshotStore(volume: pointer, root: root, frames: frames)
      XCTAssertTrue(store.load(object: 99, offset: 0, valid: 4099, into: 0x4000))
      XCTAssertTrue(frames.page[..<4096].allSatisfy { $0 == 0x5a })

      // Corrupt the sector holding the second page's bytes. This makes the
      // second authenticated page fail after the first page has already been
      // copied into the 16 KiB frame.
      let sector = try XCTUnwrap(
        d.live.firstIndex {
          $0.starts(with: [1, 2, 3]) && $0.dropFirst(3).allSatisfy { $0 == 0 }
        })
      d.live[sector][0] ^= 1
      frames.page.initializeMemory(as: UInt8.self, repeating: 0xa5)
      XCTAssertFalse(store.load(object: 99, offset: 0, valid: 4099, into: 0x4000))
      XCTAssertTrue(frames.page.allSatisfy { $0 == 0 })
    }
  }

  func testSystemMountMeasuresOnlyTheVerifiedHeadAndNeverRetriesAnUncertainExtend() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    _ = try XCTUnwrap(v.create(1, name: a, kind: .file))
    let older = try XCTUnwrap(v.snapshot)
    _ = try XCTUnwrap(v.create(1, name: b, kind: .file))
    let root = try XCTUnwrap(v.snapshot)
    var mismatch = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertFalse(mismatch.mountSystem(expected: older.digest) { _ in XCTFail(); return true })
    XCTAssertNil(mismatch.snapshot)
    var fenced = TrfsVolume(media: d, scratch: scratch)!
    var extended = [TrfsDigest]()
    XCTAssertFalse(fenced.mountSystem(expected: root.digest) { extended.append($0); return false })
    XCTAssertNil(fenced.snapshot)
    XCTAssertFalse(fenced.mountSystem(expected: root.digest) { extended.append($0); return true })
    XCTAssertFalse(fenced.mount())
    XCTAssertFalse(fenced.formatBlank())
    var clean = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(clean.mountSystem(expected: root.digest) { extended.append($0); return true })
    XCTAssertEqual(extended, [root.digest, root.digest])
    XCTAssertEqual(clean.snapshot, root)
    XCTAssertNil(clean.create(1, name: [99], kind: .file))
  }

  func testBootSetRootIsExactlyOneDigestAndHasNoUnpinnedFallback() throws {
    let d = Disk()
    var writer = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(writer.formatBlank())
    _ = try XCTUnwrap(writer.create(1, name: b, kind: .file))
    let snapshot = try XCTUnwrap(writer.snapshot)
    var pin = Data(repeating: 0, count: 32)
    XCTAssertTrue(pin.withUnsafeMutableBytes { snapshot.digest.encode(into: $0) })
    var wrong = pin
    wrong[31] ^= 1
    for bad in [Data(), pin.dropLast(), pin + Data([0]), Data(repeating: 0, count: 32), wrong] {
      var boot = TrfsVolume(media: d, scratch: scratch)!
      XCTAssertFalse(bad.withUnsafeBytes {
        boot.mountSystem(bootSetRoot: $0) { _ in XCTFail("unverified measurement"); return true }
      })
      XCTAssertNil(boot.snapshot)
      XCTAssertFalse(boot.mount())
      XCTAssertFalse(pin.withUnsafeBytes {
        boot.mountSystem(bootSetRoot: $0) { _ in XCTFail("second measurement"); return true }
      })
    }
    var clean = TrfsVolume(media: d, scratch: scratch)!
    var events = [TrfsDigest]()
    XCTAssertTrue(pin.withUnsafeBytes {
      clean.mountSystem(bootSetRoot: $0) { events.append($0); return true }
    })
    XCTAssertEqual(events, [snapshot.digest])
    XCTAssertEqual(clean.snapshot, snapshot)
    XCTAssertNil(clean.create(1, name: a, kind: .file))
  }

  func testRestoringSameRootDoesNotRestoreWritableBinding() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: a, kind: .file))
    XCTAssertTrue(Data([3]).withUnsafeBytes { v.writePage(file, index: 0, bytes: $0) })
    let original = try XCTUnwrap(v.snapshot)
    let frames = Frames(file)
    try withUnsafeMutablePointer(to: &v) { ptr in
      var first = try XCTUnwrap(TrfsSnapshotStore(writer: ptr, frames: frames))
      XCTAssertTrue(ptr.pointee.branch(from: original))
      XCTAssertEqual(ptr.pointee.snapshot, original)
      XCTAssertFalse(first.mayFault(object: 99, write: false))
      XCTAssertFalse(first.load(object: 99, offset: 0, valid: 1, into: 0x4000))
      XCTAssertFalse(first.store(object: 99, offset: 0, valid: 1, from: 0x4000))
      var second = try XCTUnwrap(TrfsSnapshotStore(writer: ptr, frames: frames))
      d.refuseFlush = true
      XCTAssertFalse(ptr.pointee.branch(from: original))
      d.refuseFlush = false
      d.live = d.stable
      XCTAssertTrue(ptr.pointee.mount())
      XCTAssertEqual(ptr.pointee.snapshot, original)
      XCTAssertFalse(second.store(object: 99, offset: 0, valid: 1, from: 0x4000))
      let fresh = try XCTUnwrap(TrfsSnapshotStore(writer: ptr, frames: frames))
      XCTAssertTrue(fresh.load(object: 99, offset: 0, valid: 1, into: 0x4000))
      XCTAssertEqual(frames.page[0], 3)
    }
  }

  func testMountRejectsAHeadHighWaterMarkThatMovesBackward() throws {
    let emptyDigest = [UInt8](repeating: 0, count: 32)
    var cells = Array(repeating: zero, count: 16)
    cells[0] = fixtureAnchor(
      generation: 4, tail: 5, blocks: 16, headBlock: 0, headDigest: emptyDigest)
    cells[1] = fixtureAnchor(
      generation: 3, tail: 10, blocks: 16, headBlock: 0, headDigest: emptyDigest)
    var volume = TrfsVolume(media: Disk(cells), scratch: scratch)!
    XCTAssertFalse(volume.mount())
    XCTAssertNil(volume.snapshot)

    // The newest anchor may keep or advance the append-only high-water mark;
    // equality is how a branch republishes an old root without recycling.
    cells[0] = fixtureAnchor(
      generation: 4, tail: 10, blocks: 16, headBlock: 0, headDigest: emptyDigest)
    var recovered = TrfsVolume(media: Disk(cells), scratch: scratch)!
    XCTAssertTrue(recovered.mount())
  }

  func testMountRejectsRecordsThatUseObjectsBeforeTheirAllocationIndex() throws {
    let malformed = [
      metadataRecord(object: 99, tag: 2, subtype: 1),
      metadataRecord(object: 99, tag: 1, name: a),
      metadataRecord(object: 1, value: 99, tag: 1, name: a),
      metadataRecord(object: 99, tag: 4),
    ]
    for record in malformed {
      var cells = Array(repeating: zero, count: 8)
      cells[2] = record
      cells[1] = fixtureAnchor(
        generation: 3, tail: 3, blocks: 8, headBlock: 2,
        headDigest: TestSHA256.hash(Array(record)))
      var volume = TrfsVolume(media: Disk(cells), scratch: scratch)!
      XCTAssertFalse(volume.mount())
      XCTAssertNil(volume.snapshot)
    }

    // The object used by a data-page record must likewise be older than the
    // mapping; a valid data reference alone cannot make a future object real.
    var data = metadataRecord(object: 99, tag: 3)
    data.replaceSubrange(72..<80, with: [UInt8(2), 0, 0, 0, 0, 0, 0, 0])
    let dataHash = TestSHA256.hash(Array(Data(repeating: 7, count: 4096)))
    data.replaceSubrange(80..<112, with: dataHash)
    var cells = Array(repeating: zero, count: 8)
    cells[2] = Data(repeating: 7, count: 4096)
    cells[3] = data
    cells[1] = fixtureAnchor(
      generation: 3, tail: 4, blocks: 8, headBlock: 3,
      headDigest: TestSHA256.hash(Array(data)))
    var volume = TrfsVolume(media: Disk(cells), scratch: scratch)!
    XCTAssertFalse(volume.mount())
  }

  func testMountRejectsAnUnrepresentablePageMappingKey() throws {
    let inode = metadataRecord(object: 2, tag: 2, subtype: 1)
    let inodeDigest = TestSHA256.hash(Array(inode))
    let page = Data(repeating: 7, count: 4096)
    let pageDigest = TestSHA256.hash(Array(page))
    let boundary = UInt64.max / 4096

    func image(key: UInt64) -> [Data] {
      var mapping = metadataRecord(object: 2, key: key, tag: 3)
      putLE(2, into: &mapping, at: 32)
      mapping.replaceSubrange(40..<72, with: inodeDigest)
      putLE(3, into: &mapping, at: 72)
      mapping.replaceSubrange(80..<112, with: pageDigest)
      var cells = Array(repeating: zero, count: 8)
      cells[2] = inode
      cells[3] = page
      cells[4] = mapping
      cells[1] = fixtureAnchor(
        generation: 3, tail: 5, blocks: 8, headBlock: 4,
        headDigest: TestSHA256.hash(Array(mapping)))
      return cells
    }

    var malformed = TrfsVolume(media: Disk(image(key: boundary + 1)), scratch: scratch)!
    XCTAssertFalse(malformed.mount())
    var control = TrfsVolume(media: Disk(image(key: boundary)), scratch: scratch)!
    XCTAssertTrue(control.mount())
  }

  func testCorruptionDoesNotReturnOrOverwriteUserBytes() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    v.chainOnly = true  // a record chain alone: inode, name, blob, mapping, inode
    let id = try XCTUnwrap(v.create(1, name: b, kind: .file))
    XCTAssertTrue(Data([17]).withUnsafeBytes { v.writePage(id, index: 0, bytes: $0) })
    let root = v.snapshot!
    d.live[4][0] ^= 1  // blob after inode and directory entry
    out.initializeMemory(as: UInt8.self, repeating: 0xcb)
    XCTAssertNil(v.readPage(id, index: 0, in: root, into: out))
    XCTAssertTrue(out.allSatisfy { $0 == 0xcb })
    d.live[3][0] ^= 1
    XCTAssertEqual(v.lookup(1, name: b, in: root), .damaged)
    XCTAssertNil(v.create(1, name: b, kind: .file))
    XCTAssertEqual(v.snapshot, root)
  }

  func testFlushFailureFencesWriterAndReadErrorsDoNotAutoformat() throws {
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    d.refuseFlush = true
    XCTAssertNil(v.create(1, name: b, kind: .file))
    XCTAssertNil(v.snapshot)
    XCTAssertNil(v.create(1, name: a, kind: .file))
    d.refuseFlush = false
    d.live = d.stable
    d.unreadable = 0
    XCTAssertFalse(v.mount())
    XCTAssertFalse(v.formatBlank())
    d.unreadable = nil
    XCTAssertFalse(v.formatBlank())
    XCTAssertTrue(v.mount())
    XCTAssertEqual(v.lookup(1, name: b, in: v.snapshot!), .absent)
  }

  func testNoSpaceAndInvalidNamesCannotPublish() throws {
    let d = Disk(Array(repeating: zero, count: 5))
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    for name: [UInt8] in [[], [46], [46, 46], [47], [0], Array(repeating: 97, count: 256)] {
      XCTAssertNil(v.create(1, name: name, kind: .file))
    }
    let id = try XCTUnwrap(v.create(1, name: a, kind: .file))
    let before = v.snapshot
    XCTAssertNil(v.create(id, name: b, kind: .file))
    XCTAssertFalse(Data([33]).withUnsafeBytes { v.writePage(id, index: .max, bytes: $0) })
    XCTAssertFalse(Data([33]).withUnsafeBytes { v.writePage(id, index: 0, bytes: $0) })
    XCTAssertEqual(v.snapshot, before)

    // Growing a file publishes metadata only. Once the append-only sectors
    // are consumed, the resize itself reports capacity exhaustion rather
    // than a generic publication failure, and the last length stands.
    let tiny = Disk(Array(repeating: zero, count: 12))
    var small = TrfsVolume(media: tiny, scratch: scratch)!
    XCTAssertTrue(small.formatBlank())
    let smallFile = try XCTUnwrap(small.create(1, name: a, kind: .file))
    var size: UInt64 = 1
    var result = small.resize(smallFile, to: size, limit: 4096, isUnmapped: { _ in true })
    while result == .ok && size < 64 {
      size += 1
      result = small.resize(smallFile, to: size, limit: 4096, isUnmapped: { _ in true })
    }
    XCTAssertGreaterThan(size, 1)
    XCTAssertEqual(result, .noSpace)
    XCTAssertEqual(small.lastFailure, .spaceExhausted)
    XCTAssertEqual(small.length(smallFile, in: try XCTUnwrap(small.snapshot)), size - 1)
  }

  func testRecursiveDirectoryRemovalPublishesOneCompleteWhiteoutSet() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let empty = try XCTUnwrap(v.create(1, name: bytes("empty"), kind: .directory))
    XCTAssertTrue(v.unlinkDirectory(1, name: bytes("empty")))
    XCTAssertEqual(v.lookup(1, name: bytes("empty"), in: v.snapshot!), .absent)

    let dir = try XCTUnwrap(v.create(1, name: a, kind: .directory))
    let child = try XCTUnwrap(v.create(dir, name: b, kind: .directory))
    let file = try XCTUnwrap(v.create(child, name: bytes("file"), kind: .file))
    let link = try XCTUnwrap(v.createSymlink(dir, name: bytes("link"), target: bytes("b/file")))
    XCTAssertNotEqual(empty, dir)
    let before = try XCTUnwrap(v.snapshot)
    XCTAssertFalse(v.unlinkDirectory(1, name: a))
    XCTAssertEqual(v.snapshot, before)
    d.trace = true
    XCTAssertTrue(v.unlinkDirectory(1, name: a, recursive: true))
    let after = try XCTUnwrap(v.snapshot)
    XCTAssertNotEqual(before, after)
    XCTAssertEqual(v.lookup(1, name: a, in: after), .absent)
    XCTAssertEqual(v.lookup(child, name: bytes("file"), in: before), .file(file))
    XCTAssertEqual(v.lookup(dir, name: bytes("link"), in: before), .symlink(link))

    var sawBefore = false, sawAfter = false
    for cut in d.cuts {
      var recovered = TrfsVolume(media: Disk(cut), scratch: scratch)!
      XCTAssertTrue(recovered.mount())
      let root = try XCTUnwrap(recovered.snapshot)
      if root == before {
        sawBefore = true
        XCTAssertEqual(recovered.lookup(1, name: a, in: root), .directory(dir))
        XCTAssertEqual(recovered.lookup(child, name: bytes("file"), in: root), .file(file))
        XCTAssertEqual(recovered.lookup(dir, name: bytes("link"), in: root), .symlink(link))
      } else {
        XCTAssertEqual(root, after)
        sawAfter = true
        XCTAssertEqual(recovered.lookup(1, name: a, in: root), .absent)
      }
    }
    XCTAssertTrue(sawBefore && sawAfter)
    XCTAssertFalse(v.unlinkDirectory(1, name: a, recursive: true))
  }

  func testCloneSharesImmutablePagesWithoutDestinationBleedThroughOrLaterAliasing() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let source = try XCTUnwrap(v.create(1, name: bytes("source"), kind: .file))
    let destination = try XCTUnwrap(v.create(1, name: bytes("destination"), kind: .file))
    XCTAssertTrue(Data(repeating: 41, count: 4096).withUnsafeBytes {
      v.writePage(source, index: 0, bytes: $0)
    })
    XCTAssertTrue(Data([7, 8, 9]).withUnsafeBytes { v.writePage(source, index: 2, bytes: $0) })
    XCTAssertTrue(Data(repeating: 99, count: 4096).withUnsafeBytes {
      v.writePage(destination, index: 1, bytes: $0)
    })
    let before = try XCTUnwrap(v.snapshot)
    d.trace = true
    XCTAssertTrue(v.cloneFile(destination, from: source))
    d.trace = false
    let cloned = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.length(destination, in: cloned), 8195)
    for file in [source, destination] {
      XCTAssertEqual(v.readPage(file, index: 0, in: cloned, into: out), 4096)
      XCTAssertTrue(out.allSatisfy { $0 == 41 })
      XCTAssertEqual(v.readPage(file, index: 1, in: cloned, into: out), 4096)
      XCTAssertTrue(out.allSatisfy { $0 == 0 })
      XCTAssertEqual(v.readPage(file, index: 2, in: cloned, into: out), 3)
      XCTAssertEqual(Array(out[..<3]), [7, 8, 9])
      XCTAssertTrue(out[3...].allSatisfy { $0 == 0 })
    }
    // Copy-on-write publication means later writes to either file never edit
    // the shared immutable sectors seen by the other.
    XCTAssertTrue(Data(repeating: 42, count: 4096).withUnsafeBytes {
      v.writePage(source, index: 0, bytes: $0)
    })
    XCTAssertTrue(Data(repeating: 10, count: 4096).withUnsafeBytes {
      v.writePage(destination, index: 2, bytes: $0)
    })
    XCTAssertEqual(v.readPage(destination, index: 0, in: v.snapshot!, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 41 })
    XCTAssertEqual(v.readPage(source, index: 2, in: v.snapshot!, into: out), 3)
    XCTAssertEqual(Array(out[..<3]), [7, 8, 9])

    var sawBefore = false, sawClone = false
    for cut in d.cuts {
      var recovered = TrfsVolume(media: Disk(cut), scratch: scratch)!
      XCTAssertTrue(recovered.mount())
      let root = try XCTUnwrap(recovered.snapshot)
      if root == before {
        sawBefore = true
        XCTAssertEqual(recovered.readPage(destination, index: 1, in: root, into: out), 4096)
        XCTAssertTrue(out.allSatisfy { $0 == 99 })
      } else {
        XCTAssertEqual(root, cloned)
        sawClone = true
        XCTAssertEqual(recovered.readPage(destination, index: 1, in: root, into: out), 4096)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
      }
    }
    XCTAssertTrue(sawBefore && sawClone)
  }

  func testCloneObservesTruncateBarrierButKeepsNewerPostBarrierPages() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let source = try XCTUnwrap(v.create(1, name: bytes("source"), kind: .file))
    let destination = try XCTUnwrap(v.create(1, name: bytes("destination"), kind: .file))
    for index in UInt64(0)...2 {
      XCTAssertTrue(Data(repeating: UInt8(50 + index), count: 4096).withUnsafeBytes {
        v.writePage(source, index: index, bytes: $0)
      })
    }
    XCTAssertEqual(v.resize(source, to: 4096, limit: .max) { _ in true }, .ok)
    XCTAssertEqual(v.resize(source, to: 12288, limit: .max) { _ in false }, .ok)
    XCTAssertTrue(Data(repeating: 77, count: 4096).withUnsafeBytes {
      v.writePage(source, index: 2, bytes: $0)
    })
    XCTAssertTrue(v.cloneFile(destination, from: source))
    let root = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.readPage(destination, index: 0, in: root, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 50 })
    XCTAssertEqual(v.readPage(destination, index: 1, in: root, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 0 })
    XCTAssertEqual(v.readPage(destination, index: 2, in: root, into: out), 4096)
    XCTAssertTrue(out.allSatisfy { $0 == 77 })
  }

  /// A clone copies the boundary page by its page key, not through a byte
  /// count that would overflow at the end of the format's UInt64 byte space.
  func testClonePreservesTheLastRepresentablePage() throws {
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let d = Disk()
    var v = TrfsVolume(media: d, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let source = try XCTUnwrap(v.create(1, name: bytes("boundary-source"), kind: .file))
    let destination = try XCTUnwrap(v.create(1, name: bytes("boundary-destination"), kind: .file))
    let boundary = UInt64.max / 4096
    let finalBytes = Data((0..<4095).map { UInt8(truncatingIfNeeded: $0 &* 19 &+ 11) })
    XCTAssertTrue(finalBytes.withUnsafeBytes { v.writePage(source, index: boundary, bytes: $0) })
    XCTAssertEqual(v.length(source, in: v.snapshot!), UInt64.max)

    XCTAssertTrue(v.cloneFile(destination, from: source))
    let cloned = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.length(destination, in: cloned), UInt64.max)
    for file in [source, destination] {
      XCTAssertEqual(v.readPage(file, index: boundary, in: cloned, into: out), 4095)
      XCTAssertEqual(Array(out[..<4095]), Array(finalBytes))
      XCTAssertEqual(out[4095], 0)
    }
  }
}
