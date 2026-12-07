#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TarwinBlockWire

/// Zone conditions kept by the hosted zoned-device model. They follow the
/// active part of the zoned-block state machine: finishing is the command
/// that makes a zone full, while reset returns it to empty. There is no
/// offline or read-only zone state in this file-backed device.
public enum HostedZoneCondition: UInt32, Sendable {
  case empty = 0
  case implicitOpen = 1
  case explicitOpen = 2
  case closed = 3
  case full = 4
}

/// One zone's stable control state. `writePointer` is in blocks relative to
/// the zone's first block and is exactly the next LBA offset a sequential
/// write may use.
public struct HostedZoneState: Equatable, Sendable {
  public let condition: HostedZoneCondition
  public let writePointer: UInt64

  public init(condition: HostedZoneCondition, writePointer: UInt64) {
    self.condition = condition
    self.writePointer = writePointer
  }
}

/// One persistent record's mutable representation.
struct HostedZoneRecord {
  var condition: HostedZoneCondition
  var writePointer: UInt64
  var generation: UInt64
  /// Scheduler identity and original epoch of the write-like operation that
  /// last advanced this zone's pointer. A replay carries the same request ID
  /// under a different epoch. Keeping both persistent lets the device admit
  /// exactly that replay without mistaking a later same-address write — or a
  /// coincidentally identical ID in a fresh kernel epoch — for one.
  var writeID: UInt64
  var writeEpoch: UInt64
}

/// The `<image>.zones` sidecar. Zone state is control-plane device state,
/// not guest data, so it does not occupy blocks of the raw image. Every zone
/// has two independent 64-byte copies. A mutation writes the copy selected
/// by the new generation's low bit and syncs it before the operation is
/// acknowledged; a power loss can tear at most that copy, while the other
/// still carries the previous acknowledged state. Open chooses the newest
/// copy whose magic, version, identity, CRC and trailing zero padding all
/// validate and fails closed if neither copy of a zone does.
///
/// Header block layout, little endian:
/// - 0: magic u32 `TBZ1`, format version u32 2
/// - 8: blocks per zone u64, zone count u64
/// - 24: zone model u32 (`BlockZoneModel`); CRC-32 of bytes [0, 28) at 28;
///   the rest of the block is zero
///
/// Version 1 headers predate the explicit model and mean `hostManaged`. They
/// have their CRC over bytes [0, 24) and zero padding from byte 28. Version
/// 2 is written for new images so reopening cannot silently turn a
/// conventional-write-capable host-aware image into a host-managed one.
///
/// Record layout, 64 bytes, little endian:
/// - 0: magic u32 `TBZR`, format version u32 1
/// - 8: zone number u64, generation u64
/// - 24: write pointer in zone-relative blocks u64
/// - 32: condition u32, reserved zero u32
/// - 40: last write request ID u64, original epoch u64
/// - 56: CRC-32 of bytes [0, 56); bytes [60, 64) are zero
enum HostedZoneMetadata {
  static let magic: UInt32 = 0x315A_4254
  static let recordMagic: UInt32 = 0x525A_4254
  static let headerVersion: UInt32 = 2
  static let recordVersion: UInt32 = 1
  static let headerBytes = 4096
  static let recordBytes = 64
  static let recordStride = 128

  static func path(forImage image: String) -> String { image + ".zones" }

  static func count(blocks: UInt64, zoneBlocks: UInt64) -> UInt64? {
    guard zoneBlocks != 0 else { return nil }
    let (rounded, overflow) = blocks.addingReportingOverflow(zoneBlocks - 1)
    guard !overflow else { return nil }
    return rounded / zoneBlocks
  }

  static func recordOffset(_ zone: UInt64, copy: Int) -> off_t {
    off_t(UInt64(headerBytes) + zone * UInt64(recordStride) + UInt64(copy) * UInt64(recordBytes))
  }

  private static func store32(_ buffer: UnsafeMutableRawBufferPointer, _ at: Int, _ value: UInt32) {
    for byte in 0..<4 { buffer[at + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }

  private static func store64(_ buffer: UnsafeMutableRawBufferPointer, _ at: Int, _ value: UInt64) {
    for byte in 0..<8 { buffer[at + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }

  private static func load32(_ buffer: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
    var value: UInt32 = 0
    for byte in 0..<4 { value |= UInt32(buffer[at + byte]) << UInt32(byte * 8) }
    return value
  }

  private static func load64(_ buffer: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(buffer[at + byte]) << UInt64(byte * 8) }
    return value
  }

  static func writeHeader(
    into block: UnsafeMutableRawBufferPointer, zoneBlocks: UInt64, count: UInt64,
    model: BlockZoneModel
  ) {
    if let base = block.baseAddress { memset(base, 0, block.count) }
    store32(block, 0, magic)
    store32(block, 4, headerVersion)
    store64(block, 8, zoneBlocks)
    store64(block, 16, count)
    store32(block, 24, model.rawValue)
    store32(
      block, 28,
      HostedCRC32.checksum(UnsafeRawBufferPointer(start: block.baseAddress, count: 28)))
  }

  static func readHeader(
    _ block: UnsafeRawBufferPointer
  ) -> (zoneBlocks: UInt64, count: UInt64, model: BlockZoneModel)? {
    guard block.count >= headerBytes, load32(block, 0) == magic else { return nil }
    let version = load32(block, 4)
    let model: BlockZoneModel
    if version == 1 {
      guard load32(block, 24) == HostedCRC32.checksum(
        UnsafeRawBufferPointer(start: block.baseAddress, count: 24))
      else { return nil }
      for index in 28..<headerBytes where block[index] != 0 { return nil }
      model = .hostManaged
    } else if version == headerVersion {
      guard load32(block, 28) == HostedCRC32.checksum(
        UnsafeRawBufferPointer(start: block.baseAddress, count: 28)),
        let decoded = BlockZoneModel(rawValue: load32(block, 24)),
        decoded == .hostManaged || decoded == .hostAware
      else { return nil }
      for index in 32..<headerBytes where block[index] != 0 { return nil }
      model = decoded
    } else {
      return nil
    }
    let zoneBlocks = load64(block, 8)
    let count = load64(block, 16)
    guard zoneBlocks != 0, count != 0 else { return nil }
    return (zoneBlocks, count, model)
  }

  static func writeRecord(
    into record: UnsafeMutableRawBufferPointer, zone: UInt64, value: HostedZoneRecord
  ) {
    if let base = record.baseAddress { memset(base, 0, record.count) }
    store32(record, 0, recordMagic)
    store32(record, 4, recordVersion)
    store64(record, 8, zone)
    store64(record, 16, value.generation)
    store64(record, 24, value.writePointer)
    store32(record, 32, value.condition.rawValue)
    store32(record, 36, 0)
    store64(record, 40, value.writeID)
    store64(record, 48, value.writeEpoch)
    store32(
      record, 56,
      HostedCRC32.checksum(UnsafeRawBufferPointer(start: record.baseAddress, count: 56)))
  }

  static func readRecord(
    _ record: UnsafeRawBufferPointer, zone: UInt64, zoneLength: UInt64
  ) -> HostedZoneRecord? {
    guard record.count >= recordBytes, load32(record, 0) == recordMagic,
      load32(record, 4) == recordVersion, load64(record, 8) == zone,
      load32(record, 36) == 0,
      load32(record, 56) == HostedCRC32.checksum(
        UnsafeRawBufferPointer(start: record.baseAddress, count: 56))
    else { return nil }
    for index in 60..<recordBytes where record[index] != 0 { return nil }
    guard let condition = HostedZoneCondition(rawValue: load32(record, 32)) else { return nil }
    let writePointer = load64(record, 24)
    guard writePointer <= zoneLength else { return nil }
    return HostedZoneRecord(
      condition: condition, writePointer: writePointer, generation: load64(record, 16),
      writeID: load64(record, 40), writeEpoch: load64(record, 48))
  }
}
