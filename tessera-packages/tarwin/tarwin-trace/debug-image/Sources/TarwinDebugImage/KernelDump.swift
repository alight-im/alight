// §28.4 debug-image polled storage dump. The dump partition format is private
// to the train and commit-last: power loss before the final byte cannot be
// mistaken for a completed dump. Extents are sorted, disjoint physical
// memory ranges supplied by the kernel composition; user memory contents are
// not interpreted here.
public enum KernelDumpLayout {
  public static let tableBase: UInt64 = 32
  public static let entryBytes: UInt64 = 16
  public static let maxExtents: UInt64 = 4096
  public static let committed: UInt8 = 0xd1
}

public struct DumpExtent: Sendable {
  public let base: UInt64
  public let bytes: UInt64

  public init(base: UInt64, bytes: UInt64) {
    self.base = base
    self.bytes = bytes
  }
}

func dumpCrcByte(_ initial: UInt32, _ byte: UInt8) -> UInt32 {
  var value = initial ^ UInt32(byte)
  var index: UInt64 = 0
  while index < 8 {
    value = (value & 1) == 0 ? value >> 1 : (value >> 1) ^ 0xedb8_8320
    index += 1
  }
  return value
}

func dumpLittleEndian(_ value: UInt64, _ index: UInt64) -> UInt8 {
  return UInt8((value >> (index * 8)) & 255)
}

func writeDumpInteger(
  _ at: UInt64, _ value: UInt64, _ bytes: UInt64, _ write: (UInt64, UInt8) -> Void
) {
  var index: UInt64 = 0
  while index < bytes {
    write(at + index, dumpLittleEndian(value, index))
    index += 1
  }
}

func readDumpInteger(_ at: UInt64, _ bytes: UInt64, _ read: (UInt64) -> UInt8) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < bytes {
    value |= UInt64(read(at + index)) << (index * 8)
    index += 1
  }
  return value
}

// Returns the payload byte count, or zero when the extents cannot be dumped as
// one sorted, disjoint, bounded image. Also returns the first payload offset
// through payloadOffset.
func planDump(
  _ count: UInt64, _ extent: (UInt64) -> DumpExtent?, _ payloadOffset: inout UInt64
) -> UInt64 {
  payloadOffset = 0
  if count == 0 || count > KernelDumpLayout.maxExtents { return 0 }
  if count > (0xffff_ffff_ffff_ffff - KernelDumpLayout.tableBase) / KernelDumpLayout.entryBytes {
    return 0
  }
  let start = KernelDumpLayout.tableBase + count * KernelDumpLayout.entryBytes
  var total: UInt64 = 0
  var previousEnd: UInt64 = 0
  var index: UInt64 = 0
  while index < count {
    guard let item = extent(index), item.bytes != 0 else { return 0 }
    if item.base > 0xffff_ffff_ffff_ffff - item.bytes { return 0 }
    let end = item.base + item.bytes
    if index != 0 && item.base < previousEnd { return 0 }
    if item.bytes > 0xffff_ffff_ffff_ffff - total { return 0 }
    total += item.bytes
    previousEnd = end
    index += 1
  }
  payloadOffset = start
  return total
}

// write and flush are the polled, synchronous storage operations. readMemory is
// a frozen kernel-memory accessor. The writer preflights capacity and writes no
// byte when the whole payload cannot fit; it never emits a partial valid dump.
public func writeKernelDump(
  debugImage: Bool, capacity: UInt64, extentCount: UInt64,
  extent: (UInt64) -> DumpExtent?, readMemory: (UInt64, UInt64) -> UInt8,
  write: (UInt64, UInt8) -> Void, flush: () -> Void
) -> Bool {
  var payloadOffset: UInt64 = 0
  let payloadBytes = planDump(extentCount, extent, &payloadOffset)
  if !debugImage || payloadBytes == 0 || payloadOffset > capacity
    || payloadBytes > capacity - payloadOffset
  {
    return false
  }

  write(0, 0)
  flush()
  write(1, 1)
  write(2, 0)
  write(3, 0)
  writeDumpInteger(4, extentCount, 4, write)
  writeDumpInteger(8, payloadBytes, 8, write)
  writeDumpInteger(16, 0, 4, write)
  writeDumpInteger(20, 0, 4, write)
  writeDumpInteger(24, 0, 8, write)
  var index: UInt64 = 0
  while index < extentCount {
    guard let item = extent(index) else { return false }
    let at = KernelDumpLayout.tableBase + index * KernelDumpLayout.entryBytes
    writeDumpInteger(at, item.base, 8, write)
    writeDumpInteger(at + 8, item.bytes, 8, write)
    index += 1
  }
  flush()

  var crc: UInt32 = 0xffff_ffff
  var output = payloadOffset
  index = 0
  while index < extentCount {
    guard let item = extent(index) else { return false }
    var offset: UInt64 = 0
    while offset < item.bytes {
      let byte = readMemory(item.base, offset)
      write(output, byte)
      crc = dumpCrcByte(crc, byte)
      output += 1
      offset += 1
    }
    index += 1
  }
  writeDumpInteger(16, UInt64(crc ^ 0xffff_ffff), 4, write)
  flush()
  write(0, KernelDumpLayout.committed)
  flush()
  return true
}

// Validates commit, shape, ordering and payload CRC. Returns the payload size;
// zero means no valid dump. Validation deliberately rereads every payload byte:
// a dump is evidence, and a header alone is not proof the stored memory image is intact.
public func validKernelDumpBytes(
  _ capacity: UInt64, _ read: (UInt64) -> UInt8
) -> UInt64 {
  if capacity < KernelDumpLayout.tableBase || read(0) != KernelDumpLayout.committed
    || read(1) != 1 || read(2) != 0 || read(3) != 0
  {
    return 0
  }
  let count = readDumpInteger(4, 4, read)
  let payloadBytes = readDumpInteger(8, 8, read)
  let expected = UInt32(truncatingIfNeeded: readDumpInteger(16, 4, read))
  if readDumpInteger(20, 4, read) != 0 || readDumpInteger(24, 8, read) != 0 { return 0 }
  var payloadOffset: UInt64 = 0
  let planned = planDump(
    count,
    { index in
      let at = KernelDumpLayout.tableBase + index * KernelDumpLayout.entryBytes
      return DumpExtent(
        base: readDumpInteger(at, 8, read), bytes: readDumpInteger(at + 8, 8, read))
    },
    &payloadOffset)
  if planned == 0 || planned != payloadBytes || payloadOffset > capacity
    || payloadBytes > capacity - payloadOffset
  {
    return 0
  }
  var crc: UInt32 = 0xffff_ffff
  var offset: UInt64 = 0
  while offset < payloadBytes {
    crc = dumpCrcByte(crc, read(payloadOffset + offset))
    offset += 1
  }
  return crc ^ 0xffff_ffff == expected ? payloadBytes : 0
}
