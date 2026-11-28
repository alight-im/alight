/// Crash-safe driver restart-state storage inside the Memory object of
/// DeviceKit §8.5.2. The format is typed binary, not JSON: a fixed region
/// header and two slots. Payload and metadata are written to the inactive
/// slot before its paired sequence words commit it. The metadata carries the
/// same sequence as those commit words, so overwriting an older slot can never
/// make new payload bytes appear under the older slot's sequence. A crash
/// anywhere before that commit preserves the newer validated slot in the other
/// half; a crash inside the commit leaves mismatched or unvalidated bytes,
/// which are not a state snapshot.
///
/// Integrity is xxHash64. This is deliberately detection of torn/accidental
/// writes, not authentication: the only writer is the driver whose recovery
/// state this is, and the driver is already inside the trust boundary for
/// interpreting its own state. The manager never interprets the payload.

public protocol RestartStateBacking {
  var byteCount: Int { get }
  /// Read exactly `count` bytes or return nil. Implementations must never
  /// invent a short read as success.
  func read(offset: Int, count: Int) -> [UInt8]?
  /// Write the whole byte range or return false. The 16-byte write passed as
  /// the final commit of a slot is the format's commit point: an interrupted
  /// commit may write a prefix/torn bytes, but must not reorder later bytes of
  /// the same object ahead of the payload and metadata writes that were
  /// flushed before it.
  func write(offset: Int, bytes: [UInt8]) -> Bool
  /// Make prior writes visible to a later process instance before the commit
  /// words are written. Ordinary shared-memory implementations need no more
  /// than returning true; a backing with a write queue flushes it here.
  func flushWrites() -> Bool
  /// Zero the whole object. Used only for initial formatting, erasure and the
  /// manager's driver-version transition, never for a commit.
  func zero() -> Bool
}

extension RestartStateBacking {
  public func flushWrites() -> Bool { true }
}

public enum RestartStateLimits {
  /// DeviceKit §8.5.2's hard cap.
  public static let maximumBytes = 1 << 20
  /// Smallest region with a nonzero payload in each of the two slots.
  public static let minimumBytes = 208
  public static let headerBytes = 64
  public static let slotHeaderBytes = 64
}

public struct RestartStateLayout: Equatable, Sendable {
  public let regionBytes: Int
  public let slotBytes: Int
  public let payloadCapacity: Int
  public let slot0Offset: Int
  public let slot1Offset: Int

  public init?(regionBytes: Int) {
    guard regionBytes >= RestartStateLimits.minimumBytes,
      regionBytes <= RestartStateLimits.maximumBytes
    else { return nil }
    let usable = regionBytes - RestartStateLimits.headerBytes
    // Slots begin and end eight-byte aligned so the paired commit words are
    // aligned on every Tarwin architecture.
    let slotBytes = (usable / 2) & ~7
    guard slotBytes > RestartStateLimits.slotHeaderBytes else { return nil }
    self.regionBytes = regionBytes
    self.slotBytes = slotBytes
    self.payloadCapacity = slotBytes - RestartStateLimits.slotHeaderBytes
    self.slot0Offset = RestartStateLimits.headerBytes
    self.slot1Offset = RestartStateLimits.headerBytes + slotBytes
  }
}

public struct RestartStateSnapshot: Equatable, Sendable {
  public let sequence: UInt64
  public let driverFormat: UInt32
  public let bytes: [UInt8]

  public init(sequence: UInt64, driverFormat: UInt32, bytes: [UInt8]) {
    self.sequence = sequence
    self.driverFormat = driverFormat
    self.bytes = bytes
  }
}

public enum RestartStateLoad: Equatable, Sendable {
  /// The object is zeroed or has never been formatted. The initial instance,
  /// and the first instance of a changed driver version, call `initialize`.
  case unformatted
  /// The format is present and no slot has a valid committed state.
  case empty
  case snapshot(RestartStateSnapshot)
  /// The region header or geometry is damaged. Nothing in it is interpreted.
  case corrupt
}

public enum RestartStateCommitFailure: Error, Equatable, Sendable {
  case payloadTooLarge(capacity: Int, payloadBytes: Int)
  case unformatted
  case corruptRegion
  case backingWriteFailed
  case backingFlushFailed
  /// The 64-bit commit sequence space is exhausted. This is a hard failure
  /// rather than a wrap to zero, which the format defines as uncommitted.
  case sequenceExhausted
}

@inline(__always)
private func load16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
  UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

@inline(__always)
private func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

@inline(__always)
private func load64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

@inline(__always)
private func append32(_ value: UInt32, into output: inout [UInt8]) {
  output.append(UInt8(truncatingIfNeeded: value))
  output.append(UInt8(truncatingIfNeeded: value >> 8))
  output.append(UInt8(truncatingIfNeeded: value >> 16))
  output.append(UInt8(truncatingIfNeeded: value >> 24))
}

@inline(__always)
private func append64(_ value: UInt64, into output: inout [UInt8]) {
  for shift in stride(from: 0, through: 56, by: 8) {
    output.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
  }
}

@inline(__always)
private func rotate(_ value: UInt64, _ count: UInt64) -> UInt64 {
  (value << count) | (value >> (64 - count))
}

/// XXH64 with an explicit seed, implemented here rather than pulled through a
/// hosted dependency. It is a linear-time integrity checksum for torn writes,
/// not a MAC.
public func restartStateXXHash64(_ bytes: [UInt8], seed: UInt64) -> UInt64 {
  let prime1: UInt64 = 11_400_714_785_074_694_791
  let prime2: UInt64 = 14_029_467_366_897_019_727
  let prime3: UInt64 = 1_609_587_929_392_839_161
  let prime4: UInt64 = 9_650_029_242_287_828_579
  let prime5: UInt64 = 2_870_177_450_012_600_261

  @inline(__always)
  func round(_ accumulator: UInt64, _ input: UInt64) -> UInt64 {
    var acc = accumulator &+ input &* prime2
    acc = rotate(acc, 31)
    return acc &* prime1
  }

  @inline(__always)
  func merge(_ hash: UInt64, _ value: UInt64) -> UInt64 {
    var acc = hash ^ round(0, value)
    acc = acc &* prime1 &+ prime4
    return acc
  }

  let count = bytes.count
  var index = 0
  var hash: UInt64
  if count >= 32 {
    var v1 = seed &+ prime1 &+ prime2
    var v2 = seed &+ prime2
    var v3 = seed
    var v4 = seed &- prime1
    while index + 32 <= count {
      v1 = round(v1, load64(bytes, index))
      v2 = round(v2, load64(bytes, index + 8))
      v3 = round(v3, load64(bytes, index + 16))
      v4 = round(v4, load64(bytes, index + 24))
      index += 32
    }
    hash = rotate(v1, 1) &+ rotate(v2, 7) &+ rotate(v3, 12) &+ rotate(v4, 18)
    hash = merge(hash, v1)
    hash = merge(hash, v2)
    hash = merge(hash, v3)
    hash = merge(hash, v4)
  } else {
    hash = seed &+ prime5
  }
  hash &+= UInt64(count)

  while index + 8 <= count {
    let lane = round(0, load64(bytes, index))
    hash ^= lane
    hash = rotate(hash, 27) &* prime1 &+ prime4
    index += 8
  }
  if index + 4 <= count {
    hash ^= UInt64(load32(bytes, index)) &* prime1
    hash = rotate(hash, 23) &* prime2 &+ prime3
    index += 4
  }
  while index < count {
    hash ^= UInt64(bytes[index]) &* prime5
    hash = rotate(hash, 11) &* prime1
    index += 1
  }
  hash ^= hash >> 33
  hash &*= prime2
  hash ^= hash >> 29
  hash &*= prime3
  hash ^= hash >> 32
  return hash
}

private enum RestartStateFormat {
  static let magic: [UInt8] = [0x54, 0x44, 0x52, 0x53, 0x54, 0x30, 0x31, 0x21]  // TDRST01!
  static let revision: UInt32 = 1
  static let payloadSeed: UInt64 = 0x5444_5253_5450_4c31
  static let headerSeed: UInt64 = 0x5444_5253_5448_4431

  static func regionHeader(layout: RestartStateLayout) -> [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(RestartStateLimits.headerBytes)
    bytes.append(contentsOf: magic)
    append32(revision, into: &bytes)
    append32(UInt32(RestartStateLimits.headerBytes), into: &bytes)
    append64(UInt64(layout.regionBytes), into: &bytes)
    append64(UInt64(layout.slotBytes), into: &bytes)
    append64(UInt64(layout.payloadCapacity), into: &bytes)
    append64(0, into: &bytes)  // flags
    bytes.append(contentsOf: repeatElement(0, count: 16))
    return bytes
  }

  static func validRegionHeader(_ bytes: [UInt8], layout: RestartStateLayout) -> Bool {
    guard bytes.count == RestartStateLimits.headerBytes else { return false }
    guard Array(bytes[0..<8]) == magic else { return false }
    guard load32(bytes, 8) == revision, load32(bytes, 12) == UInt32(RestartStateLimits.headerBytes)
    else { return false }
    guard load64(bytes, 16) == UInt64(layout.regionBytes),
      load64(bytes, 24) == UInt64(layout.slotBytes),
      load64(bytes, 32) == UInt64(layout.payloadCapacity),
      load64(bytes, 40) == 0
    else { return false }
    for offset in 48..<64 where bytes[offset] != 0 { return false }
    return true
  }

  static func slotMetadata(
    sequence: UInt64, driverFormat: UInt32, payload: [UInt8]
  ) -> [UInt8] {
    var metadata: [UInt8] = []
    metadata.reserveCapacity(48)
    append32(UInt32(payload.count), into: &metadata)
    append32(driverFormat, into: &metadata)
    append64(restartStateXXHash64(payload, seed: payloadSeed), into: &metadata)
    // Bind the metadata to the sequence words that will commit it. Without
    // this, a crash after overwriting an older slot but before its new commit
    // words could make the new payload appear under the older sequence.
    append64(sequence, into: &metadata)
    append32(0, into: &metadata)  // flags
    append32(0, into: &metadata)  // reserved
    metadata.append(contentsOf: repeatElement(0, count: 8))
    append64(restartStateXXHash64(metadata, seed: headerSeed), into: &metadata)
    return metadata
  }

  static func commitWords(sequence: UInt64) -> [UInt8] {
    var words: [UInt8] = []
    words.reserveCapacity(16)
    append64(sequence, into: &words)
    append64(sequence, into: &words)
    return words
  }
}

private struct SlotInspection: Equatable {
  var sequence: UInt64 = 0
  var driverFormat: UInt32 = 0
  var payloadLength = 0
  var headerWellFormed = false
  var valid = false
}

/// A typed view of one restart-state backing. The caller serializes access;
/// no operation here mutates manager state or allocates outside the payload
/// copies explicitly requested through the backing protocol.
public struct RestartStateStore<Backing: RestartStateBacking> {
  public private(set) var backing: Backing
  public let layout: RestartStateLayout

  public init?(backing: Backing) {
    guard let layout = RestartStateLayout(regionBytes: backing.byteCount) else { return nil }
    self.backing = backing
    self.layout = layout
  }

  private func writeHeader() -> Bool {
    backing.write(offset: 0, bytes: RestartStateFormat.regionHeader(layout: layout))
  }

  /// Format a zeroed or version-invalidated object. Formatting is not a
  /// restart-state transition: it happens only before an instance that has no
  /// inherited state is granted the object.
  @discardableResult
  public mutating func initialize() -> Bool {
    guard backing.zero() else { return false }
    return writeHeader()
  }

  /// Erase all driver state and reformat. The manager invokes the zeroing
  /// half through its own memory capability when the driver version changes;
  /// the driver uses this only when it deliberately discards its own recovery
  /// state.
  @discardableResult
  public mutating func erase() -> Bool { initialize() }

  private func readRegionHeader() -> RestartStateLoad? {
    guard let header = backing.read(offset: 0, count: RestartStateLimits.headerBytes) else {
      return .corrupt
    }
    if header.allSatisfy({ $0 == 0 }) { return .unformatted }
    guard RestartStateFormat.validRegionHeader(header, layout: layout) else { return .corrupt }
    return nil
  }

  private func inspectSlot(_ offset: Int) -> SlotInspection {
    var inspection = SlotInspection()
    guard let header = backing.read(offset: offset, count: RestartStateLimits.slotHeaderBytes),
      header.count == RestartStateLimits.slotHeaderBytes
    else { return inspection }
    let low = load64(header, 0)
    let high = load64(header, 8)
    guard low != 0, low == high else { return inspection }
    inspection.sequence = low
    inspection.payloadLength = Int(load32(header, 16))
    inspection.driverFormat = load32(header, 20)
    guard inspection.payloadLength <= layout.payloadCapacity else { return inspection }
    guard load64(header, 32) == low else { return inspection }
    guard load32(header, 40) == 0, load32(header, 44) == 0 else { return inspection }
    for zeroOffset in 48..<56 where header[zeroOffset] != 0 { return inspection }
    let metadata = Array(header[16..<64])
    guard restartStateXXHash64(Array(metadata.dropLast(8)), seed: RestartStateFormat.headerSeed)
      == load64(header, 56)
    else { return inspection }
    inspection.headerWellFormed = true
    guard let payload = backing.read(
      offset: offset + RestartStateLimits.slotHeaderBytes, count: inspection.payloadLength),
      payload.count == inspection.payloadLength,
      restartStateXXHash64(payload, seed: RestartStateFormat.payloadSeed) == load64(header, 24)
    else { return inspection }
    inspection.valid = true
    return inspection
  }

  /// Read the newest valid committed state. A slot with a torn payload or
  /// metadata is ignored; a damaged region header makes the whole object
  /// corrupt because its geometry can no longer be trusted.
  public func load() -> RestartStateLoad {
    if let failure = readRegionHeader() { return failure }
    let first = inspectSlot(layout.slot0Offset)
    let second = inspectSlot(layout.slot1Offset)
    let candidates = [(layout.slot0Offset, first), (layout.slot1Offset, second)]
      .filter { $0.1.valid }
    guard let newest = candidates.max(by: { $0.1.sequence < $1.1.sequence }) else { return .empty }
    guard let bytes = backing.read(
      offset: newest.0 + RestartStateLimits.slotHeaderBytes, count: newest.1.payloadLength)
    else { return .corrupt }
    return .snapshot(
      RestartStateSnapshot(
        sequence: newest.1.sequence, driverFormat: newest.1.driverFormat, bytes: bytes))
  }

  /// Commit `payload` as the newest state. The older valid slot is never
  /// written before the new commit completes, so a crash cannot leave the
  /// object without the last validated state. `driverFormat` is opaque to the
  /// manager and belongs to the driver: it lets one driver version evolve its
  /// own recovery representation without confusing it with the package
  /// version rule that zeroes the object.
  public func commit(
    payload: [UInt8], driverFormat: UInt32
  ) -> Result<UInt64, RestartStateCommitFailure> {
    guard payload.count <= layout.payloadCapacity else {
      return .failure(
        .payloadTooLarge(capacity: layout.payloadCapacity, payloadBytes: payload.count))
    }
    if let failure = readRegionHeader() {
      switch failure {
      case .unformatted: return .failure(.unformatted)
      default: return .failure(.corruptRegion)
      }
    }

    let first = inspectSlot(layout.slot0Offset)
    let second = inspectSlot(layout.slot1Offset)
    var newestSequence: UInt64 = 0
    for inspection in [first, second] where inspection.sequence > newestSequence {
      newestSequence = inspection.sequence
    }
    guard newestSequence != UInt64.max else { return .failure(.sequenceExhausted) }
    let sequence = newestSequence &+ 1

    let writeSlot0: Bool
    if first.valid, second.valid {
      writeSlot0 = first.sequence < second.sequence
    } else if first.valid {
      writeSlot0 = false
    } else if second.valid {
      writeSlot0 = true
    } else {
      writeSlot0 = first.sequence <= second.sequence
    }
    let slotOffset = writeSlot0 ? layout.slot0Offset : layout.slot1Offset
    let payloadOffset = slotOffset + RestartStateLimits.slotHeaderBytes

    guard payload.isEmpty || backing.write(offset: payloadOffset, bytes: payload) else {
      return .failure(.backingWriteFailed)
    }
    let metadata = RestartStateFormat.slotMetadata(
      sequence: sequence, driverFormat: driverFormat, payload: payload)
    // Bytes 16...63 of the slot header are metadata. The sequence words at
    // bytes 0...15 remain the old or zero commit evidence until after flush.
    guard backing.write(offset: slotOffset + 16, bytes: metadata) else {
      return .failure(.backingWriteFailed)
    }
    guard backing.flushWrites() else { return .failure(.backingFlushFailed) }
    guard backing.write(offset: slotOffset, bytes: RestartStateFormat.commitWords(sequence: sequence))
    else { return .failure(.backingWriteFailed) }
    return .success(sequence)
  }
}
