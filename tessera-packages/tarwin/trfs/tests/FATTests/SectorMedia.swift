import TarwinReadOnlyFS
import XCTest

private final class ProbeSectorMedia: SectorMedia {
  let sectorBytes: Int
  let sectorCount: UInt64
  var sectors: [[UInt8]]
  var reads = 0, flushes = 0
  var writes: [(sector: UInt64, bytes: Int)] = []
  var failWriteCall: Int?
  var shortReads = false
  var flushResult = true

  init(sectorBytes: Int = 512, sectorCount: UInt64 = 8) {
    self.sectorBytes = sectorBytes
    self.sectorCount = sectorCount
    sectors = [[UInt8]](repeating: [UInt8](repeating: 0, count: sectorBytes), count: Int(min(sectorCount, 16)))
  }

  func readSector(_ sector: UInt64) -> [UInt8]? {
    guard sector < UInt64(sectors.count) else { return nil }
    reads += 1
    let bytes = sectors[Int(sector)]
    return shortReads ? Array(bytes.dropLast()) : bytes
  }

  func writeSector(_ sector: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
    guard sector < UInt64(sectors.count), bytes.count == sectorBytes else { return false }
    writes.append((sector, bytes.count))
    if writes.count == failWriteCall { return false }
    sectors[Int(sector)] = Array(bytes)
    return true
  }

  func flush() -> Bool {
    flushes += 1
    return flushResult
  }
}

private final class ProbeBytes: MutableVolumeMedia {
  var bytes: [UInt8]
  var flushes = 0
  var byteCount: UInt64 { UInt64(bytes.count) }

  init(_ count: Int) { bytes = [UInt8](repeating: 0, count: count) }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return Array(bytes[Int(at)..<(Int(at) + count)])
  }

  func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at <= byteCount, UInt64(bytes.count) <= byteCount - at else { return false }
    self.bytes.replaceSubrange(Int(at)..<(Int(at) + bytes.count), with: bytes)
    return true
  }

  func flush() -> Bool {
    flushes += 1
    return true
  }
}

final class SectorMediaTests: XCTestCase {
  func testAWindowConfinesReadsWritesAndFlushToItsRange() {
    let base = ProbeBytes(1024)
    var window = VolumeMediaWindow(medium: base, offset: 100, byteCount: 200)!
    XCTAssertNil(window.read(at: 199, count: 2))
    XCTAssertFalse(window.write(at: 199, bytes: [1, 2]))
    XCTAssertNil(window.read(at: 200, count: 1))

    let ten: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
    XCTAssertTrue(window.write(at: 190, bytes: ten))
    XCTAssertEqual(window.read(at: 190, count: 10), ten)
    XCTAssertEqual(Array(base.bytes[..<100]), [UInt8](repeating: 0, count: 100))
    XCTAssertEqual(Array(base.bytes[290..<300]), ten)
    XCTAssertTrue(window.flush())
    XCTAssertEqual(base.flushes, 1)

    XCTAssertNil(VolumeMediaWindow(medium: base, offset: 100, byteCount: 925))
    XCTAssertNil(VolumeMediaWindow(medium: base, offset: 1024, byteCount: 1))
    XCTAssertNil(VolumeMediaWindow(medium: base, offset: 100, byteCount: 0))
  }

  func testSectorMediaReadsExactBytesAcrossPartialSectors() {
    let probe = ProbeSectorMedia()
    for sector in probe.sectors.indices {
      probe.sectors[sector] = (0..<probe.sectorBytes).map {
        UInt8(truncatingIfNeeded: sector * 17 + $0)
      }
    }
    let media = SectorVolumeMedia(medium: probe)!
    let expected = (509..<1035).map { at -> UInt8 in
      UInt8(truncatingIfNeeded: at / 512 * 17 + at % 512)
    }
    XCTAssertEqual(media.read(at: 509, count: expected.count), expected)
    XCTAssertEqual(probe.reads, 3)
    XCTAssertEqual(media.read(at: media.byteCount, count: 0), [])
    XCTAssertNil(media.read(at: media.byteCount - 1, count: 2))
  }

  func testSectorMediaMergesOnlyThePartialEdgesOfAWrite() {
    let probe = ProbeSectorMedia()
    var media = SectorVolumeMedia(medium: probe)!
    let input = (0..<1000).map { UInt8(truncatingIfNeeded: $0 * 3 + 5) }
    XCTAssertTrue(media.write(at: 100, bytes: input))

    XCTAssertEqual(probe.reads, 2)
    XCTAssertEqual(probe.writes.map { $0.sector }, [0, 1, 2])
    XCTAssertEqual(probe.writes.map { $0.bytes }, [512, 512, 512])
    XCTAssertEqual(media.read(at: 100, count: input.count), input)
    XCTAssertEqual(Array(probe.sectors[0][..<100]), [UInt8](repeating: 0, count: 100))
    XCTAssertEqual(Array(probe.sectors[2][100...]), [UInt8](repeating: 0, count: 412))
  }

  func testAFailedSectorWriteStopsTheRangeAndFailedReadsExposeNoPrefix() {
    let probe = ProbeSectorMedia()
    probe.failWriteCall = 2
    var media = SectorVolumeMedia(medium: probe)!
    XCTAssertFalse(media.write(at: 100, bytes: [UInt8](repeating: 0xaa, count: 1000)))
    XCTAssertEqual(probe.writes.count, 2)
    XCTAssertEqual(Array(probe.sectors[0][100...]), [UInt8](repeating: 0xaa, count: 412))
    XCTAssertEqual(probe.sectors[1], [UInt8](repeating: 0, count: 512))
    XCTAssertEqual(probe.sectors[2], [UInt8](repeating: 0, count: 512))

    probe.shortReads = true
    XCTAssertNil(media.read(at: 0, count: 1))
    probe.flushResult = false
    XCTAssertFalse(media.flush())
  }

  func testSectorMediaGeometryMustBeUsableAndNotOverflow() {
    XCTAssertNil(SectorVolumeMedia(medium: ProbeSectorMedia(sectorBytes: 256)))
    XCTAssertNil(SectorVolumeMedia(medium: ProbeSectorMedia(sectorBytes: 768)))
    XCTAssertNil(SectorVolumeMedia(medium: ProbeSectorMedia(sectorCount: 0)))
    XCTAssertNil(SectorVolumeMedia(medium: ProbeSectorMedia(sectorCount: UInt64.max / 512 + 1)))
    XCTAssertEqual(SectorVolumeMedia(medium: ProbeSectorMedia())?.byteCount, 4096)
  }

  func testAWindowOverSectorMediaKeepsItsOwnBytePositions() {
    let probe = ProbeSectorMedia()
    let sectors = SectorVolumeMedia(medium: probe)!
    var window = VolumeMediaWindow(medium: sectors, offset: 101, byteCount: 1000)!
    XCTAssertTrue(window.write(at: 0, bytes: [UInt8](repeating: 0x5c, count: 1000)))
    XCTAssertEqual(window.read(at: 0, count: 1000), [UInt8](repeating: 0x5c, count: 1000))
    XCTAssertEqual(probe.sectors[0][100], 0)
    XCTAssertEqual(probe.sectors[0][101], 0x5c)
    XCTAssertEqual(probe.sectors[2][76], 0x5c)
    XCTAssertEqual(probe.sectors[2][77], 0)
  }
}
