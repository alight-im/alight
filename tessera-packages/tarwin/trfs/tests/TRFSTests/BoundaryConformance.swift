import Foundation
import XCTest

@testable import TRFS

private let boundaryZero = Data(repeating: 0, count: 4096)

private final class BoundaryDisk: TrfsMedia {
  let blocks: UInt64
  var cells: [Data]
  init(_ cells: [Data]) {
    self.cells = cells
    blocks = UInt64(cells.count)
  }
  func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, dst.count == 4096 else { return false }
    cells[Int(block)].copyBytes(to: dst)
    return true
  }
  func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool { false }
  func flush() -> Bool { true }
  // Present for compatibility with the train's original media boundary; the
  // current in-TRFS digest path does not call it. Keeping the test fixture
  // valid under both makes this conformance test independent of that migration.
  func sha256(_ bytes: UnsafeRawBufferPointer) -> TrfsDigest {
    let digest = TestSHA256.hash(Array(bytes))
    return digest.withUnsafeBytes { TrfsDigest($0)! }
  }
}

private func boundaryPutLE(_ value: UInt64, into data: inout Data, at offset: Int) {
  for index in 0..<8 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func boundaryMetadataRecord(
  object: UInt64, key: UInt64 = 0, value: UInt64 = 0, tag: UInt8, subtype: UInt8 = 0,
  name: [UInt8] = []
) -> Data {
  var record = Data(repeating: 0, count: 4096)
  boundaryPutLE(0x0001_0000_4e46_5254, into: &record, at: 0)
  boundaryPutLE(object, into: &record, at: 8)
  boundaryPutLE(key, into: &record, at: 16)
  boundaryPutLE(value, into: &record, at: 24)
  record[112] = tag
  record[113] = subtype
  record[114] = UInt8(name.count)
  record.replaceSubrange(128..<(128 + name.count), with: name)
  return record
}

private func boundaryFixtureAnchor(
  generation: UInt64, tail: UInt64, blocks: UInt64, headBlock: UInt64, headDigest: [UInt8]
) -> Data {
  var anchor = Data(repeating: 0, count: 4096)
  boundaryPutLE(0x0001_0000_5346_5254, into: &anchor, at: 0)
  boundaryPutLE(generation, into: &anchor, at: 8)
  boundaryPutLE(tail, into: &anchor, at: 16)
  boundaryPutLE(blocks, into: &anchor, at: 24)
  boundaryPutLE(headBlock, into: &anchor, at: 32)
  anchor.replaceSubrange(40..<72, with: headDigest)
  let checksum = TestSHA256.hash(Array(anchor[..<4064]))
  anchor.replaceSubrange(4064..<4096, with: checksum)
  return anchor
}

final class BoundaryConformanceTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  deinit { scratch.deallocate() }

  func testMountRejectsMalformedAnchorGeometryAndReferences() throws {
    func rehash(_ anchor: Data) -> Data {
      var result = anchor
      let checksum = TestSHA256.hash(Array(result[..<4064]))
      result.replaceSubrange(4064..<4096, with: checksum)
      return result
    }
    func malformedAnchor(mutate: (inout Data) -> Void) -> Data {
      var anchor = boundaryFixtureAnchor(
        generation: 1, tail: 2, blocks: 8, headBlock: 0,
        headDigest: [UInt8](repeating: 0, count: 32))
      mutate(&anchor)
      return rehash(anchor)
    }

    // A checksum-valid malformed anchor is never a torn write that mount may
    // ignore. Geometry, version, parity, capacity and the head reference all
    // fail closed even when the other anchor is blank.
    let nonzeroDigest = [UInt8](repeating: 9, count: 32)
    var malformed: [Data] = []
    malformed.append(malformedAnchor { $0[0] ^= 1 })
    malformed.append(malformedAnchor { $0[6] = 0 })
    malformed.append(malformedAnchor { boundaryPutLE(0, into: &$0, at: 8) })
    malformed.append(malformedAnchor { boundaryPutLE(2, into: &$0, at: 8) })
    malformed.append(malformedAnchor { boundaryPutLE(1, into: &$0, at: 16) })
    malformed.append(malformedAnchor { boundaryPutLE(9, into: &$0, at: 16) })
    malformed.append(malformedAnchor { boundaryPutLE(7, into: &$0, at: 24) })
    malformed.append(malformedAnchor { $0[72] = 1 })
    malformed.append(malformedAnchor { $0[4063] = 1 })
    for headBlock: UInt64 in [1, 2, 8] {
      malformed.append(malformedAnchor {
        boundaryPutLE(headBlock, into: &$0, at: 32)
        $0.replaceSubrange(40..<72, with: nonzeroDigest)
      })
    }
    malformed.append(malformedAnchor {
      boundaryPutLE(0, into: &$0, at: 32)
      $0.replaceSubrange(40..<72, with: nonzeroDigest)
    })
    for anchor in malformed {
      var cells = Array(repeating: boundaryZero, count: 8)
      cells[1] = anchor
      var volume = TrfsVolume(media: BoundaryDisk(cells), scratch: scratch)!
      XCTAssertFalse(volume.mount())
      XCTAssertNil(volume.snapshot)
    }

    // A checksum-invalid other anchor is torn and ignored; the same bytes
    // with a valid checksum are malformed and fail the whole mount.
    var cells = Array(repeating: boundaryZero, count: 8)
    cells[1] = boundaryFixtureAnchor(
      generation: 1, tail: 2, blocks: 8, headBlock: 0,
      headDigest: [UInt8](repeating: 0, count: 32))
    var torn = boundaryFixtureAnchor(
      generation: 2, tail: 9, blocks: 8, headBlock: 0,
      headDigest: [UInt8](repeating: 0, count: 32))
    torn[100] = 1  // checksum-invalid until the explicit rehash below
    cells[0] = torn
    var recovered = TrfsVolume(media: BoundaryDisk(cells), scratch: scratch)!
    XCTAssertTrue(recovered.mount())
    torn = rehash(torn)
    cells[0] = torn
    var rejected = TrfsVolume(media: BoundaryDisk(cells), scratch: scratch)!
    XCTAssertFalse(rejected.mount())
  }

  func testMountRejectsForwardAndMalformedRecordReferences() throws {
    func install(record: Data, sector: Int) -> BoundaryDisk {
      var cells = Array(repeating: boundaryZero, count: 8)
      cells[sector] = record
      cells[1] = boundaryFixtureAnchor(
        generation: 1, tail: UInt64(sector + 1), blocks: 8, headBlock: UInt64(sector),
        headDigest: TestSHA256.hash(Array(record)))
      return BoundaryDisk(cells)
    }
    func inodeRecord(sector: UInt64, mutate: (inout Data) -> Void = { _ in }) -> Data {
      var record = boundaryMetadataRecord(object: sector, tag: 2, subtype: 1)
      mutate(&record)
      return record
    }
    let nonzeroDigest = [UInt8](repeating: 7, count: 32)

    // Metadata previous references are strictly backward. The same-sector
    // case also rules out a circular chain before any walk can rely on it.
    for referenced: UInt64 in [3, 4] {
      let record = inodeRecord(sector: 3) {
        boundaryPutLE(referenced, into: &$0, at: 32)
        $0.replaceSubrange(40..<72, with: nonzeroDigest)
      }
      var volume = TrfsVolume(media: install(record: record, sector: 3), scratch: scratch)!
      XCTAssertFalse(volume.mount())
    }

    // Data blob references obey the same backward rule. Use an otherwise
    // well-formed page mapping so only the reference shape can fail mount.
    for referenced: UInt64 in [3, 4, 8] {
      var record = boundaryMetadataRecord(object: 1, tag: 3)
      boundaryPutLE(referenced, into: &record, at: 72)
      record.replaceSubrange(80..<112, with: nonzeroDigest)
      var volume = TrfsVolume(media: install(record: record, sector: 3), scratch: scratch)!
      XCTAssertFalse(volume.mount())
    }

    // A checksum-authenticated record still fails on its own malformed
    // fields: version, object zero, reserved bytes and unsupported tags.
    var badVersion = inodeRecord(sector: 3)
    badVersion[6] = 2
    var objectZero = boundaryMetadataRecord(object: 0, tag: 2, subtype: 1)
    objectZero[115] = 0
    var reserved = inodeRecord(sector: 3)
    reserved[115] = 1
    let unknownTag = boundaryMetadataRecord(object: 1, tag: 99)
    for record in [badVersion, objectZero, reserved, unknownTag] {
      var volume = TrfsVolume(media: install(record: record, sector: 3), scratch: scratch)!
      XCTAssertFalse(volume.mount())
    }
  }

}
