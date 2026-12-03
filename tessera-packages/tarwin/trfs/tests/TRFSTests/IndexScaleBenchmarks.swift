import Foundation
import XCTest

@testable import TRFS

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// What an indexed TRFS operation reads must follow the size of what it
/// answers, never the length of the volume's history. The proof counts
/// sector reads, which does not depend on the machine; times are printed.
final class IndexScaleBenchmarkTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  override func tearDown() {
    scratch.deallocate()
    out.deallocate()
  }
  private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Sector reads and time of each operation on the current head.
  private func measure(
    _ v: inout TrfsVolume<IndexDisk>, _ disk: IndexDisk, directory: UInt64, file: UInt64,
    round: Int
  ) -> [(String, Int, UInt64)] {
    var results = [(String, Int, UInt64)]()
    func run(_ name: String, _ body: (inout TrfsVolume<IndexDisk>) -> Bool) {
      let reads = disk.reads, start = Self.nanoseconds()
      XCTAssertTrue(body(&v), name)
      results.append((name, disk.reads - reads, Self.nanoseconds() - start))
    }
    let data = Data(repeating: UInt8(truncatingIfNeeded: round), count: 4096)
    run("look up") { $0.lookup(directory, name: self.bytes("file-7"), in: $0.snapshot!) == .file(file) }
    run("look up absent") { $0.lookup(directory, name: self.bytes("none"), in: $0.snapshot!) == .absent }
    run("length") { $0.length(file, in: $0.snapshot!) != nil }
    run("read page") { $0.readPage(file, index: 2, in: $0.snapshot!, into: self.out) == 4096 }
    run("enumerate") { v in
      var seen = 0
      return v.forEachEntry(of: directory, in: v.snapshot!) { _, _, _ in
        seen += 1
        return true
      } == true && seen > 0
    }
    run("write page") { v in data.withUnsafeBytes { v.writePage(file, index: 2, bytes: $0) } }
    run("rename") {
      $0.moveFile(directory, name: self.bytes("file-3"), to: directory, as: self.bytes("moved"))
        && $0.moveFile(directory, name: self.bytes("moved"), to: directory, as: self.bytes("file-3"))
    }
    run("resize") {
      $0.resize(file, to: 9 * 4096, limit: 1 << 30, isUnmapped: { _ in true }) == .ok
        && $0.resize(file, to: 8 * 4096, limit: 1 << 30, isUnmapped: { _ in true }) == .ok
    }
    return results
  }

  func testIndexedOperationsDoNotReadMoreAsHistoryGrows() throws {
    let disk = IndexDisk(blocks: 1 << 16)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let directory = try XCTUnwrap(v.create(1, name: bytes("d"), kind: .directory))
    var file: UInt64 = 0
    for i in 0..<40 {
      let id = try XCTUnwrap(v.create(directory, name: bytes("file-\(i)"), kind: .file))
      if i == 7 { file = id }
    }
    XCTAssertTrue(v.allocateZeroPages(file, first: 0, count: 8))
    XCTAssertEqual(v.resize(file, to: 8 * 4096, limit: 1 << 30, isUnmapped: { _ in true }), .ok)

    // The first round settles the state (the page written, the names moved
    // once); the rounds after it differ only in how much history precedes.
    _ = measure(&v, disk, directory: directory, file: file, round: 0)
    let early = measure(&v, disk, directory: directory, file: file, round: 1)
    let tail = disk.cells.keys.max() ?? 0
    for round in 2..<120 { _ = measure(&v, disk, directory: directory, file: file, round: round) }
    let late = measure(&v, disk, directory: directory, file: file, round: 120)
    XCTAssertGreaterThan((disk.cells.keys.max() ?? 0), tail * 8, "history must have grown")
    for (before, after) in zip(early, late) {
      print(
        "TRFS index, \(before.0): \(before.1) reads (\(before.2) ns), then "
          + "\(after.1) reads (\(after.2) ns) after 8x the history")
      XCTAssertLessThanOrEqual(after.1, before.1, "\(before.0) read more as history grew")
    }

    // The same questions asked of the chain alone do read the history: the
    // count above is a property of the index and not of this workload.
    let head = try XCTUnwrap(v.snapshot)
    var reads = disk.reads
    XCTAssertEqual(v.lookup(directory, name: bytes("file-7"), in: head), .file(file))
    let indexed = disk.reads - reads
    v.chainOnly = true
    reads = disk.reads
    XCTAssertEqual(v.lookup(directory, name: bytes("file-7"), in: head), .file(file))
    XCTAssertGreaterThan(disk.reads - reads, indexed * 20)
  }

  /// A directory sixteen times larger costs a lookup, a create and a removal
  /// at most a level or two more of the tree, not sixteen times the reads.
  func testIndexedNamespaceOperationsGrowWithTreeHeightNotDirectorySize() throws {
    let disk = IndexDisk(blocks: 1 << 17)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let directory = try XCTUnwrap(v.create(1, name: bytes("d"), kind: .directory))
    var count = 0
    func cost(_ v: inout TrfsVolume<IndexDisk>) -> [(String, Int, UInt64)] {
      var results = [(String, Int, UInt64)]()
      func run(_ name: String, _ body: (inout TrfsVolume<IndexDisk>) -> Bool) {
        let reads = disk.reads, start = Self.nanoseconds()
        XCTAssertTrue(body(&v), name)
        results.append((name, disk.reads - reads, Self.nanoseconds() - start))
      }
      run("look up") { $0.lookup(directory, name: self.bytes("name-11"), in: $0.snapshot!) != .absent }
      run("create") { $0.create(directory, name: self.bytes("probe"), kind: .file) != nil }
      run("rename") {
        $0.moveFile(directory, name: self.bytes("probe"), to: directory, as: self.bytes("probe2"))
      }
      run("delete") { $0.unlinkFile(directory, name: self.bytes("probe2")) }
      return results
    }
    func grow(_ v: inout TrfsVolume<IndexDisk>, to target: Int) {
      while count < target {
        XCTAssertNotNil(v.create(directory, name: bytes("name-\(count)"), kind: .file))
        count += 1
      }
    }
    grow(&v, to: 100)
    let small = cost(&v)
    grow(&v, to: 1600)
    let large = cost(&v)
    for (before, after) in zip(small, large) {
      print(
        "TRFS index, \(before.0): \(before.1) reads (\(before.2) ns) among 100 names, "
          + "\(after.1) reads (\(after.2) ns) among 1600")
      XCTAssertLessThanOrEqual(after.1, before.1 * 3, "\(before.0) grew with the directory")
    }
  }
}
