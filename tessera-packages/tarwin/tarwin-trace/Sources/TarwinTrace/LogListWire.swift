// §28.1 and Ember §6.4: the canonical train-private bytes of one kernel log
// list as the trace service sends it to the kernel. The subsystem is in the
// list because a list entry names a subsystem/category/level triple; this
// wire is accepted only for `tessera.kernel`. All integer fields are little
// endian:
//
//   0     bytes 54 4B 4C 4C ("TKLL"), u8 version 1, u8 zero
//   6     u16 entry count (0 to 4,096)
//   8     the fourteen bytes of "tessera.kernel"
//   22    ten zero bytes
//   32    count entries of four bytes: category, level, action, zero
//
// The first entry naming one category/level pair decides it; an unlisted pair
// is disabled. Anything outside this exact spelling is no list.
public enum KernelLogListWireLayout {
  public static let version: UInt8 = 1
  public static let headerBytes: UInt64 = 32
  public static let entryBytes: UInt64 = 4

  public static func byteCount(entries: UInt64) -> UInt64? {
    guard entries <= KernelLogListLimits.maximumEntries else { return nil }
    return headerBytes + entries * entryBytes
  }

  static func validHeaderMagic(_ byte: (UInt64) -> UInt8) -> Bool {
    byte(0) == 84 && byte(1) == 75 && byte(2) == 76 && byte(3) == 76
  }
}

private func kernelLogListWireEntry(
  _ index: UInt64, byte: (UInt64) -> UInt8
) -> KernelLogListEntry? {
  let at = KernelLogListWireLayout.headerBytes + index * KernelLogListWireLayout.entryBytes
  guard let category = KernelCategory(rawValue: byte(at)),
    let level = KernelLogLevel(rawValue: byte(at + 1)),
    let action = KernelLogListAction(rawValue: byte(at + 2)),
    byte(at + 3) == 0
  else { return nil }
  return KernelLogListEntry(category: category, level: level, action: action)
}

/// Compile exactly one canonical wire log list into the fixed hot-path filter.
/// The byte accessor addresses input the caller has already copied into fixed
/// immutable storage; it must read the same bytes throughout compilation.
/// Nil for a wrong length, subsystem, version, reserved byte, category, level,
/// action or entry count; a malformed list is refused whole and installs nothing.
public func parseKernelLogListWire(
  length: UInt64, byte: (UInt64) -> UInt8
) -> KernelLogFilter? {
  guard length >= KernelLogListWireLayout.headerBytes,
    KernelLogListWireLayout.validHeaderMagic(byte),
    byte(4) == KernelLogListWireLayout.version, byte(5) == 0
  else { return nil }
  let count = UInt64(byte(6)) | UInt64(byte(7)) << 8
  guard length == KernelLogListWireLayout.headerBytes + count * KernelLogListWireLayout.entryBytes
  else { return nil }
  var index: UInt64 = 22
  while index < KernelLogListWireLayout.headerBytes {
    guard byte(index) == 0 else { return nil }
    index += 1
  }
  index = 0
  while index < count {
    guard kernelLogListWireEntry(index, byte: byte) != nil else { return nil }
    index += 1
  }
  return KernelLogFilter(
    subsystemByteCount: KernelLogSubsystem.byteCount,
    subsystemByte: { byte(8 + $0) },
    entryCount: count,
    entry: { kernelLogListWireEntryAgain($0, byte: byte) })
}

// The entries were validated above before filter compilation. The immutable-input
// contract above makes this second read the same bytes.
private func kernelLogListWireEntryAgain(
  _ index: UInt64, byte: (UInt64) -> UInt8
) -> KernelLogListEntry? {
  kernelLogListWireEntry(index, byte: byte)
}

/// Emit the canonical wire form of a log list. False without writing a
/// complete list when the count, one entry or one output write is invalid; the
/// caller must not expose a partial output buffer as a list.
public func encodeKernelLogListWire(
  entryCount: UInt64, entry: (UInt64) -> KernelLogListEntry?,
  write: (UInt64, UInt8) -> Bool
) -> Bool {
  guard KernelLogListWireLayout.byteCount(entries: entryCount) != nil else { return false }
  func put(_ index: UInt64, _ value: UInt8) -> Bool { write(index, value) }
  guard put(0, 84), put(1, 75), put(2, 76), put(3, 76),
    put(4, KernelLogListWireLayout.version), put(5, 0),
    put(6, UInt8(entryCount & 255)), put(7, UInt8((entryCount >> 8) & 255))
  else { return false }
  var index: UInt64 = 0
  while index < KernelLogSubsystem.byteCount {
    guard put(8 + index, KernelLogSubsystem.byte(index)) else { return false }
    index += 1
  }
  index = 22
  while index < KernelLogListWireLayout.headerBytes {
    guard put(index, 0) else { return false }
    index += 1
  }
  index = 0
  while index < entryCount {
    guard let rule = entry(index) else { return false }
    let at = KernelLogListWireLayout.headerBytes + index * KernelLogListWireLayout.entryBytes
    guard put(at, rule.category.rawValue), put(at + 1, rule.level.rawValue),
      put(at + 2, rule.action.rawValue), put(at + 3, 0)
    else { return false }
    index += 1
  }
  return true
}
