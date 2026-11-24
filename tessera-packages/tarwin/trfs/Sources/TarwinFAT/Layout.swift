import TarwinFsWire
import TarwinReadOnlyFS

public enum FatKind: Equatable, Sendable { case fat12, fat16, fat32 }

/// Why a request of a FAT volume ends; the status is what the server
/// answers.
public struct FatFailure: Error, Equatable {
  private let raw: UInt16
  public var status: FsStatus { FsStatus(rawValue: raw) ?? .io }
  public init(_ status: FsStatus) { raw = status.rawValue }
}

func fatWord(_ b: [UInt8], _ p: Int, _ n: Int) -> Int {
  var v = 0
  for i in 0..<n { v |= Int(b[p + i]) << (8 * i) }
  return v
}
func fatPut(_ b: inout [UInt8], _ p: Int, _ n: Int, _ v: Int) {
  for i in 0..<n { b[p + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) }
}

/// Where a volume keeps its allocation tables, its root directory and its
/// clusters, read from the boot sector and checked against the partition.
struct FatLayout {
  let kind: FatKind
  let sectorBytes: Int, clusterBytes: Int
  /// The first table, each table's length, and the tables written.
  let fatOffset: UInt64, fatBytes: Int, fatCopies: Int, activeFat: Int, mirrored: Bool
  /// The fixed root directory of FAT12 and FAT16; no slots on FAT32.
  let rootOffset: UInt64, rootSlots: Int
  let rootCluster: Int
  let dataOffset: UInt64
  let clusters: Int
  /// The FAT32 information sector, nil without one.
  let infoOffset: UInt64?
  /// The boot sector's byte whose low bits other systems set on a volume
  /// in use or with an error.
  let stateByte: UInt8

  init(boot b: [UInt8], mediaBytes: UInt64) throws {
    let sector = fatWord(b, 11, 2)
    let spc = Int(b[13])
    let reserved = fatWord(b, 14, 2)
    let copies = Int(b[16])
    let entries = fatWord(b, 17, 2)
    let small = fatWord(b, 19, 2)
    let large = fatWord(b, 32, 4)
    let fat16Sectors = fatWord(b, 22, 2)
    let fatSectors = fat16Sectors == 0 ? fatWord(b, 36, 4) : fat16Sectors
    guard b.count >= 512, b[510] == 0x55, b[511] == 0xaa,
      [512, 1024, 2048, 4096].contains(sector), spc > 0, spc.nonzeroBitCount == 1,
      sector * spc <= 65536, reserved > 0, (1...2).contains(copies), fatSectors > 0,
      small == 0 || large == 0, small != 0 || large != 0
    else { throw FatFailure(.invalid) }
    let total = max(small, large)
    let rootSector = reserved + copies * fatSectors
    let first = rootSector + (entries * 32 + sector - 1) / sector
    guard first < total, UInt64(total) * UInt64(sector) <= mediaBytes else {
      throw FatFailure(.invalid)
    }
    let count = (total - first) / spc
    guard count >= 1 else { throw FatFailure(.invalid) }
    kind = count < 4085 ? .fat12 : count < 65525 ? .fat16 : .fat32
    let tableBytes = fatSectors * sector
    switch kind {
    case .fat12:
      guard ((count + 2) * 3 + 1) / 2 <= tableBytes, entries > 0, fat16Sectors > 0 else {
        throw FatFailure(.invalid)
      }
    case .fat16:
      guard (count + 2) * 2 <= tableBytes, entries > 0, fat16Sectors > 0 else {
        throw FatFailure(.invalid)
      }
    case .fat32:
      guard count <= 0x0fff_fff5, (count + 2) * 4 <= tableBytes, entries == 0, small == 0,
        fat16Sectors == 0, fatWord(b, 42, 2) == 0
      else { throw FatFailure(.invalid) }
    }
    let flags = kind == .fat32 ? fatWord(b, 40, 2) : 0
    mirrored = flags & 0x80 == 0
    activeFat = mirrored ? 0 : flags & 15
    guard activeFat < copies else { throw FatFailure(.invalid) }
    sectorBytes = sector
    clusterBytes = sector * spc
    fatOffset = UInt64(reserved * sector)
    fatBytes = tableBytes
    fatCopies = copies
    rootOffset = UInt64(rootSector * sector)
    rootSlots = entries
    dataOffset = UInt64(first) * UInt64(sector)
    clusters = count
    if kind == .fat32 {
      rootCluster = fatWord(b, 44, 4)
      guard rootCluster >= 2, rootCluster < count + 2 else { throw FatFailure(.invalid) }
      let info = fatWord(b, 48, 2)
      infoOffset = info > 0 && info < reserved ? UInt64(info * sector) : nil
      stateByte = b[65]
    } else {
      rootCluster = 0
      infoOffset = nil
      stateByte = b[37]
    }
  }

  func offset(ofCluster cluster: Int) -> UInt64 {
    dataOffset + UInt64(cluster - 2) * UInt64(clusterBytes)
  }
}
