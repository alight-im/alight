/// One byte range a removable-medium scan found. `firstSector` and
/// `sectorCount` use the logical sector size given to the scan; `offset` and
/// `byteCount` are the same range in bytes. The source index is the one-based
/// entry number in the partition table that named the range.
public struct RemovableVolumeRange: Equatable {
  public enum Source: Equatable {
    case whole, mbr(Int), gpt(Int)
  }

  public let source: Source
  public let firstSector: UInt64, sectorCount: UInt64
  public let offset: UInt64, byteCount: UInt64

  public init?(source: Source, firstSector: UInt64, sectorCount: UInt64, sectorBytes: Int) {
    guard sectorCount != 0, sectorBytes > 0 else { return nil }
    let (offset, offsetOverflow) = firstSector.multipliedReportingOverflow(
      by: UInt64(sectorBytes))
    let (byteCount, byteOverflow) = sectorCount.multipliedReportingOverflow(
      by: UInt64(sectorBytes))
    guard !offsetOverflow, !byteOverflow else { return nil }
    self.source = source
    self.firstSector = firstSector
    self.sectorCount = sectorCount
    self.offset = offset
    self.byteCount = byteCount
  }
}

/// The partition fact of one removable medium. A scan never guesses through a
/// malformed table: GPT is authoritative once its protective MBR entry is
/// present, an authenticated backup GPT recovers a damaged primary copy,
/// overlapping or out-of-medium ranges make the whole map unusable, and the
/// whole medium is a volume only when no MBR partition type is present.
public struct RemovableVolumeMap: Equatable {
  public enum Scheme: Equatable {
    case whole, mbr, gpt
  }

  public let scheme: Scheme
  public let volumes: [RemovableVolumeRange]

  public init(scheme: Scheme, volumes: [RemovableVolumeRange]) {
    self.scheme = scheme
    self.volumes = volumes
  }

  /// Scan a byte-range medium whose underlying device has fixed logical
  /// sectors. MBR partition entries cover the ordinary directly usable types;
  /// GPT entries cover every nonzero type because the file system itself is
  /// the authoritative format check. A valid primary GPT is authoritative;
  /// when any part of that copy cannot be authenticated, the backup GPT is
  /// authenticated and used instead. At most 1,024 GPT entries are admitted,
  /// which keeps a malformed or hostile table's scan bounded.
  public static func scan<M: VolumeMedia>(media: M, sectorBytes: Int) -> Self? {
    guard sectorBytes >= 512, sectorBytes.nonzeroBitCount == 1,
      media.byteCount / UInt64(sectorBytes) >= 2,
      media.byteCount % UInt64(sectorBytes) == 0,
      let boot = media.read(at: 0, count: 512), boot.count == 512,
      boot[510] == 0x55, boot[511] == 0xaa
    else { return nil }
    let totalSectors = media.byteCount / UInt64(sectorBytes)
    let protectiveCount = min(totalSectors - 1, UInt64(UInt32.max))

    var protective = false
    var sawType = false
    var malformed = false
    var mbr: [RemovableVolumeRange] = []
    for index in 0..<4 {
      let entry = 446 + index * 16
      let type = boot[entry + 4]
      guard type != 0 else { continue }
      sawType = true
      let first = little32(boot, at: entry + 8)
      let count = little32(boot, at: entry + 12)
      guard first != 0, count != 0 else {
        malformed = true
        continue
      }
      if type == 0xee {
        if first != 1 || UInt64(count) != protectiveCount || protective { malformed = true }
        protective = true
        continue
      }
      // Extended partitions are containers, not volumes. Mounting the container
      // as a file system would expose its inner table bytes as file-system data.
      if type == 0x05 || type == 0x0f || type == 0x85 {
        malformed = true
        continue
      }
      if let range = RemovableVolumeRange(
        source: .mbr(index + 1), firstSector: UInt64(first), sectorCount: UInt64(count),
        sectorBytes: sectorBytes), fits(range, in: media.byteCount)
      {
        mbr.append(range)
      } else {
        malformed = true
      }
    }

    if protective {
      guard !malformed, let gpt = scanGPT(media: media, sectorBytes: sectorBytes)
      else { return nil }
      return Self(scheme: .gpt, volumes: gpt)
    }
    guard !malformed else { return nil }
    if !sawType {
      guard let whole = RemovableVolumeRange(
        source: .whole, firstSector: 0,
        sectorCount: media.byteCount / UInt64(sectorBytes), sectorBytes: sectorBytes)
      else { return nil }
      return Self(scheme: .whole, volumes: [whole])
    }
    guard !mbr.isEmpty, orderedWithoutOverlap(mbr) else { return nil }
    return Self(scheme: .mbr, volumes: mbr.sorted { $0.firstSector < $1.firstSector })
  }

  private static func scanGPT<M: VolumeMedia>(
    media: M, sectorBytes: Int
  ) -> [RemovableVolumeRange]? {
    let totalSectors = media.byteCount / UInt64(sectorBytes)
    guard totalSectors >= 3 else { return nil }
    // The backup table exists for exactly this recovery case: a damaged
    // primary copy never makes otherwise authenticated volumes unreadable.
    // A valid primary remains authoritative; the backup is read only after
    // any part of the primary copy fails validation.
    if let primary = scanGPTCopy(
      media: media, sectorBytes: sectorBytes, current: 1, alternate: totalSectors - 1,
      backupCopy: false)
    { return primary }
    return scanGPTCopy(
      media: media, sectorBytes: sectorBytes, current: totalSectors - 1, alternate: 1,
      backupCopy: true)
  }

  /// Scan one checksummed GPT header and entry-array copy. The primary copy
  /// names the backup header as its alternate, the backup copy names the
  /// primary header, and each copy's entry array is authenticated by its own
  /// header. Geometry checks are in LBAs so a hostile size field cannot rely
  /// on byte multiplication overflow.
  private static func scanGPTCopy<M: VolumeMedia>(
    media: M, sectorBytes: Int, current: UInt64, alternate: UInt64, backupCopy: Bool
  ) -> [RemovableVolumeRange]? {
    let width = UInt64(sectorBytes)
    let totalSectors = media.byteCount / width
    guard totalSectors >= 3, current < totalSectors, alternate < totalSectors
    else { return nil }
    guard let header = media.read(at: current * width, count: sectorBytes),
      header.count == sectorBytes,
      Array(header[0..<8]) == Array("EFI PART".utf8),
      little32(header, at: 8) == 0x0001_0000
    else { return nil }
    let headerBytes = little32(header, at: 12)
    // GPT permits a larger checksummed header size for future extension, but
    // the rest of this logical block after the fixed 92-byte form is reserved
    // zero rather than extension data the scanner may ignore.
    guard headerBytes >= 92, Int(headerBytes) <= sectorBytes,
      header[92..<sectorBytes].allSatisfy({ $0 == 0 })
    else { return nil }
    var crcInput = Array(header[0..<Int(headerBytes)])
    crcInput[16] = 0
    crcInput[17] = 0
    crcInput[18] = 0
    crcInput[19] = 0
    guard little32(header, at: 16) == removableCRC32(crcInput),
      little64(header, at: 24) == current,
      little64(header, at: 32) == alternate
    else { return nil }
    let firstUsable = little64(header, at: 40)
    let lastUsable = little64(header, at: 48)
    let entriesLBA = little64(header, at: 72)
    let entryCount = little32(header, at: 80)
    let entryBytes = little32(header, at: 84)
    let entriesCRC = little32(header, at: 88)
    let backupHeader = totalSectors - 1
    guard firstUsable <= lastUsable, lastUsable < backupHeader,
      entryCount != 0, entryCount <= 1024, entryBytes >= 128,
      entryBytes <= 1024, entryBytes.nonzeroBitCount == 1
    else { return nil }
    let (arrayBytes, byteOverflow) = UInt64(entryCount).multipliedReportingOverflow(
      by: UInt64(entryBytes))
    guard !byteOverflow, arrayBytes <= media.byteCount else { return nil }
    let arraySectors = arrayBytes / width + (arrayBytes % width == 0 ? 0 : 1)
    let (arrayFootprint, footprintOverflow) = arraySectors.multipliedReportingOverflow(by: width)
    guard !footprintOverflow, arrayFootprint >= 16 * 1024, arrayFootprint <= media.byteCount,
      arraySectors <= backupHeader - 2
    else { return nil }
    let backupArray = backupHeader - arraySectors
    guard lastUsable < backupArray else { return nil }

    if backupCopy {
      // The backup entry array has exactly one legal position: the matching
      // whole-sector extent immediately before the backup header. The same
      // extent length after the primary header is the minimum the usable
      // range must leave for the primary array.
      guard entriesLBA == backupArray, firstUsable >= 2,
        arraySectors <= firstUsable - 2
      else { return nil }
    } else {
      // The primary entry array may not cover the MBR or header, and the
      // usable range may not cover either entry array.
      guard entriesLBA >= 2, entriesLBA < firstUsable,
        arraySectors <= firstUsable - entriesLBA
      else { return nil }
    }

    let (arrayOffset, offsetOverflow) = entriesLBA.multipliedReportingOverflow(by: width)
    guard !offsetOverflow, arrayOffset <= media.byteCount - arrayBytes,
      let entries = media.read(at: arrayOffset, count: Int(arrayBytes)),
      entries.count == Int(arrayBytes), removableCRC32(entries) == entriesCRC
    else { return nil }

    var ranges: [RemovableVolumeRange] = []
    for index in 0..<Int(entryCount) {
      let at = index * Int(entryBytes)
      if entryBytes > 128,
        !entries[(at + 128)..<(at + Int(entryBytes))].allSatisfy({ $0 == 0 })
      { return nil }
      if entries[at..<(at + 16)].allSatisfy({ $0 == 0 }) { continue }
      let first = little64(entries, at: at + 32)
      let last = little64(entries, at: at + 40)
      guard first >= firstUsable, first <= last, last <= lastUsable else { return nil }
      let sectorCount = last - first + 1
      guard let range = RemovableVolumeRange(
        source: .gpt(index + 1), firstSector: first, sectorCount: sectorCount,
        sectorBytes: sectorBytes), fits(range, in: media.byteCount)
      else { return nil }
      ranges.append(range)
    }
    guard orderedWithoutOverlap(ranges) else { return nil }
    return ranges.sorted { $0.firstSector < $1.firstSector }
  }
}

private func fits(_ range: RemovableVolumeRange, in mediumBytes: UInt64) -> Bool {
  range.offset <= mediumBytes && range.byteCount <= mediumBytes - range.offset
}

private func orderedWithoutOverlap(_ ranges: [RemovableVolumeRange]) -> Bool {
  let ordered = ranges.sorted { $0.firstSector < $1.firstSector }
  var end: UInt64 = 0
  for range in ordered {
    if range.firstSector < end { return false }
    end = range.firstSector + range.sectorCount
  }
  return true
}

private func little32(_ bytes: [UInt8], at: Int) -> UInt32 {
  UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
    | UInt32(bytes[at + 3]) << 24
}

private func little64(_ bytes: [UInt8], at: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private let removableCRC32Nibbles: [UInt32] = [
  0x0000_0000, 0x1db7_1064, 0x3b6e_20c8, 0x26d9_30ac,
  0x76dc_4190, 0x6b6b_51f4, 0x4db2_6158, 0x5005_713c,
  0xedb8_8320, 0xf00f_9344, 0xd6d6_a3e8, 0xcb61_b38c,
  0x9b64_c2b0, 0x86d3_d2d4, 0xa00a_e278, 0xbdbd_f21c,
]

/// ISO-HDLC CRC-32, the checksum GPT uses for its header and entry array.
private func removableCRC32(_ bytes: [UInt8]) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for byte in bytes {
    crc ^= UInt32(byte)
    crc = (crc >> 4) ^ removableCRC32Nibbles[Int(crc & 0xf)]
    crc = (crc >> 4) ^ removableCRC32Nibbles[Int(crc & 0xf)]
  }
  return crc ^ 0xffff_ffff
}
