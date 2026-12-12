import Foundation
import XCTest

@testable import TRFS

private final class DataDisk: TrfsMedia {
  let blocks: UInt64 = 96
  var cells = Array(repeating: Data(count: 4096), count: 96)
  var successfulWrites = 0
  var failAfterSuccessfulWrites: Int?
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks else { return false }
    cells[Int(block)].copyBytes(to: dst)
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks else { return false }
    if let limit = failAfterSuccessfulWrites, successfulWrites >= limit { return false }
    successfulWrites += 1
    cells[Int(block)] = Data(src)
    return true
  }
  func flush() -> Bool { true }
}

final class FileDataTests: XCTestCase {
  private let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  private let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  deinit {
    scratch.deallocate()
    merge.deallocate()
  }

  private func volume(_ disk: DataDisk) -> TrfsVolume<DataDisk> {
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    return v
  }

  func testUnalignedInteriorWriteMergesWithoutErasingPrefixOrSuffix() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [97], kind: .file))
    var initial = Data(repeating: 0x5a, count: 8192)
    XCTAssertTrue(initial.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 8192
    })
    let patch = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0) })
    XCTAssertTrue(patch.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 997, bytes: $0, mergePage: merge) == 3000
    })
    initial.replaceSubrange(997..<3997, with: patch)
    var output = Data(repeating: 0, count: 8192)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 8192
    })
    XCTAssertEqual(output, initial)
    XCTAssertEqual(v.length(file, in: v.snapshot!), 8192)
  }

  func testInteriorWriteInPartialFinalPageDoesNotExtendEndOfFile() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [104], kind: .file))
    let initial = Data(repeating: 7, count: 5000)
    XCTAssertTrue(initial.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 5000
    })
    XCTAssertEqual(v.length(file, in: v.snapshot!), 5000)

    let patch = Data(repeating: 9, count: 10)
    XCTAssertTrue(patch.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 4500, bytes: $0, mergePage: merge) == 10
    })
    XCTAssertEqual(v.length(file, in: v.snapshot!), 5000, "interior write must not round EOF up")

    var output = Data(repeating: 0, count: 5000)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 5000
    })
    XCTAssertTrue(output[..<4500].allSatisfy { $0 == 7 })
    XCTAssertTrue(output[4500..<4510].allSatisfy { $0 == 9 })
    XCTAssertTrue(output[4510...].allSatisfy { $0 == 7 })
  }

  func testWriteBeyondEndOfFileLeavesSparseZerosAndReadsShortAtEnd() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [98], kind: .file))
    let payload = Data([1, 2, 3, 4, 5])
    XCTAssertTrue(payload.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 5003, bytes: $0, mergePage: merge) == 5
    })
    XCTAssertEqual(v.length(file, in: v.snapshot!), 5008)
    var output = Data(repeating: 0xaa, count: 6000)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 5008
    })
    XCTAssertEqual(Data(output[5003..<5008]), payload)
    XCTAssertTrue(output[..<5003].allSatisfy { $0 == 0 })
    XCTAssertTrue(output[5008...].allSatisfy { $0 == 0xaa })
    var tail = Data(repeating: 0xaa, count: 16)
    XCTAssertTrue(tail.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 5007, into: $0, mergePage: merge, in: v.snapshot!) == 1
    })
    XCTAssertEqual(tail[0], 5)
    XCTAssertTrue(tail[1...].allSatisfy { $0 == 0xaa })
  }

  func testCorruptLaterPageFailsRatherThanReportingEndOfFile() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [99], kind: .file))
    let data = Data(repeating: 19, count: 5000)
    XCTAssertTrue(data.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 5000
    })
    let root = try XCTUnwrap(v.snapshot)
    // The second page's blob is the one sector that starts with file bytes
    // and ends in zero fill. Corrupt it after publication and reject the
    // range rather than converting damage to EOF or zeros.
    let later = try XCTUnwrap(disk.cells.firstIndex { $0[0] == 19 && $0[903] == 19 && $0[904] == 0 })
    disk.cells[later][0] ^= 1
    var output = Data(repeating: 0, count: 5000)
    XCTAssertFalse(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: root) != nil
    })
  }

  func testScatterGatherWriteAndReadConcatenateRangesAndStopAtEnd() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [103], kind: .file))
    let a = UnsafeMutableRawPointer.allocate(byteCount: 1000, alignment: 16)
    let b = UnsafeMutableRawPointer.allocate(byteCount: 1500, alignment: 16)
    defer {
      a.deallocate()
      b.deallocate()
    }
    Data(repeating: 1, count: 1000).withUnsafeBytes {
      UnsafeMutableRawBufferPointer(start: a, count: 1000).copyMemory(from: $0)
    }
    Data(repeating: 2, count: 1500).withUnsafeBytes {
      UnsafeMutableRawBufferPointer(start: b, count: 1500).copyMemory(from: $0)
    }
    let inputs = [
      UnsafeRawBufferPointer(start: a, count: 1000),
      UnsafeRawBufferPointer(start: b, count: 1500),
    ]
    inputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        TrfsFileData.write(
          volume: &v, file: file, offset: 997, buffers: list, mergePage: merge), 2500)
    }
    XCTAssertEqual(v.length(file, in: v.snapshot!), 3497)

    let x = UnsafeMutableRawPointer.allocate(byteCount: 2000, alignment: 16)
    let y = UnsafeMutableRawPointer.allocate(byteCount: 2000, alignment: 16)
    defer {
      x.deallocate()
      y.deallocate()
    }
    x.initializeMemory(as: UInt8.self, repeating: 0xaa, count: 2000)
    y.initializeMemory(as: UInt8.self, repeating: 0xaa, count: 2000)
    let outputs = [
      UnsafeMutableRawBufferPointer(start: x, count: 2000),
      UnsafeMutableRawBufferPointer(start: y, count: 2000),
    ]
    outputs.withUnsafeBufferPointer { list in
      XCTAssertEqual(
        TrfsFileData.read(
          volume: v, file: file, offset: 0, buffers: list, mergePage: merge, in: v.snapshot!),
        3497)
    }
    let xb = UnsafeBufferPointer(start: x.assumingMemoryBound(to: UInt8.self), count: 2000)
    let yb = UnsafeBufferPointer(start: y.assumingMemoryBound(to: UInt8.self), count: 2000)
    XCTAssertTrue(xb[..<997].allSatisfy { $0 == 0 })
    XCTAssertTrue(xb[997..<1997].allSatisfy { $0 == 1 })
    XCTAssertTrue(xb[1997...].allSatisfy { $0 == 2 })
    XCTAssertTrue(yb[..<1497].allSatisfy { $0 == 2 })
    XCTAssertTrue(yb[1497...].allSatisfy { $0 == 0xaa })
  }

  func testMaximumOffsetIsAtomicAppendAtCurrentEnd() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [100], kind: .file))
    let first = Data([1])
    XCTAssertTrue(first.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 1
    })
    let rest = Data([2, 3])
    XCTAssertTrue(rest.withUnsafeBytes {
      TrfsFileData.write(
        volume: &v, file: file, offset: .max, bytes: $0, mergePage: merge) == 2
    })
    XCTAssertEqual(v.length(file, in: v.snapshot!), 3)
    var output = Data(repeating: 0, count: 3)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 3
    })
    XCTAssertEqual(output, Data([1, 2, 3]))
  }

  func testRejectsAliasedMergePageAndOverflowingWrite() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [100], kind: .file))
    let input = UnsafeRawBufferPointer(merge)
    XCTAssertNil(TrfsFileData.write(
      volume: &v, file: file, offset: 0, bytes: input, mergePage: merge))
    let two = Data([1, 2])
    XCTAssertTrue(two.withUnsafeBytes {
      TrfsFileData.write(
        volume: &v, file: file, offset: UInt64.max - 1, bytes: $0, mergePage: merge) == nil
    })
  }

  func testZeroRangeAndPunchHolePreserveEdgesAndNeverMoveEndOfFile() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [101], kind: .file))
    var initial = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) })
    XCTAssertTrue(initial.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 8192
    })

    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 997, length: 5003,
      options: TrfsAllocateOptions.zeroRange, mergePage: merge))
    initial.replaceSubrange(997..<6000, with: repeatElement(0, count: 5003))
    XCTAssertEqual(v.length(file, in: v.snapshot!), 8192)

    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 7000, length: 900,
      options: TrfsAllocateOptions.punchHole, mergePage: merge))
    initial.replaceSubrange(7000..<7900, with: repeatElement(0, count: 900))
    XCTAssertEqual(v.length(file, in: v.snapshot!), 8192)

    var output = Data(repeating: 0xaa, count: 8192)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 8192
    })
    XCTAssertEqual(output, initial)

    // Ranges entirely beyond EOF are successful no-ops for both zeroing modes.
    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 16_384, length: 100,
      options: TrfsAllocateOptions.zeroRange, mergePage: merge))
    XCTAssertEqual(v.length(file, in: v.snapshot!), 8192)
    XCTAssertFalse(TrfsFileData.allocate(
      volume: &v, file: file, offset: 0, length: 1,
      options: TrfsAllocateOptions.punchHole | TrfsAllocateOptions.zeroRange,
      mergePage: merge))
    XCTAssertFalse(TrfsFileData.allocate(
      volume: &v, file: file, offset: 0, length: 0, options: 0, mergePage: merge))
  }

  /// `allocated` is exact sparse backing evidence: whole sectors behind live
  /// mappings, never the logical length merely rounded up. The indexed and
  /// chain forms of one history agree across overwrite, truncation,
  /// preallocation beyond EOF and clone sharing.
  func testAllocatedBytesCountOnlyLiveSparseBackingInIndexAndChain() throws {
    for chain in [false, true] {
      let disk = DataDisk()
      var v = volume(disk)
      v.chainOnly = chain
      let file = try XCTUnwrap(v.create(1, name: [112], kind: .file))
      XCTAssertEqual(v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 0)

      XCTAssertTrue(Data(repeating: 1, count: 100).withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 100
      })
      XCTAssertEqual(v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 4096)
      XCTAssertTrue(Data(repeating: 3, count: 20).withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 8192, bytes: $0, mergePage: merge) == 20
      })
      XCTAssertEqual(v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 8192)
      XCTAssertTrue(Data(repeating: 2, count: 4096).withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 4096
      })
      XCTAssertEqual(
        v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 8192,
        "overwriting a page replaces rather than adds live backing")

      switch v.resize(file, to: 5000, limit: 5000, isUnmapped: { _ in true }) {
      case .ok: break
      default: return XCTFail("truncate failed")
      }
      XCTAssertEqual(v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 4096)
      switch v.resize(file, to: 8192, limit: 8192, isUnmapped: { _ in true }) {
      case .ok: break
      default: return XCTFail("regrow failed")
      }
      XCTAssertEqual(
        v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 4096,
        "a truncate barrier does not regain the mapping it removed")

      XCTAssertTrue(TrfsFileData.allocate(
        volume: &v, file: file, offset: 4096, length: 8192, options: 0, mergePage: merge))
      XCTAssertEqual(
        v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 12_288,
        "preallocated holes have canonical zero backing even beyond EOF")
      XCTAssertEqual(v.length(file, in: try XCTUnwrap(v.snapshot)), 8192)

      let destination = try XCTUnwrap(v.create(1, name: [113], kind: .file))
      XCTAssertTrue(v.cloneFile(destination, from: file))
      XCTAssertEqual(
        v.allocatedBytes(of: destination, in: try XCTUnwrap(v.snapshot)), 12_288,
        "a clone names the same live page backing")
      XCTAssertNotNil(v.reserveExtent(destination, sectors: 2))
      XCTAssertEqual(
        v.allocatedBytes(of: destination, in: try XCTUnwrap(v.snapshot)), 20_480,
        "a reserved extent belongs to its file even though its bytes are outside snapshots")
      XCTAssertEqual(
        v.allocatedBytes(of: file, in: try XCTUnwrap(v.snapshot)), 12_288,
        "the reservation is not shared back to the clone source")
      XCTAssertEqual(v.allocatedBytes(of: 1, in: try XCTUnwrap(v.snapshot)), nil)
    }
  }

  func testPreallocatePublishesZeroPagesWithoutMovingEndOfFile() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [102], kind: .file))
    let payload = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 * 13 + 7) })
    XCTAssertTrue(payload.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 5000
    })
    let before = try XCTUnwrap(v.snapshot)

    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 8192, length: 8192, options: 0, mergePage: merge))
    let allocated = try XCTUnwrap(v.snapshot)
    XCTAssertNotEqual(allocated, before)
    XCTAssertEqual(v.length(file, in: allocated), 5000)

    // Covering existing pages must not rewrite their data; covering holes
    // must not expose or alter bytes before EOF either.
    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 0, length: 20_480, options: 0, mergePage: merge))
    XCTAssertEqual(v.length(file, in: v.snapshot!), 5000)

    switch v.resize(file, to: 20_480, limit: 20_480, isUnmapped: { _ in true }) {
    case .ok: break
    default: XCTFail("resize after preallocation failed")
    }
    var output = Data(repeating: 0xaa, count: 20_480)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 20_480
    })
    XCTAssertEqual(Data(output[..<5000]), payload)
    XCTAssertTrue(output[5000...].allSatisfy { $0 == 0 })
    XCTAssertFalse(TrfsFileData.allocate(
      volume: &v, file: file, offset: UInt64.max - 1, length: 2, options: 0,
      mergePage: merge))
  }

  func testPreallocationCutBeforeAnchorPublishesNoPartialState() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [103], kind: .file))
    let before = try XCTUnwrap(v.snapshot)
    disk.successfulWrites = 0
    disk.failAfterSuccessfulWrites = 1

    XCTAssertFalse(TrfsFileData.allocate(
      volume: &v, file: file, offset: 8192, length: 8192, options: 0, mergePage: merge))
    XCTAssertEqual(v.snapshot, before)

    disk.failAfterSuccessfulWrites = nil
    let remountScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { remountScratch.deallocate() }
    var remounted = TrfsVolume(media: disk, scratch: remountScratch)!
    XCTAssertTrue(remounted.mount())
    XCTAssertEqual(remounted.snapshot, before)
    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: file, offset: 8192, length: 8192, options: 0, mergePage: merge))
    XCTAssertNotEqual(v.snapshot, before)
  }

  /// A multi-page zeroing request is one publication, not one publication per
  /// page; a preallocation over holes separated by existing backing is one
  /// publication, not one per contiguous run. Generation equality is the
  /// volume's own transaction evidence here.
  func testAllocateOperationsAreOnePublicationEach() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let zeroed = try XCTUnwrap(v.create(1, name: [105], kind: .file))
    let payload = Data(repeating: 0x5c, count: 8192)
    XCTAssertTrue(payload.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: zeroed, offset: 0, bytes: $0, mergePage: merge) == 8192
    })
    let beforeZero = try XCTUnwrap(v.state?.generation)
    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: zeroed, offset: 997, length: 5003,
      options: TrfsAllocateOptions.zeroRange, mergePage: merge))
    XCTAssertEqual(v.state?.generation, beforeZero + 1)

    let allocated = try XCTUnwrap(v.create(1, name: [106], kind: .file))
    let first = Data(repeating: 1, count: 4096)
    let third = Data(repeating: 3, count: 4096)
    XCTAssertTrue(first.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: allocated, offset: 0, bytes: $0, mergePage: merge) == 4096
    })
    XCTAssertTrue(third.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: allocated, offset: 8192, bytes: $0, mergePage: merge) == 4096
    })
    let beforeAllocate = try XCTUnwrap(v.state?.generation)
    XCTAssertTrue(TrfsFileData.allocate(
      volume: &v, file: allocated, offset: 4096, length: 12288, options: 0, mergePage: merge))
    XCTAssertEqual(v.state?.generation, beforeAllocate + 1)

    switch v.resize(allocated, to: 16_384, limit: 16_384, isUnmapped: { _ in true }) {
    case .ok: break
    default: return XCTFail("resize after preallocation failed")
    }
    var output = Data(repeating: 0xaa, count: 16_384)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: allocated, offset: 0, into: $0, mergePage: merge, in: v.snapshot!) == 16_384
    })
    XCTAssertTrue(output[0..<4096].allSatisfy { $0 == 1 })
    XCTAssertTrue(output[4096..<8192].allSatisfy { $0 == 0 })
    XCTAssertTrue(output[8192..<12288].allSatisfy { $0 == 3 })
    XCTAssertTrue(output[12288...].allSatisfy { $0 == 0 })
  }

  /// Only the first 4,095 byte positions of the last page of the UInt64 byte
  /// space can belong to a file: writing through offset 4,094 makes its length
  /// UInt64.max, while a full 4,096-byte frame would need the unrepresentable
  /// length 2^64. A sparse write may end exactly at UInt64.max and no write
  /// may cross it.
  func testWriteAtTheEndOfTheRepresentableByteSpace() throws {
    let disk = DataDisk()
    var v = volume(disk)
    let file = try XCTUnwrap(v.create(1, name: [108], kind: .file))
    let boundary = UInt64.max / 4096
    let finalPage = boundary * 4096
    let finalBytes = Data((0..<4095).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
    XCTAssertTrue(finalBytes.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: finalPage, bytes: $0, mergePage: merge)
        == 4095
    })
    let published = try XCTUnwrap(v.snapshot)
    XCTAssertEqual(v.length(file, in: published), UInt64.max)
    XCTAssertEqual(
      v.allocatedBytes(of: file, in: published), 4096,
      "the maximum-size sparse file still has only its one live partial-page backing")

    var output = Data(repeating: 0xaa, count: 4095)
    XCTAssertTrue(output.withUnsafeMutableBytes {
      TrfsFileData.read(
        volume: v, file: file, offset: finalPage, into: $0, mergePage: merge, in: published)
        == 4095
    })
    XCTAssertEqual(output, finalBytes)

    let fullFrame = Data(repeating: 0xee, count: 4096)
    XCTAssertTrue(fullFrame.withUnsafeBytes {
      TrfsFileData.write(volume: &v, file: file, offset: finalPage, bytes: $0, mergePage: merge)
        == nil
    })
    XCTAssertEqual(v.snapshot, published)
    XCTAssertEqual(v.length(file, in: published), UInt64.max)
  }

  /// Inject a failed sector write at every point of a two-page zeroing
  /// transaction. Recovery may expose the old or the complete new state (the
  /// latter when the anchor reached media but its answer was lost), never a
  /// state with only some pages zeroed.
  func testZeroRangeFailureNeverPublishesAPrefix() throws {
    let initial = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) })
    var zeroed = initial
    zeroed.replaceSubrange(997..<6000, with: repeatElement(0, count: 5003))
    var sawFailure = false

    for cut in 0..<80 {
      let disk = DataDisk()
      var v = volume(disk)
      let file = try XCTUnwrap(v.create(1, name: [107], kind: .file))
      XCTAssertTrue(initial.withUnsafeBytes {
        TrfsFileData.write(volume: &v, file: file, offset: 0, bytes: $0, mergePage: merge) == 8192
      })
      disk.successfulWrites = 0
      disk.failAfterSuccessfulWrites = cut
      let succeeded = TrfsFileData.allocate(
        volume: &v, file: file, offset: 997, length: 5003,
        options: TrfsAllocateOptions.zeroRange, mergePage: merge)
      sawFailure = sawFailure || !succeeded

      let remountScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
      defer { remountScratch.deallocate() }
      var remounted = TrfsVolume(media: disk, scratch: remountScratch)!
      XCTAssertTrue(remounted.mount())
      var output = Data(repeating: 0xaa, count: 8192)
      XCTAssertTrue(output.withUnsafeMutableBytes {
        TrfsFileData.read(
          volume: remounted, file: file, offset: 0, into: $0, mergePage: merge,
          in: remounted.snapshot!) == 8192
      })
      XCTAssertTrue(
        output == initial || output == zeroed,
        "cut \(cut) exposed a state that was neither before nor after the whole range")
    }
    XCTAssertTrue(sawFailure, "the write-failure ordinals never covered the transaction")
  }
}
