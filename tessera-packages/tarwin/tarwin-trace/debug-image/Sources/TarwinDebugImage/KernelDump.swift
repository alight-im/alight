// §28.4 rule 3: the full kernel memory dump a debug image writes to the dump
// partition of the boot device through a polled writer (PolledStorage.swift).
//
// The partition holds one dump, in blocks of the device, little-endian:
//
//   block 0            header
//     0   u32 magic 54 4B 44 50 ("TKDP")     4   u16 version (2)
//     6   u8 state (D1: committed)           7   u8 architecture
//     8   u32 block bytes                    12  u32 extent count
//     16  u64 payload bytes                  24  u32 CRC-32 of the payload
//     28  u32 CRC-32 of the extent table     32  u64 kernel image base
//     40  u64 direct map base                48  u64 translation root
//     56  u64 Monotonic time of the dump     64  u32 CRC-32 of bytes 0 to 63
//   block 1...         extent table: (u64 physical base, u64 bytes) each
//   next block...      payload: the bytes of every extent, in table order
//
// The header is written last. Before anything else its block is cleared and
// flushed, so the partition never shows a dump that is half the previous one
// and half this one; a power cut or a failed write at any later point leaves
// a partition without a committed header. Extents are sorted, disjoint
// physical ranges the composition supplies; their contents are not
// interpreted.
public enum KernelDumpLayout {
  public static let magic: UInt32 = 0x5044_4B54
  public static let version: UInt16 = 2
  public static let committed: UInt8 = 0xd1
  public static let headerBytes: UInt64 = 68
  public static let entryBytes: UInt64 = 16
  public static let maxExtents: UInt64 = 4096
}

public struct DumpExtent: Sendable, Equatable {
  public let base: UInt64
  public let bytes: UInt64

  public init(base: UInt64, bytes: UInt64) {
    self.base = base
    self.bytes = bytes
  }
}

public enum DumpArchitecture: UInt8, Sendable {
  case aarch64 = 1
  case x64 = 2
  case rv64 = 3
}

/// What a debugger needs beside the memory itself to read a dump: where the
/// kernel image and the direct map were placed for this boot, and the root
/// of the kernel's translation.
public struct DumpContext: Sendable, Equatable {
  public var architecture: DumpArchitecture
  public var imageBase: UInt64
  public var directMapBase: UInt64
  public var translationRoot: UInt64
  public var monotonic: UInt64

  public init(
    architecture: DumpArchitecture, imageBase: UInt64, directMapBase: UInt64,
    translationRoot: UInt64, monotonic: UInt64
  ) {
    self.architecture = architecture
    self.imageBase = imageBase
    self.directMapBase = directMapBase
    self.translationRoot = translationRoot
    self.monotonic = monotonic
  }
}

public enum KernelDumpResult: Equatable, Sendable {
  case written
  /// Release images write no dump.
  case notDebugImage
  /// The extents are not a sorted, disjoint, bounded list.
  case invalidExtents
  /// The partition cannot hold the dump. Nothing was written.
  case tooSmall
  /// The composition could not map an extent. Nothing was written.
  case unreadable
  /// The device is not one the dump can be laid out on. Nothing was written.
  case unsupportedDevice
  /// A write or flush failed. The partition holds no committed dump.
  case deviceFailed
}

/// CRC-32 (ISO-HDLC, the polynomial of zlib and GPT) over a byte stream.
///
/// A dump is as large as memory, so the checksum is most of the writer's
/// own cost. Given 8 KiB for seven further tables it consumes eight bytes
/// a step (slicing by eight); without, one byte a step from the table it
/// carries. Both give the same value.
struct DumpChecksum: ~Copyable {
  /// Bytes of table memory `init(wide:)` takes.
  static let wideBytes: UInt64 = 8 * 256 * 4

  private var table = InlineArray<256, UInt32>(repeating: 0)
  private let wide: UnsafeMutablePointer<UInt32>?
  private(set) var state: UInt32 = 0xffff_ffff

  /// `wide`: `wideBytes` of memory aligned for a 32-bit word that stays
  /// untouched for the life of the checksum, or nil.
  init(wide memory: UnsafeMutableRawPointer? = nil) {
    var index = 0
    while index < 256 {
      var value = UInt32(index)
      var bit = 0
      while bit < 8 {
        value = value & 1 == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320
        bit += 1
      }
      table[index] = value
      index += 1
    }
    guard let memory else {
      wide = nil
      return
    }
    let tables = memory.bindMemory(to: UInt32.self, capacity: 8 * 256)
    index = 0
    while index < 256 {
      var value = table[index]
      tables[index] = value
      var slice = 1
      while slice < 8 {
        value = (value >> 8) ^ table[Int(value & 255)]
        tables[slice * 256 + index] = value
        slice += 1
      }
      index += 1
    }
    wide = tables
  }

  mutating func restart() { state = 0xffff_ffff }

  mutating func update(byte: UInt8) {
    state = table[Int((state ^ UInt32(byte)) & 255)] ^ (state >> 8)
  }

  mutating func update(_ bytes: UnsafeRawPointer, _ count: Int) {
    var value = state
    var index = 0
    if let wide {
      while count - index >= 8 {
        let word = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self))
        let low = UInt32(truncatingIfNeeded: word) ^ value
        let high = UInt32(truncatingIfNeeded: word >> 32)
        value =
          wide[7 * 256 + Int(low & 255)] ^ wide[6 * 256 + Int((low >> 8) & 255)]
          ^ wide[5 * 256 + Int((low >> 16) & 255)] ^ wide[4 * 256 + Int(low >> 24)]
          ^ wide[3 * 256 + Int(high & 255)] ^ wide[2 * 256 + Int((high >> 8) & 255)]
          ^ wide[256 + Int((high >> 16) & 255)] ^ wide[Int(high >> 24)]
        index += 8
      }
    }
    while index < count {
      let byte = bytes.load(fromByteOffset: index, as: UInt8.self)
      value = table[Int((value ^ UInt32(byte)) & 255)] ^ (value >> 8)
      index += 1
    }
    state = value
  }

  var value: UInt32 { state ^ 0xffff_ffff }
}

/// How much of a buffer of `bytes` to set aside, at its end, for the wide
/// checksum tables: whole blocks, and only from a buffer that keeps most of
/// itself for data. Zero when the buffer is too small.
func checksumReserve(buffer bytes: UInt64, blockBytes: UInt64) -> UInt64 {
  let reserve = (DumpChecksum.wideBytes + blockBytes - 1) / blockBytes * blockBytes
  return bytes >= 4 * reserve ? reserve : 0
}

/// Where a dump of these extents lies in blocks of `blockBytes`.
struct DumpPlan {
  var extents: UInt64 = 0
  var payloadBytes: UInt64 = 0
  var tableBlocks: UInt64 = 0
  var payloadBlocks: UInt64 = 0

  var payloadBlock: UInt64 { 1 + tableBlocks }
  var blocks: UInt64 { 1 + tableBlocks + payloadBlocks }

  /// Nil when the extents are not sorted, disjoint, nonempty and bounded.
  init?(blockBytes: UInt64, count: UInt64, extent: (UInt64) -> DumpExtent?) {
    guard validBlockBytes(blockBytes), count != 0, count <= KernelDumpLayout.maxExtents
    else { return nil }
    var total: UInt64 = 0
    var previousEnd: UInt64 = 0
    var index: UInt64 = 0
    while index < count {
      guard let item = extent(index), item.bytes != 0, item.base <= UInt64.max - item.bytes,
        index == 0 || item.base >= previousEnd, item.bytes <= UInt64.max - total
      else { return nil }
      total += item.bytes
      previousEnd = item.base + item.bytes
      index += 1
    }
    guard total <= UInt64.max - blockBytes else { return nil }
    extents = count
    payloadBytes = total
    tableBlocks = (count * KernelDumpLayout.entryBytes + blockBytes - 1) / blockBytes
    payloadBlocks = (total + blockBytes - 1) / blockBytes
    guard payloadBlocks <= UInt64.max - 1 - tableBlocks else { return nil }
  }
}

func encodeDumpHeader(
  _ block: UnsafeMutableRawPointer, blockBytes: UInt64, plan: borrowing DumpPlan,
  context: DumpContext, payloadCrc: UInt32, tableCrc: UInt32, checksum: inout DumpChecksum
) {
  block.initializeMemory(as: UInt8.self, repeating: 0, count: Int(blockBytes))
  storeWord32(block, 0, KernelDumpLayout.magic)
  storeWord16(block, 4, KernelDumpLayout.version)
  block.storeBytes(of: KernelDumpLayout.committed, toByteOffset: 6, as: UInt8.self)
  block.storeBytes(of: context.architecture.rawValue, toByteOffset: 7, as: UInt8.self)
  storeWord32(block, 8, UInt32(blockBytes))
  storeWord32(block, 12, UInt32(plan.extents))
  storeWord64(block, 16, plan.payloadBytes)
  storeWord32(block, 24, payloadCrc)
  storeWord32(block, 28, tableCrc)
  storeWord64(block, 32, context.imageBase)
  storeWord64(block, 40, context.directMapBase)
  storeWord64(block, 48, context.translationRoot)
  storeWord64(block, 56, context.monotonic)
  checksum.restart()
  checksum.update(block, 64)
  storeWord32(block, 64, checksum.value)
}

/// Write a full kernel memory dump of `extentCount` physical ranges to the
/// dump partition behind `device`.
///
/// `map` gives the address at which the kernel reads one whole extent (its
/// place in the direct map). Every extent is planned and mapped before the
/// first block is written, so a dump that cannot be laid out, mapped or held
/// by the partition leaves the partition as it was. Memory is copied through
/// the device's transfer buffer a whole buffer at a time; the device is
/// never given the address of the memory being dumped.
public func writeKernelDump<Device: PolledBlockDevice & ~Copyable>(
  debugImage: Bool, device: inout Device, context: DumpContext, extentCount: UInt64,
  extent: (UInt64) -> DumpExtent?, map: (DumpExtent) -> UnsafeRawPointer?
) -> KernelDumpResult {
  if !debugImage { return .notDebugImage }
  let blockBytes = device.blockBytes
  let transfer = device.transfer
  guard validBlockBytes(blockBytes), let buffer = transfer.baseAddress,
    UInt64(transfer.count) >= blockBytes, UInt64(transfer.count) % blockBytes == 0
  else { return .unsupportedDevice }
  // The end of the transfer buffer holds the checksum's tables when it can
  // spare them; no other memory is taken at a panic.
  let reserve = checksumReserve(buffer: UInt64(transfer.count), blockBytes: blockBytes)
  let room = UInt64(transfer.count) - reserve
  guard let plan = DumpPlan(blockBytes: blockBytes, count: extentCount, extent: extent)
  else { return .invalidExtents }
  if plan.blocks > device.blockCount { return .tooSmall }
  var index: UInt64 = 0
  while index < extentCount {
    guard let item = extent(index) else { return .invalidExtents }
    if map(item) == nil { return .unreadable }
    index += 1
  }

  // The previous dump stops being one before any of it is overwritten.
  buffer.initializeMemory(as: UInt8.self, repeating: 0, count: Int(blockBytes))
  guard device.write(block: 0, blocks: 1), device.flush() else { return .deviceFailed }

  var checksum = DumpChecksum(wide: reserve == 0 ? nil : buffer + Int(room))
  var stream = DumpStream(buffer: buffer, room: room, blockBytes: blockBytes)

  index = 0
  while index < extentCount {
    guard let item = extent(index) else { return .deviceFailed }
    // Entries never straddle two buffers: the buffer is whole blocks and an
    // entry's size divides a block.
    storeWord64(buffer, stream.fill, item.base)
    storeWord64(buffer, stream.fill + 8, item.bytes)
    checksum.update(buffer + Int(stream.fill), Int(KernelDumpLayout.entryBytes))
    stream.fill += KernelDumpLayout.entryBytes
    if stream.fill == room, !stream.drain(&device) { return .deviceFailed }
    index += 1
  }
  guard stream.drain(&device) else { return .deviceFailed }
  let tableCrc = checksum.value

  checksum.restart()
  index = 0
  while index < extentCount {
    guard let item = extent(index), let source = map(item) else { return .deviceFailed }
    var offset: UInt64 = 0
    while offset < item.bytes {
      let step = min(item.bytes - offset, room - stream.fill)
      (buffer + Int(stream.fill)).copyMemory(from: source + Int(offset), byteCount: Int(step))
      // The checksum is of the bytes handed to the device, not of memory
      // read a second time: memory of a stopped machine can still change
      // under a device that was mid-transfer when the kernel stopped.
      checksum.update(buffer + Int(stream.fill), Int(step))
      stream.fill += step
      offset += step
      if stream.fill == room, !stream.drain(&device) { return .deviceFailed }
    }
    index += 1
  }
  guard stream.drain(&device), device.flush() else { return .deviceFailed }
  let payloadCrc = checksum.value

  encodeDumpHeader(
    buffer, blockBytes: blockBytes, plan: plan, context: context, payloadCrc: payloadCrc,
    tableCrc: tableCrc, checksum: &checksum)
  guard device.write(block: 0, blocks: 1), device.flush() else { return .deviceFailed }
  return .written
}

/// The transfer buffer as it fills, and the next block of the partition.
struct DumpStream: ~Copyable {
  let buffer: UnsafeMutableRawPointer
  let room: UInt64
  let blockBytes: UInt64
  var block: UInt64 = 1
  var fill: UInt64 = 0

  init(buffer: UnsafeMutableRawPointer, room: UInt64, blockBytes: UInt64) {
    self.buffer = buffer
    self.room = room
    self.blockBytes = blockBytes
  }

  /// Hand the filled part of the buffer to the device, padded to a block.
  mutating func drain<Device: PolledBlockDevice & ~Copyable>(_ device: inout Device) -> Bool {
    if fill == 0 { return true }
    let blocks = (fill + blockBytes - 1) / blockBytes
    let padded = blocks * blockBytes
    if padded > fill {
      (buffer + Int(fill)).initializeMemory(as: UInt8.self, repeating: 0, count: Int(padded - fill))
    }
    guard device.write(block: block, blocks: blocks) else { return false }
    block += blocks
    fill = 0
    return true
  }
}

/// A committed dump as its header describes it.
public struct KernelDumpHeader: Sendable, Equatable {
  public let context: DumpContext
  public let blockBytes: UInt64
  public let extentCount: UInt64
  public let payloadBytes: UInt64
  /// First block of the payload within the partition.
  public let payloadBlock: UInt64
  let payloadCrc: UInt32
  let tableCrc: UInt32
}

/// Read the header of the dump in a partition of `blockCount` blocks of
/// `blockBytes`. `read` fills `buffer` (at least one block) with whole
/// blocks of the partition. Nil when the partition holds no committed dump
/// whose layout fits it; the table and payload are checked by
/// `verifyKernelDump`.
public func readKernelDumpHeader(
  blockBytes: UInt64, blockCount: UInt64, buffer: UnsafeMutableRawBufferPointer,
  read: (_ block: UInt64, _ blocks: UInt64) -> Bool
) -> KernelDumpHeader? {
  guard validBlockBytes(blockBytes), let base = buffer.baseAddress,
    UInt64(buffer.count) >= blockBytes, blockCount != 0, read(0, 1)
  else { return nil }
  let block = UnsafeRawPointer(base)
  var checksum = DumpChecksum()
  checksum.update(block, 64)
  guard loadWord32(block, 0) == KernelDumpLayout.magic,
    UInt16(littleEndian: block.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
      == KernelDumpLayout.version,
    block.load(fromByteOffset: 6, as: UInt8.self) == KernelDumpLayout.committed,
    let architecture = DumpArchitecture(rawValue: block.load(fromByteOffset: 7, as: UInt8.self)),
    UInt64(loadWord32(block, 8)) == blockBytes, loadWord32(block, 64) == checksum.value
  else { return nil }
  let count = UInt64(loadWord32(block, 12))
  let payloadBytes = loadWord64(block, 16)
  guard count != 0, count <= KernelDumpLayout.maxExtents, payloadBytes != 0,
    payloadBytes <= UInt64.max - blockBytes
  else { return nil }
  let tableBlocks = (count * KernelDumpLayout.entryBytes + blockBytes - 1) / blockBytes
  let payloadBlocks = (payloadBytes + blockBytes - 1) / blockBytes
  guard payloadBlocks <= blockCount, 1 + tableBlocks <= blockCount - payloadBlocks
  else { return nil }
  return KernelDumpHeader(
    context: DumpContext(
      architecture: architecture, imageBase: loadWord64(block, 32),
      directMapBase: loadWord64(block, 40), translationRoot: loadWord64(block, 48),
      monotonic: loadWord64(block, 56)),
    blockBytes: blockBytes, extentCount: count, payloadBytes: payloadBytes,
    payloadBlock: 1 + tableBlocks, payloadCrc: loadWord32(block, 24),
    tableCrc: loadWord32(block, 28))
}

/// One extent of a committed dump: its physical range and where its bytes
/// start, in bytes from the payload's first block.
public func kernelDumpExtent(
  _ header: KernelDumpHeader, index: UInt64, buffer: UnsafeMutableRawBufferPointer,
  read: (_ block: UInt64, _ blocks: UInt64) -> Bool
) -> DumpExtent? {
  guard index < header.extentCount, let base = buffer.baseAddress,
    UInt64(buffer.count) >= header.blockBytes
  else { return nil }
  let at = index * KernelDumpLayout.entryBytes
  guard read(1 + at / header.blockBytes, 1) else { return nil }
  let offset = at % header.blockBytes
  return DumpExtent(
    base: loadWord64(UnsafeRawPointer(base), offset),
    bytes: loadWord64(UnsafeRawPointer(base), offset + 8))
}

/// Check a committed dump whole: the extent table is the sorted, disjoint
/// list the header counts and sums, and every payload byte is the one the
/// kernel wrote. A dump is evidence; a header alone does not prove the
/// stored memory is intact. Reads as many blocks at a time as `buffer`
/// holds.
public func verifyKernelDump(
  _ header: KernelDumpHeader, buffer: UnsafeMutableRawBufferPointer,
  read: (_ block: UInt64, _ blocks: UInt64) -> Bool
) -> Bool {
  let blockBytes = header.blockBytes
  guard let base = buffer.baseAddress, UInt64(buffer.count) >= blockBytes else { return false }
  let source = UnsafeRawPointer(base)
  let whole = UInt64(buffer.count) / blockBytes * blockBytes
  let reserve = checksumReserve(buffer: whole, blockBytes: blockBytes)
  let room = (whole - reserve) / blockBytes

  var checksum = DumpChecksum(wide: reserve == 0 ? nil : base + Int(whole - reserve))
  var total: UInt64 = 0
  var previousEnd: UInt64 = 0
  var first = true
  var block: UInt64 = 1
  var left = header.extentCount * KernelDumpLayout.entryBytes
  while left != 0 {
    let blocks = min(room, (left + blockBytes - 1) / blockBytes)
    guard read(block, blocks) else { return false }
    let step = min(left, blocks * blockBytes)
    var offset: UInt64 = 0
    while offset < step {
      let extentBase = loadWord64(source, offset)
      let extentBytes = loadWord64(source, offset + 8)
      guard extentBytes != 0, extentBase <= UInt64.max - extentBytes,
        first || extentBase >= previousEnd, extentBytes <= UInt64.max - total
      else { return false }
      total += extentBytes
      previousEnd = extentBase + extentBytes
      first = false
      offset += KernelDumpLayout.entryBytes
    }
    checksum.update(source, Int(step))
    block += blocks
    left -= step
  }
  guard total == header.payloadBytes, checksum.value == header.tableCrc else { return false }

  checksum.restart()
  block = header.payloadBlock
  left = header.payloadBytes
  while left != 0 {
    let blocks = min(room, (left + blockBytes - 1) / blockBytes)
    guard read(block, blocks) else { return false }
    let step = min(left, blocks * blockBytes)
    checksum.update(source, Int(step))
    block += blocks
    left -= step
  }
  return checksum.value == header.payloadCrc
}

/// A committed kernel dump validated whole through a byte accessor.
/// `bytes` is the exact committed image length: the header, table and
/// payload blocks, without whatever unused blocks the partition may hold
/// after them.
public struct KernelDumpEvidence: Sendable, Equatable {
  public let header: KernelDumpHeader
  public let bytes: UInt64
}

/// Validate one committed dump in a byte string of at least `capacity`
/// accessible bytes, returning its exact committed length. This is the
/// streaming form of `readKernelDumpHeader` and `verifyKernelDump` for a
/// caller whose evidence is a byte range rather than a block device: the
/// header, sorted disjoint extent table, table checksum, payload size and
/// every payload byte must prove whole before the answer is evidence. Bytes
/// beyond the committed image do not belong to the dump and are ignored.
public func validateKernelDumpEvidence(
  capacity: UInt64, byte: (UInt64) -> UInt8?
) -> KernelDumpEvidence? {
  func word16(_ offset: UInt64) -> UInt16? {
    var value: UInt16 = 0
    var index: UInt64 = 0
    while index < 2 {
      guard let next = byte(offset + index) else { return nil }
      value |= UInt16(next) << UInt16(index * 8)
      index += 1
    }
    return value
  }
  func word32(_ offset: UInt64) -> UInt32? {
    var value: UInt32 = 0
    var index: UInt64 = 0
    while index < 4 {
      guard let next = byte(offset + index) else { return nil }
      value |= UInt32(next) << UInt32(index * 8)
      index += 1
    }
    return value
  }
  func word64(_ offset: UInt64) -> UInt64? {
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < 8 {
      guard let next = byte(offset + index) else { return nil }
      value |= UInt64(next) << (index * 8)
      index += 1
    }
    return value
  }

  guard capacity >= 512, let magic = word32(0), magic == KernelDumpLayout.magic,
    let version = word16(4), version == KernelDumpLayout.version,
    let state = byte(6), state == KernelDumpLayout.committed,
    let architectureByte = byte(7),
    let architecture = DumpArchitecture(rawValue: architectureByte),
    let blockBytes32 = word32(8)
  else { return nil }
  let blockBytes = UInt64(blockBytes32)
  guard validBlockBytes(blockBytes), blockBytes <= capacity,
    let count32 = word32(12), let payloadBytes = word64(16),
    let payloadCrc = word32(24), let tableCrc = word32(28),
    let imageBase = word64(32), let directMapBase = word64(40),
    let translationRoot = word64(48), let monotonic = word64(56),
    let headerCrc = word32(64)
  else { return nil }
  let count = UInt64(count32)
  guard count != 0, count <= KernelDumpLayout.maxExtents, payloadBytes != 0,
    payloadBytes <= UInt64.max - blockBytes
  else { return nil }

  let tableBytes = count * KernelDumpLayout.entryBytes
  let tableBlocks = (tableBytes + blockBytes - 1) / blockBytes
  let payloadBlocks = (payloadBytes + blockBytes - 1) / blockBytes
  let (usedBlocks, blockOverflow) = (1 + tableBlocks).addingReportingOverflow(payloadBlocks)
  let (usedBytes, byteOverflow) = usedBlocks.multipliedReportingOverflow(by: blockBytes)
  guard !blockOverflow, !byteOverflow, usedBytes <= capacity else { return nil }

  var checksum = DumpChecksum()
  var offset: UInt64 = 0
  while offset < 64 {
    guard let next = byte(offset) else { return nil }
    checksum.update(byte: next)
    offset += 1
  }
  guard checksum.value == headerCrc else { return nil }

  checksum.restart()
  var total: UInt64 = 0
  var previousEnd: UInt64 = 0
  var first = true
  var extentIndex: UInt64 = 0
  while extentIndex < count {
    let at = blockBytes + extentIndex * KernelDumpLayout.entryBytes
    var extentBase: UInt64 = 0
    var extentBytes: UInt64 = 0
    offset = 0
    while offset < KernelDumpLayout.entryBytes {
      guard let next = byte(at + offset) else { return nil }
      checksum.update(byte: next)
      if offset < 8 {
        extentBase |= UInt64(next) << (offset * 8)
      } else {
        extentBytes |= UInt64(next) << ((offset - 8) * 8)
      }
      offset += 1
    }
    guard extentBytes != 0, extentBase <= UInt64.max - extentBytes,
      first || extentBase >= previousEnd, extentBytes <= UInt64.max - total
    else { return nil }
    total += extentBytes
    previousEnd = extentBase + extentBytes
    first = false
    extentIndex += 1
  }
  guard total == payloadBytes, checksum.value == tableCrc else { return nil }

  let payloadBlock = 1 + tableBlocks
  let payloadStart = payloadBlock * blockBytes
  checksum.restart()
  offset = 0
  while offset < payloadBytes {
    guard let next = byte(payloadStart + offset) else { return nil }
    checksum.update(byte: next)
    offset += 1
  }
  guard checksum.value == payloadCrc else { return nil }

  return KernelDumpEvidence(
    header: KernelDumpHeader(
      context: DumpContext(
        architecture: architecture, imageBase: imageBase, directMapBase: directMapBase,
        translationRoot: translationRoot, monotonic: monotonic),
      blockBytes: blockBytes, extentCount: count, payloadBytes: payloadBytes,
      payloadBlock: payloadBlock, payloadCrc: payloadCrc, tableCrc: tableCrc),
    bytes: usedBytes)
}
