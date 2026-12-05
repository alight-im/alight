/// A byte-range view of a larger medium. The view owns the medium value it
/// is given; the owner of the pair keeps the underlying object pinned for
/// the view's life and serializes access to it. Replacement or removal of
/// the medium is answered by the underlying medium as an I/O failure, never
/// by aliasing another object.
public struct VolumeMediaWindow<M: VolumeMedia>: VolumeMedia {
  private var medium: M
  private let offset: UInt64
  public let byteCount: UInt64

  public init?(medium: M, offset: UInt64, byteCount: UInt64) {
    guard byteCount != 0, offset <= medium.byteCount, byteCount <= medium.byteCount - offset
    else { return nil }
    self.medium = medium
    self.offset = offset
    self.byteCount = byteCount
  }

  public func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return medium.read(at: offset + at, count: count)
  }
}

extension VolumeMediaWindow: MutableVolumeMedia where M: MutableVolumeMedia {
  public mutating func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at <= byteCount, UInt64(bytes.count) <= byteCount - at else { return false }
    return medium.write(at: offset + at, bytes: bytes)
  }

  public mutating func flush() -> Bool { medium.flush() }
}

/// One synchronous fixed-size-sector device or partition beneath a byte-range
/// volume medium. Reads and writes are exactly one sector. A write that
/// returns true is ordered before every later write, and a flush returns
/// only after everything written so far is stable. `bytes` is borrowed for
/// the write call; its count is exactly `sectorBytes`.
public protocol SectorMedia {
  var sectorBytes: Int { get }
  var sectorCount: UInt64 { get }
  func readSector(_ sector: UInt64) -> [UInt8]?
  mutating func writeSector(_ sector: UInt64, bytes: ArraySlice<UInt8>) -> Bool
  mutating func flush() -> Bool
}

/// Byte-range media over fixed-size sectors. Full sectors are written
/// directly from the caller's bytes. A partial edge is read, merged and
/// written back as one sector; the rest of that sector keeps exactly what
/// the medium already held. A failure ends the range write at once: as with
/// the underlying medium, the caller cannot know how much of the failing
/// sector reached stable storage and must treat the medium as broken.
public struct SectorVolumeMedia<M: SectorMedia>: MutableVolumeMedia {
  private var medium: M
  private let sectorBytes: Int
  public let byteCount: UInt64

  public init?(medium: M) {
    guard medium.sectorCount != 0, medium.sectorBytes >= 512,
      medium.sectorBytes.nonzeroBitCount == 1
    else { return nil }
    let (bytes, overflow) = UInt64(medium.sectorBytes).multipliedReportingOverflow(
      by: medium.sectorCount)
    guard !overflow else { return nil }
    self.medium = medium
    sectorBytes = medium.sectorBytes
    byteCount = bytes
  }

  public func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    var out: [UInt8] = []
    out.reserveCapacity(count)
    var position = at
    let end = at + UInt64(count)
    let width = UInt64(sectorBytes)
    while position < end {
      let sector = position / width
      let low = Int(position % width)
      let take = min(sectorBytes - low, Int(end - position))
      guard let bytes = medium.readSector(sector), bytes.count == sectorBytes else { return nil }
      out.append(contentsOf: bytes[low..<(low + take)])
      position += UInt64(take)
    }
    return out
  }

  public mutating func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at <= byteCount, UInt64(bytes.count) <= byteCount - at else { return false }
    var position = at
    var done = 0
    let width = UInt64(sectorBytes)
    while done < bytes.count {
      let sector = position / width
      let low = Int(position % width)
      let take = min(sectorBytes - low, bytes.count - done)
      if low == 0, take == sectorBytes {
        guard medium.writeSector(sector, bytes: bytes[done..<(done + take)]) else { return false }
      } else {
        guard var sectorBytes = medium.readSector(sector), sectorBytes.count == self.sectorBytes
        else { return false }
        sectorBytes.replaceSubrange(low..<(low + take), with: bytes[done..<(done + take)])
        guard medium.writeSector(sector, bytes: sectorBytes[...]) else { return false }
      }
      done += take
      position += UInt64(take)
    }
    return true
  }

  public mutating func flush() -> Bool { medium.flush() }
}
