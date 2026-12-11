import Foundation
import XCTest

@testable import TRFS

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class RangeDisk: TrfsMedia {
  let blocks: UInt64
  var cells: [Data]
  var writes = 0
  var flushes = 0
  var failAfterWrites: Int?
  init(blocks: Int) {
    self.blocks = UInt64(blocks)
    cells = Array(repeating: Data(count: 4096), count: blocks)
  }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks else { return false }
    cells[Int(block)].copyBytes(to: dst)
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks else { return false }
    if let limit = failAfterWrites, writes >= limit { return false }
    writes += 1
    cells[Int(block)] = Data(src)
    return true
  }
  func flush() -> Bool {
    flushes += 1
    return true
  }
}

final class RangeWriteTests: XCTestCase {
  private let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  private let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  deinit {
    scratch.deallocate()
    merge.deallocate()
  }

  private func contents(_ v: borrowing TrfsVolume<RangeDisk>, _ file: UInt64) -> Data? {
    guard let root = v.snapshot, let size = v.length(file, in: root) else { return nil }
    var all = Data()
    var index = UInt64(0)
    while UInt64(all.count) < size {
      guard let valid = v.readPage(file, index: index, in: root, into: merge) else { return nil }
      all.append(Data(UnsafeRawBufferPointer(merge)).prefix(valid))
      index += 1
    }
    return all
  }

  private func pattern(_ count: Int, _ seed: UInt8) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
  }

  /// The model of a write: the old bytes, zero-filled to the write's start,
  /// with the new bytes laid over them.
  private func overlay(_ old: Data, _ new: Data, at offset: Int) -> Data {
    var result = old
    if result.count < offset + new.count {
      result.append(Data(count: offset + new.count - result.count))
    }
    result.replaceSubrange(offset..<(offset + new.count), with: new)
    return result
  }

  func testAPowerCutAnywhereInARangeWriteLeavesTheOldFileOrTheWholeWrite() throws {
    let old = pattern(9000, 3)
    let new = pattern(15_000, 77)
    let offset = 5000
    let expected = overlay(old, new, at: offset)
    var cut = 0
    var sawOld = false
    var sawNew = false
    while !sawNew {
      let disk = RangeDisk(blocks: 96)
      var v = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(v.formatBlank())
      let file = try XCTUnwrap(v.create(1, name: [97], kind: .file))
      XCTAssertEqual(
        old.withUnsafeBytes {
          TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge)
        }, old.count)
      disk.failAfterWrites = disk.writes + cut
      let written = new.withUnsafeBytes {
        TrfsFileData.write(
          volume: &v, file: file, offset: UInt64(offset), bytes: $0, mergePage: merge)
      }
      disk.failAfterWrites = nil
      var again = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(again.mount())
      let after = try XCTUnwrap(contents(again, file))
      if written == nil {
        XCTAssertEqual(after, old, "a cut after \(cut) sector writes published part of the range")
        sawOld = true
      } else {
        XCTAssertEqual(written, new.count)
        XCTAssertEqual(after, expected)
        sawNew = true
      }
      cut += 1
      XCTAssertLessThan(cut, 200)
    }
    XCTAssertTrue(sawOld)
  }

  func testAFailingFillPublishesNoPrefixAndTheVolumeRemainsWritable() throws {
    let disk = RangeDisk(blocks: 160)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: [97], kind: .file))
    let old = pattern(9000, 3)
    XCTAssertEqual(
      old.withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge)
      }, old.count)

    let replacement = pattern(8192, 91)
    let failed = replacement.withUnsafeBytes { bytes in
      v.writeRange(file, start: 0, count: bytes.count, mergePage: merge) { done, page in
        guard done < 4096 else { return false }
        unsafe page.copyMemory(
          from: UnsafeRawBufferPointer(rebasing: bytes[done..<(done + page.count)]))
        return true
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(contents(v, file), old, "input failure after a page publishes no prefix")

    let whole = pattern(5000, 17)
    XCTAssertEqual(
      whole.withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 1000, bytes: $0, mergePage: merge)
      }, whole.count)
    XCTAssertEqual(contents(v, file), overlay(old, whole, at: 1000))
  }

  func testAScatterGatherWriteIsOneRangeAcrossPageAndBufferEdges() throws {
    let disk = RangeDisk(blocks: 160)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: [97], kind: .file))
    let old = pattern(6000, 9)
    XCTAssertEqual(
      old.withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge)
      }, old.count)
    let parts = [1, 4095, 0, 4096, 7, 9000, 3].enumerated().map { pattern($1, UInt8($0 + 20)) }
    let joined = parts.reduce(Data(), +)
    let flushes = disk.flushes
    let storage = parts.map { part -> UnsafeMutableRawBufferPointer in
      let p = UnsafeMutableRawBufferPointer.allocate(byteCount: max(part.count, 1), alignment: 1)
      part.copyBytes(to: p)
      return p
    }
    defer { storage.forEach { $0.deallocate() } }
    let list = zip(storage, parts).map { UnsafeRawBufferPointer(rebasing: $0[..<$1.count]) }
    let written = list.withUnsafeBufferPointer {
      TrfsFileData.write(volume: &v, file: file, offset: 3000, buffers: $0, mergePage: merge)
    }
    XCTAssertEqual(written, joined.count)
    XCTAssertEqual(contents(v, file), overlay(old, joined, at: 3000))
    // The same flushes as a write of one page: the range is one transaction.
    let one = pattern(10, 1)
    let before = disk.flushes
    XCTAssertEqual(
      one.withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge)
      }, 10)
    XCTAssertEqual(before - flushes, disk.flushes - before)
  }
}

final class RangeWriteScaleBenchmarkTests: XCTestCase {
  private func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Flushes and time of one write of `pages` pages into a new file.
  private func cost(pages: Int) throws -> (flushes: Int, nanoseconds: UInt64) {
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      scratch.deallocate()
      merge.deallocate()
    }
    let disk = RangeDisk(blocks: pages * 3 + 256)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let file = try XCTUnwrap(v.create(1, name: [97], kind: .file))
    let bytes = Data(repeating: 0x6b, count: pages * 4096)
    let flushes = disk.flushes
    let start = nanoseconds()
    let written = bytes.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge)
    }
    let elapsed = nanoseconds() - start
    XCTAssertEqual(written, bytes.count)
    return (disk.flushes - flushes, elapsed)
  }

  func testARangeWriteFlushesOnceHoweverManyPagesItHolds() throws {
    let small = try cost(pages: 16)
    let large = try cost(pages: 1024)
    let smallPerPage = Double(small.nanoseconds) / 16
    let largePerPage = Double(large.nanoseconds) / 1024
    print(
      "TRFS range write: \(small.flushes) flushes and \(smallPerPage) ns per page for 16 pages, "
        + "\(large.flushes) flushes and \(largePerPage) ns per page for 1,024")
    XCTAssertEqual(small.flushes, large.flushes)
    // 64 times the pages; the per-page cost may add index levels, not pages.
    XCTAssertLessThanOrEqual(largePerPage, smallPerPage * 4)
  }
}
