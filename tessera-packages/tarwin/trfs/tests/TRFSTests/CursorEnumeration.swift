import Foundation
import XCTest

@testable import TRFS

/// A directory listing read in several calls (Node.list, LibTessera section
/// 13.1): every entry exactly once across the calls, and each call reads
/// what it returns, not the entries before its cursor.
final class CursorEnumerationTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  deinit { scratch.deallocate() }
  private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

  /// The names a walk from `cursor` reports, stopping after `limit`, and
  /// the cursor that continues it (nil when the directory ended).
  private func page(
    _ v: borrowing TrfsVolume<IndexDisk>, _ directory: UInt64, from cursor: UInt64, limit: Int
  ) throws -> ([String], UInt64?) {
    let head = try XCTUnwrap(v.snapshot)
    var names: [String] = []
    var next: UInt64 = 0
    let ended = try XCTUnwrap(
      v.forEachEntry(of: directory, in: head, from: cursor) { _, _, name, resume in
        names.append(String(decoding: name, as: UTF8.self))
        next = resume
        return names.count < limit
      })
    return (names, ended || next == 0 ? nil : next)
  }

  private func populate(_ v: inout TrfsVolume<IndexDisk>, _ count: Int) throws -> UInt64 {
    XCTAssertTrue(v.formatBlank())
    let directory = try XCTUnwrap(v.create(1, name: bytes("d"), kind: .directory))
    for i in 0..<count {
      XCTAssertNotNil(v.create(directory, name: bytes("entry-\(i)"), kind: i % 3 == 0 ? .directory : .file))
    }
    // A sibling directory's entries must never appear in the listing.
    let other = try XCTUnwrap(v.create(1, name: bytes("other"), kind: .directory))
    XCTAssertNotNil(v.create(other, name: bytes("stranger"), kind: .file))
    return directory
  }

  private func listsEveryEntryOnce(chainOnly: Bool) throws {
    let disk = IndexDisk(blocks: 1 << 16)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    let directory = try populate(&v, 57)
    v.chainOnly = chainOnly
    var seen: [String] = []
    var cursor: UInt64? = 0
    var calls = 0
    while let from = cursor {
      let (names, next) = try page(v, directory, from: from, limit: 10)
      seen += names
      cursor = next
      calls += 1
      XCTAssertLessThan(calls, 20, "the cursor does not advance")
    }
    XCTAssertEqual(seen.count, 57)
    XCTAssertEqual(Set(seen), Set((0..<57).map { "entry-\($0)" }))
    // In one call, the cursor walk and the whole-directory walk agree.
    var whole: [String] = []
    let head = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(
      v.forEachEntry(of: directory, in: head) { _, _, name in
        whole.append(String(decoding: name, as: UTF8.self))
        return true
      }, true)
    XCTAssertEqual(seen, whole)
  }

  func testPagedListingOfAnIndexedSnapshotReportsEveryEntryOnce() throws {
    try listsEveryEntryOnce(chainOnly: false)
  }

  func testPagedListingFromTheRecordChainReportsEveryEntryOnce() throws {
    try listsEveryEntryOnce(chainOnly: true)
  }

  func testAnEmptyDirectoryAndANonDirectoryAnswerWithoutEntries() throws {
    let disk = IndexDisk(blocks: 1 << 12)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let empty = try XCTUnwrap(v.create(1, name: bytes("empty"), kind: .directory))
    let file = try XCTUnwrap(v.create(1, name: bytes("file"), kind: .file))
    let (names, next) = try page(v, empty, from: 0, limit: 4)
    XCTAssertEqual(names, [])
    XCTAssertNil(next)
    let head = try XCTUnwrap(v.snapshot)
    XCTAssertNil(v.forEachEntry(of: file, in: head, from: 0) { _, _, _, _ in true })
  }

  func testAResumedPageOfAnIndexedDirectoryReadsNoMoreThanTheFirstPage() throws {
    let disk = IndexDisk(blocks: 1 << 16)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    let directory = try populate(&v, 600)
    var reads = disk.reads
    let (first, next) = try page(v, directory, from: 0, limit: 8)
    let firstReads = disk.reads - reads
    XCTAssertEqual(first.count, 8)
    // Walk far into the directory, then time one more page from there.
    var cursor = try XCTUnwrap(next)
    for _ in 0..<60 { cursor = try XCTUnwrap(try page(v, directory, from: cursor, limit: 8).1) }
    reads = disk.reads
    let (late, _) = try page(v, directory, from: cursor, limit: 8)
    let lateReads = disk.reads - reads
    XCTAssertEqual(late.count, 8)
    print("TRFS paged listing: first page \(firstReads) reads, page 62 \(lateReads) reads")
    XCTAssertLessThanOrEqual(lateReads, firstReads + 2, "a resumed page reread the entries before it")
  }

  func testNamespaceListingRequiresEnumerateAndADirectory() throws {
    let disk = IndexDisk(blocks: 1 << 16)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    let directory = try populate(&v, 5)
    let namespace = TrfsNamespace(volume: 0x77, mount: 3)!
    let root = try namespace.root(in: v, rights: TrfsRights.namespaceMask).get()
    let walkBytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: TrfsWalkStorage.byteCount, alignment: 8)
    defer { walkBytes.deallocate() }
    let walk = TrfsWalkStorage(bytes: walkBytes)!
    let listable = try namespace.lookup(
      in: v, base: root, path: bytes("d"), storage: walk, rights: .max
    ).get()
    XCTAssertEqual(listable.object, directory)
    var count = 0
    XCTAssertEqual(
      namespace.forEachEntry(in: v, directory: listable, from: 0) { _, _, _, _ in
        count += 1
        return true
      }, .success(true))
    XCTAssertEqual(count, 5)
    let blind = try namespace.lookup(
      in: v, base: root, path: bytes("d"), storage: walk,
      rights: TrfsRights.namespaceMask & ~TrfsRights.enumerate
    ).get()
    XCTAssertEqual(
      namespace.forEachEntry(in: v, directory: blind, from: 0) { _, _, _, _ in true },
      .failure(.accessDenied))
    let file = try namespace.lookup(
      in: v, base: root, path: bytes("d/entry-1"), storage: walk, rights: .max
    ).get()
    XCTAssertEqual(
      namespace.forEachEntry(in: v, directory: file, from: 0) { _, _, _, _ in true },
      .failure(.notDirectory))
  }

  func testADirectoryKnowsTheDirectoryThatHoldsIt() throws {
    let disk = IndexDisk(blocks: 1 << 12)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let a = try XCTUnwrap(v.create(1, name: bytes("a"), kind: .directory))
    let b = try XCTUnwrap(v.create(a, name: bytes("b"), kind: .directory))
    let c = try XCTUnwrap(v.create(1, name: bytes("c"), kind: .directory))
    let file = try XCTUnwrap(v.create(b, name: bytes("f"), kind: .file))
    var head = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.parent(ofDirectory: b, in: head), a)
    XCTAssertEqual(v.parent(ofDirectory: a, in: head), 1)
    XCTAssertNil(v.parent(ofDirectory: 1, in: head))
    XCTAssertNil(v.parent(ofDirectory: file, in: head))
    // A rename moves the answer with the directory.
    XCTAssertTrue(v.moveDirectory(a, name: bytes("b"), to: c, as: bytes("b")))
    head = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.parent(ofDirectory: b, in: head), c)
  }
}
