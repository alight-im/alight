// The system image delta of Tarwin §29.1: the sectors that turn one immutable
// TRFS system snapshot into the next. A TRFS volume only appends, and a root
// is the hash of a record that names its predecessors by sector, so a train's
// system image is the same sectors on every device. The delta therefore
// carries exactly the sectors the new snapshot added after its base; every
// older sector stays where it is and is shared by reference. Decisions UP-003
// and UP-018 fix this little-endian stream.
//
// Header (96 bytes): magic `54 44 4C 54` ("TDLT"), `u8` revision 2, three zero
// bytes; `u64` first unused sector of the base; base root (32 bytes, zero for
// an empty volume); `u64` sector of the target's head record; target root (32
// bytes); `u64` first unused sector of the target.
//
// Then the sectors from the base's first unused sector up to the target's, in
// order, 4096 bytes each, and nothing else.

public let systemDeltaHeaderBytes = 96
public let systemSectorBytes = 4096

/// Where a delta starts and ends on a TRFS volume.
public struct SystemDeltaExtent: Equatable, Sendable {
  /// The root the volume must hold; zero for a formatted, empty volume.
  public var baseRoot: Digest256
  /// The base's first unused sector: where the delta's first sector goes.
  public var baseTail: UInt64
  /// The root the volume holds afterwards.
  public var targetRoot: Digest256
  /// The sector of the record whose hash is `targetRoot`.
  public var targetHead: UInt64
  /// The first unused sector afterwards.
  public var targetTail: UInt64

  public init(
    baseRoot: Digest256, baseTail: UInt64, targetRoot: Digest256, targetHead: UInt64,
    targetTail: UInt64
  ) {
    self.baseRoot = baseRoot
    self.baseTail = baseTail
    self.targetRoot = targetRoot
    self.targetHead = targetHead
    self.targetTail = targetTail
  }

  /// TRFS keeps sectors 0 and 1 for its anchors; a delta adds at least the
  /// new head record, and that record is one of the sectors it adds. A zero
  /// base root is exactly the formatted, empty volume, whose first unused
  /// sector is 2; a snapshot that exists has at least its head record after
  /// the anchors, so its first unused sector is later.
  public var valid: Bool {
    let basePossible = baseRoot.isZero ? baseTail == 2 : baseTail > 2
    return basePossible && targetTail > baseTail && targetHead >= baseTail
      && targetHead < targetTail && !targetRoot.isZero && baseRoot != targetRoot
  }

  public var sectorCount: UInt64 { targetTail - baseTail }

  /// The size of the whole stream, or nil when it cannot be addressed.
  public var byteCount: Int? {
    guard valid else { return nil }
    let (body, overflow) = sectorCount.multipliedReportingOverflow(by: UInt64(systemSectorBytes))
    guard !overflow, body <= UInt64(Int.max - systemDeltaHeaderBytes) else { return nil }
    return systemDeltaHeaderBytes + Int(body)
  }
}

extension SystemDeltaExtent {
  /// Write the header of the delta stream for this extent into exactly
  /// `systemDeltaHeaderBytes` bytes: what a packer that streams the sectors
  /// after it starts with. False, and nothing written, for an invalid extent
  /// or any other size.
  public func writeHeader(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard byteCount != nil, output.count == systemDeltaHeaderBytes else { return false }
    for i in 0..<systemDeltaHeaderBytes { output[i] = 0 }
    output[0] = 0x54
    output[1] = 0x44
    output[2] = 0x4c
    output[3] = 0x54
    output[4] = 2
    putLittle(output, at: 8, count: 8, value: baseTail)
    baseRoot.write(into: output, at: 16)
    putLittle(output, at: 48, count: 8, value: targetHead)
    targetRoot.write(into: output, at: 56)
    putLittle(output, at: 88, count: 8, value: targetTail)
    return true
  }
}

/// A validated view of a delta's bytes. Construction checks the whole stream,
/// including that the head record it carries hashes to the target root, so a
/// delta that could not produce its root never starts changing a volume.
public struct SystemDelta {
  let bytes: UnsafeRawBufferPointer
  public let extent: SystemDeltaExtent

  public var baseRoot: Digest256 { extent.baseRoot }
  public var targetRoot: Digest256 { extent.targetRoot }
  public var sectorCount: UInt64 { extent.sectorCount }

  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= systemDeltaHeaderBytes,
      bytes[0] == 0x54, bytes[1] == 0x44, bytes[2] == 0x4c, bytes[3] == 0x54,
      bytes[4] == 2, bytes[5] == 0, bytes[6] == 0, bytes[7] == 0
    else { return nil }
    let extent = SystemDeltaExtent(
      baseRoot: Digest256(bytes, at: 16), baseTail: littleWord(bytes, at: 8, count: 8),
      targetRoot: Digest256(bytes, at: 56), targetHead: littleWord(bytes, at: 48, count: 8),
      targetTail: littleWord(bytes, at: 88, count: 8))
    guard let size = extent.byteCount, size == bytes.count else { return nil }
    self.bytes = bytes
    self.extent = extent
    guard SHA256.hash(sector(extent.targetHead)) == extent.targetRoot else { return nil }
  }

  /// The bytes of volume sector `index`, which the delta must carry.
  func sector(_ index: UInt64) -> UnsafeRawBufferPointer {
    let start = systemDeltaHeaderBytes + Int(index - extent.baseTail) * systemSectorBytes
    return UnsafeRawBufferPointer(rebasing: bytes[start..<(start + systemSectorBytes)])
  }

  /// Visit every sector in volume order until `body` returns false; returns
  /// whether every sector was visited and accepted.
  public func forEachSector(_ body: (UInt64, UnsafeRawBufferPointer) -> Bool) -> Bool {
    var index = extent.baseTail
    while index < extent.targetTail {
      guard body(index, sector(index)) else { return false }
      index += 1
    }
    return true
  }
}

/// Writes a delta stream into caller-owned bytes; used by the release
/// pipeline's packer and by tests. `finish` applies the reader's checks.
public struct SystemDeltaWriter {
  let output: UnsafeMutableRawBufferPointer
  let extent: SystemDeltaExtent
  /// The next volume sector to append.
  public private(set) var next: UInt64

  /// Nil when the extent is invalid or `output` is not exactly its size.
  public init?(output: UnsafeMutableRawBufferPointer, extent: SystemDeltaExtent) {
    guard let size = extent.byteCount, output.count == size else { return nil }
    self.output = output
    self.extent = extent
    guard
      extent.writeHeader(
        into: UnsafeMutableRawBufferPointer(rebasing: output[0..<systemDeltaHeaderBytes]))
    else { return nil }
    next = extent.baseTail
  }

  /// Where the next sector's bytes go, for a caller that reads media
  /// straight into the stream; nil once every sector is in.
  public mutating func nextSector() -> UnsafeMutableRawBufferPointer? {
    guard next < extent.targetTail else { return nil }
    let start = systemDeltaHeaderBytes + Int(next - extent.baseTail) * systemSectorBytes
    next += 1
    return UnsafeMutableRawBufferPointer(rebasing: output[start..<(start + systemSectorBytes)])
  }

  /// Append the next sector's bytes.
  public mutating func append(_ sector: UnsafeRawBufferPointer) -> Bool {
    guard sector.count == systemSectorBytes, let slot = nextSector() else { return false }
    slot.copyMemory(from: sector)
    return true
  }

  /// Whether the stream is complete and a reader will accept it.
  public func finish() -> Bool {
    next == extent.targetTail && SystemDelta(UnsafeRawBufferPointer(output)) != nil
  }
}
