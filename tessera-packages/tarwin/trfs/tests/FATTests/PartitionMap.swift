import TarwinReadOnlyFS
import XCTest

private final class PartitionBytes: VolumeMedia {
  var bytes: [UInt8]
  var byteCount: UInt64 { UInt64(bytes.count) }

  init(sectors: Int, sectorBytes: Int) {
    bytes = [UInt8](repeating: 0, count: sectors * sectorBytes)
  }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return Array(bytes[Int(at)..<(Int(at) + count)])
  }
}

private final class CountingPartitionBytes: VolumeMedia {
  let base: PartitionBytes
  var reads = 0
  var bytesRead = 0
  var byteCount: UInt64 { base.byteCount }

  init(_ base: PartitionBytes) { self.base = base }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    reads += 1
    bytesRead += count
    return base.read(at: at, count: count)
  }
}

private func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
  for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func put64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func crc32(_ bytes: [UInt8]) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 { crc = crc & 1 == 0 ? crc >> 1 : (crc >> 1) ^ 0xedb8_8320 }
  }
  return crc ^ 0xffff_ffff
}

private func mbrEntry(
  _ bytes: inout [UInt8], _ index: Int, type: UInt8, first: UInt32, count: UInt32
) {
  let at = 446 + index * 16
  bytes[at + 4] = type
  put32(&bytes, at + 8, first)
  put32(&bytes, at + 12, count)
}

final class PartitionMapTests: XCTestCase {
  func testRangeGeometryRejectsAnUnusableSectorSize() {
    XCTAssertNil(RemovableVolumeRange(source: .whole, firstSector: 0, sectorCount: 1, sectorBytes: 0))
    XCTAssertNil(RemovableVolumeRange(source: .whole, firstSector: 0, sectorCount: 1, sectorBytes: -512))
  }

  func testAMediumWithoutPartitionTypesIsOneWholeVolume() {
    let media = PartitionBytes(sectors: 8, sectorBytes: 512)
    media.bytes[510] = 0x55
    media.bytes[511] = 0xaa
    let map = RemovableVolumeMap.scan(media: media, sectorBytes: 512)
    XCTAssertEqual(
      map,
      RemovableVolumeMap(
        scheme: .whole,
        volumes: [
          RemovableVolumeRange(source: .whole, firstSector: 0, sectorCount: 8, sectorBytes: 512)!
        ]))
  }

  func testMBRVolumesAreConfinedAndReturnedInDiskOrder() {
    let media = PartitionBytes(sectors: 16, sectorBytes: 512)
    media.bytes[510] = 0x55
    media.bytes[511] = 0xaa
    mbrEntry(&media.bytes, 0, type: 0x0c, first: 8, count: 4)
    mbrEntry(&media.bytes, 1, type: 0x0b, first: 2, count: 4)

    let map = RemovableVolumeMap.scan(media: media, sectorBytes: 512)
    XCTAssertEqual(map?.scheme, .mbr)
    XCTAssertEqual(map?.volumes.map(\.firstSector), [2, 8])
    XCTAssertEqual(map?.volumes.map(\.sectorCount), [4, 4])
    XCTAssertEqual(map?.volumes.map(\.offset), [1024, 4096])
    XCTAssertEqual(map?.volumes.map(\.source), [.mbr(2), .mbr(1)])
  }

  func testOverlappingOutOfRangeAndExtendedMBRVolumesAreNotScanned() {
    let overlap = PartitionBytes(sectors: 16, sectorBytes: 512)
    overlap.bytes[510] = 0x55
    overlap.bytes[511] = 0xaa
    mbrEntry(&overlap.bytes, 0, type: 0x0c, first: 2, count: 6)
    mbrEntry(&overlap.bytes, 1, type: 0x0b, first: 7, count: 2)
    XCTAssertNil(RemovableVolumeMap.scan(media: overlap, sectorBytes: 512))

    let outside = PartitionBytes(sectors: 16, sectorBytes: 512)
    outside.bytes[510] = 0x55
    outside.bytes[511] = 0xaa
    mbrEntry(&outside.bytes, 0, type: 0x0c, first: 14, count: 3)
    XCTAssertNil(RemovableVolumeMap.scan(media: outside, sectorBytes: 512))

    let extended = PartitionBytes(sectors: 16, sectorBytes: 512)
    extended.bytes[510] = 0x55
    extended.bytes[511] = 0xaa
    mbrEntry(&extended.bytes, 0, type: 0x05, first: 2, count: 4)
    XCTAssertNil(RemovableVolumeMap.scan(media: extended, sectorBytes: 512))
  }

  private func sealGPTHeader(_ bytes: inout [UInt8], at headerAt: Int, size: Int = 92) {
    put32(&bytes, headerAt + 16, 0)
    var input = Array(bytes[headerAt..<(headerAt + size)])
    input[16] = 0
    input[17] = 0
    input[18] = 0
    input[19] = 0
    put32(&bytes, headerAt + 16, crc32(input))
  }

  private func gptMedia(overlap: Bool = false) -> PartitionBytes {
    let media = PartitionBytes(sectors: 128, sectorBytes: 512)
    media.bytes[510] = 0x55
    media.bytes[511] = 0xaa
    mbrEntry(&media.bytes, 0, type: 0xee, first: 1, count: 127)

    var entries = [UInt8](repeating: 0, count: 128 * 128)
    entries[0] = 1
    put64(&entries, 32, 41)
    put64(&entries, 40, 50)
    entries[128] = 2
    put64(&entries, 128 + 32, 34)
    put64(&entries, 128 + 40, overlap ? 41 : 40)
    let entriesCRC = crc32(entries)
    media.bytes.replaceSubrange((2 * 512)..<(34 * 512), with: entries)

    let headerAt = 512
    media.bytes.replaceSubrange(headerAt..<(headerAt + 8), with: Array("EFI PART".utf8))
    put32(&media.bytes, headerAt + 8, 0x0001_0000)
    put32(&media.bytes, headerAt + 12, 92)
    put64(&media.bytes, headerAt + 24, 1)
    put64(&media.bytes, headerAt + 32, 127)
    put64(&media.bytes, headerAt + 40, 34)
    put64(&media.bytes, headerAt + 48, 61)
    put64(&media.bytes, headerAt + 72, 2)
    put32(&media.bytes, headerAt + 80, 128)
    put32(&media.bytes, headerAt + 84, 128)
    put32(&media.bytes, headerAt + 88, entriesCRC)
    sealGPTHeader(&media.bytes, at: headerAt)
    return media
  }

  private func get32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private func get64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
    return value
  }

  /// Give a primary-table fixture its redundant copy at the medium's end.
  /// The copy is made after any primary-header geometry change, so its own
  /// current/alternate LBAs and entry-array position are the backup forms.
  private func writeBackupGPT(_ media: PartitionBytes, sectorBytes: Int = 512) {
    let totalSectors = media.bytes.count / sectorBytes
    let primaryAt = sectorBytes
    let entryCount = Int(get32(media.bytes, primaryAt + 80))
    let entryBytes = Int(get32(media.bytes, primaryAt + 84))
    let arrayBytes = entryCount * entryBytes
    let arraySectors = arrayBytes / sectorBytes + (arrayBytes % sectorBytes == 0 ? 0 : 1)
    let backupHeader = totalSectors - 1
    let backupArray = backupHeader - arraySectors
    let primaryArray = Int(get64(media.bytes, primaryAt + 72)) * sectorBytes
    media.bytes.replaceSubrange(
      (backupArray * sectorBytes)..<(backupArray * sectorBytes + arrayBytes),
      with: media.bytes[primaryArray..<(primaryArray + arrayBytes)])

    let backupAt = backupHeader * sectorBytes
    media.bytes.replaceSubrange(
      backupAt..<(backupAt + 92), with: media.bytes[primaryAt..<(primaryAt + 92)])
    put64(&media.bytes, backupAt + 24, UInt64(backupHeader))
    put64(&media.bytes, backupAt + 32, 1)
    put64(&media.bytes, backupAt + 72, UInt64(backupArray))
    sealGPTHeader(&media.bytes, at: backupAt)
  }

  func testGPTVolumesAreAuthenticatedBoundedAndReturnedInDiskOrder() {
    let media = gptMedia()
    let map = RemovableVolumeMap.scan(media: media, sectorBytes: 512)
    XCTAssertEqual(map?.scheme, .gpt)
    XCTAssertEqual(map?.volumes.map(\.firstSector), [34, 41])
    XCTAssertEqual(map?.volumes.map(\.sectorCount), [7, 10])
    XCTAssertEqual(map?.volumes.map(\.source), [.gpt(2), .gpt(1)])

    let damaged = media
    damaged.bytes[2 * 512 + 32] ^= 1
    XCTAssertNil(RemovableVolumeMap.scan(media: damaged, sectorBytes: 512))
  }

  func testGPTUsesTheLogicalSectorSizeItWasGiven() {
    let media = PartitionBytes(sectors: 16, sectorBytes: 4096)
    media.bytes[510] = 0x55
    media.bytes[511] = 0xaa
    mbrEntry(&media.bytes, 0, type: 0xee, first: 1, count: 15)

    var entries = [UInt8](repeating: 0, count: 128 * 128)
    entries[0] = 3
    put64(&entries, 32, 6)
    put64(&entries, 40, 7)
    let entriesCRC = crc32(entries)
    media.bytes.replaceSubrange((2 * 4096)..<(6 * 4096), with: entries)

    let headerAt = 4096
    media.bytes.replaceSubrange(headerAt..<(headerAt + 8), with: Array("EFI PART".utf8))
    put32(&media.bytes, headerAt + 8, 0x0001_0000)
    put32(&media.bytes, headerAt + 12, 92)
    put64(&media.bytes, headerAt + 24, 1)
    put64(&media.bytes, headerAt + 32, 15)
    put64(&media.bytes, headerAt + 40, 6)
    put64(&media.bytes, headerAt + 48, 10)
    put64(&media.bytes, headerAt + 72, 2)
    put32(&media.bytes, headerAt + 80, 128)
    put32(&media.bytes, headerAt + 84, 128)
    put32(&media.bytes, headerAt + 88, entriesCRC)
    sealGPTHeader(&media.bytes, at: headerAt)

    let map = RemovableVolumeMap.scan(media: media, sectorBytes: 4096)
    XCTAssertEqual(map?.volumes.map(\.firstSector), [6])
    XCTAssertEqual(map?.volumes.map(\.offset), [6 * 4096])
    XCTAssertEqual(map?.volumes.map(\.byteCount), [2 * 4096])
  }

  func testGPTScanCostDoesNotGrowWithMediaSize() {
    let small = CountingPartitionBytes(gptMedia())
    XCTAssertNotNil(RemovableVolumeMap.scan(media: small, sectorBytes: 512))

    let largerImage = gptMedia()
    largerImage.bytes.append(contentsOf: [UInt8](repeating: 0, count: 512 * 512))
    put32(&largerImage.bytes, 446 + 12, 639)
    put64(&largerImage.bytes, 512 + 32, 639)
    sealGPTHeader(&largerImage.bytes, at: 512)
    let large = CountingPartitionBytes(largerImage)
    XCTAssertNotNil(RemovableVolumeMap.scan(media: large, sectorBytes: 512))

    XCTAssertEqual(large.reads, small.reads)
    XCTAssertEqual(large.bytesRead, small.bytesRead)
  }

  func testGPTAuthenticatesExtendedHeadersAndRejectsMalformedTableShapes() {
    let padding = gptMedia()
    padding.bytes[512 + 92] = 1
    XCTAssertNil(RemovableVolumeMap.scan(media: padding, sectorBytes: 512))

    let widened = gptMedia()
    put32(&widened.bytes, 512 + 12, 93)
    sealGPTHeader(&widened.bytes, at: 512, size: 93)
    XCTAssertNotNil(RemovableVolumeMap.scan(media: widened, sectorBytes: 512))

    let empty = gptMedia()
    put32(&empty.bytes, 512 + 80, 0)
    put32(&empty.bytes, 512 + 88, crc32([]))
    sealGPTHeader(&empty.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: empty, sectorBytes: 512))

    let undersized = gptMedia()
    put32(&undersized.bytes, 512 + 80, 1)
    put32(&undersized.bytes, 512 + 88, crc32(Array(undersized.bytes[1024..<1152])))
    put64(&undersized.bytes, 512 + 48, 94)
    sealGPTHeader(&undersized.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: undersized, sectorBytes: 512))

    let legacyEntrySize = gptMedia()
    for index in 1024..<(1024 + 128 * 128) { legacyEntrySize.bytes[index] = 0 }
    legacyEntrySize.bytes[1024] = 1
    put64(&legacyEntrySize.bytes, 1024 + 32, 41)
    put64(&legacyEntrySize.bytes, 1024 + 40, 50)
    put32(&legacyEntrySize.bytes, 512 + 80, 120)
    put32(&legacyEntrySize.bytes, 512 + 84, 136)
    put32(
      &legacyEntrySize.bytes, 512 + 88,
      crc32(Array(legacyEntrySize.bytes[1024..<(1024 + 120 * 136)])))
    sealGPTHeader(&legacyEntrySize.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: legacyEntrySize, sectorBytes: 512))

    // Widening entries to 256 bytes makes the fixture's second 128-byte entry
    // part of the first entry's reserved tail. Even though the array bytes and
    // CRC are unchanged, that nonzero reserved space is malformed.
    let nonzeroEntryReserve = gptMedia()
    put32(&nonzeroEntryReserve.bytes, 512 + 80, 64)
    put32(&nonzeroEntryReserve.bytes, 512 + 84, 256)
    sealGPTHeader(&nonzeroEntryReserve.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: nonzeroEntryReserve, sectorBytes: 512))
  }

  func testGPTRejectsUsableBytesInsideEitherEntryArray() {
    let wrongProtectiveSize = gptMedia()
    put32(&wrongProtectiveSize.bytes, 446 + 12, 126)
    XCTAssertNil(RemovableVolumeMap.scan(media: wrongProtectiveSize, sectorBytes: 512))

    let staleBackup = gptMedia()
    staleBackup.bytes.append(contentsOf: [UInt8](repeating: 0, count: 512))
    XCTAssertNil(RemovableVolumeMap.scan(media: staleBackup, sectorBytes: 512))

    let primary = gptMedia()
    put64(&primary.bytes, 512 + 72, 1)
    sealGPTHeader(&primary.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: primary, sectorBytes: 512))

    // The 16 KiB entry array of the fixture occupies sectors 95…126 ahead of
    // the backup header at 127. Ending usable space at 94 is exact; one
    // sector later overlaps that array even though no declared volume does.
    let edge = gptMedia()
    put64(&edge.bytes, 512 + 48, 94)
    sealGPTHeader(&edge.bytes, at: 512)
    XCTAssertNotNil(RemovableVolumeMap.scan(media: edge, sectorBytes: 512))

    let backupOverlap = gptMedia()
    put64(&backupOverlap.bytes, 512 + 48, 95)
    sealGPTHeader(&backupOverlap.bytes, at: 512)
    XCTAssertNil(RemovableVolumeMap.scan(media: backupOverlap, sectorBytes: 512))
  }

  func testGPTRecoversVolumesFromItsBackupHeader() {
    let media = gptMedia()
    writeBackupGPT(media)
    media.bytes[512 + 32] ^= 1

    XCTAssertEqual(
      RemovableVolumeMap.scan(media: media, sectorBytes: 512)?.volumes.map(\.firstSector),
      [34, 41])
  }

  func testGPTRecoversVolumesFromItsBackupEntryArray() {
    let media = gptMedia()
    writeBackupGPT(media)
    media.bytes[2 * 512 + 32] ^= 1

    XCTAssertEqual(
      RemovableVolumeMap.scan(media: media, sectorBytes: 512)?.volumes.map(\.firstSector),
      [34, 41])
  }

  func testGPTDoesNotRecoverThroughATamperedBackupCopy() {
    let media = gptMedia()
    writeBackupGPT(media)
    media.bytes[512 + 32] ^= 1
    media.bytes[95 * 512 + 32] ^= 1

    XCTAssertNil(RemovableVolumeMap.scan(media: media, sectorBytes: 512))
  }

  func testGPTBackupEntryArrayMustImmediatelyPrecedeItsHeader() {
    let media = gptMedia()
    writeBackupGPT(media)
    let entries = Array(media.bytes[(95 * 512)..<(95 * 512 + 128 * 128)])
    media.bytes.replaceSubrange((94 * 512)..<(94 * 512 + 128 * 128), with: entries)
    put64(&media.bytes, 127 * 512 + 72, 94)
    sealGPTHeader(&media.bytes, at: 127 * 512)
    media.bytes[512 + 32] ^= 1

    XCTAssertNil(RemovableVolumeMap.scan(media: media, sectorBytes: 512))
  }

  func testAValidPrimaryGPTDoesNotFallThroughToItsDamagedBackup() {
    let media = gptMedia()
    writeBackupGPT(media)
    media.bytes[127 * 512] ^= 1

    XCTAssertNotNil(RemovableVolumeMap.scan(media: media, sectorBytes: 512))
  }

  func testGPTBackupRecoveryCostDoesNotGrowWithMediaSize() {
    let smallImage = gptMedia()
    writeBackupGPT(smallImage)
    smallImage.bytes[512 + 32] ^= 1
    let small = CountingPartitionBytes(smallImage)
    XCTAssertNotNil(RemovableVolumeMap.scan(media: small, sectorBytes: 512))

    let largerImage = gptMedia()
    largerImage.bytes.append(contentsOf: [UInt8](repeating: 0, count: 512 * 512))
    put32(&largerImage.bytes, 446 + 12, 639)
    put64(&largerImage.bytes, 512 + 32, 639)
    sealGPTHeader(&largerImage.bytes, at: 512)
    writeBackupGPT(largerImage)
    largerImage.bytes[512 + 32] ^= 1
    let large = CountingPartitionBytes(largerImage)
    XCTAssertNotNil(RemovableVolumeMap.scan(media: large, sectorBytes: 512))

    XCTAssertTrue(large.reads == small.reads && large.bytesRead == small.bytesRead)
  }

  func testOverlappingGPTVolumesAndATamperedHeaderAreNotScanned() {
    XCTAssertNil(RemovableVolumeMap.scan(media: gptMedia(overlap: true), sectorBytes: 512))

    let headerDamage = gptMedia()
    headerDamage.bytes[512 + 32] ^= 1
    XCTAssertNil(RemovableVolumeMap.scan(media: headerDamage, sectorBytes: 512))
  }
}
