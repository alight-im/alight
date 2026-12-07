/// The x64 task-state I/O permission bitmap (Tarwin §19.2's x64 port-facing
/// machine evidence). I/O ports are not memory-mapped and are not controlled
/// by page permissions. In long mode the processor consults the current TSS's
/// I/O permission bitmap for a user-mode port access when IOPL does not already
/// permit it: a clear bit permits the port and a set bit refuses it with #GP.
///
/// Tarwin supports exactly two TSS shapes at this layer. A 104-byte TSS whose
/// descriptor limit is 103 has no bitmap and therefore permits no user port.
/// A complete TSS has the architectural 8,192 permission bytes immediately
/// after those 104 bytes, followed by the required all-ones terminator byte;
/// its descriptor limit is 8,296. Partial bitmaps are deliberately not
/// serialized here: multi-byte port accesses at a truncation edge have edge
/// semantics no driver policy should depend on, and refusing them is the
/// composition-visible behavior of an absent bit.
///
/// Port ownership and per-thread permission policy remain composition work;
/// the thread-switch publication of a thread's bitmap into the CPU's task-state
/// segment is `IOPortSwitch.swift`, and the impossibility of an IOPL bypass is
/// proved at user resume by `X64TrapFrame.canResumeUser`. These operations
/// only serialize, validate, mutate and copy the architecture's exact bitmap
/// without allocation.
public enum X64IOPermissionLayout {
  /// Bytes of the architecturally required long-mode TSS before the bitmap.
  public static let tssBytes = 104
  /// Tarwin's fixed I/O-map base: the first byte after the base TSS.
  public static let ioMapBase: UInt16 = 104
  /// There are exactly 65,536 architectural ports, one bit each.
  public static let portCount: UInt32 = 65_536
  /// Permission bits without the terminator: 65,536 / 8.
  public static let bitmapBytes = 8_192
  /// The architecture requires one all-ones byte after the permission bits.
  public static let terminatorBytes = 1
  /// Bytes that must be writable for a complete bitmap image.
  public static let totalBitmapBytes = bitmapBytes + terminatorBytes
  /// Bytes from the start of the TSS through the bitmap terminator.
  public static let tssBytesWithBitmap = tssBytes + totalBitmapBytes
  /// Descriptor limit of a TSS whose I/O map base is outside the segment.
  public static let tssLimitWithoutBitmap: UInt32 = 103
  /// Descriptor limit of a TSS containing the complete bitmap and terminator.
  public static let tssLimitWithBitmap: UInt32 = UInt32(tssBytesWithBitmap - 1)

  /// The only two TSS descriptor limits this architecture layer composes.
  @_semantics("tarwin.context.any")
  public static func descriptorLimit(ioPermissions: Bool) -> UInt32 {
    ioPermissions ? tssLimitWithBitmap : tssLimitWithoutBitmap
  }

  /// The bitmap byte and bit mask of one port. UInt16 already proves the
  /// architectural 0...65,535 port range, so this operation cannot fail.
  @_semantics("tarwin.context.any")
  public static func byteAndMask(port: UInt16) -> (byte: Int, mask: UInt8) {
    (Int(port) >> 3, UInt8(1) << UInt8(port & 7))
  }
}

// Invariant: Every raw-memory operation in this file is preceded by a count
// guard for the exact complete-bitmap shape (8,193 bytes) or the complete TSS
// shape (at least 8,297 bytes), a non-nil base, and pointer arithmetic capped
// by those counts. Loads and stores use `loadUnaligned`/`storeBytes`, which
// make no alignment demand. No pointer escapes its caller-owned buffer.

/// Whether the bitmap's required terminator byte is intact.
@_semantics("tarwin.context.any")
private func x64IOPermissionTerminatorSet(_ base: UnsafeRawPointer) -> Bool {
  unsafe base.loadUnaligned(
    fromByteOffset: X64IOPermissionLayout.bitmapBytes, as: UInt8.self) == 0xff
}

/// Initialize a complete bitmap to the fail-closed state: every port refused.
/// The terminator is also 0xff. Returns false without a partial write when the
/// caller's storage is not exactly the bitmap image shape.
@_semantics("tarwin.context.any")
public func x64InitializeIOPermissionBitmap(
  into bitmap: UnsafeMutableRawBufferPointer
) -> Bool {
  guard bitmap.count == X64IOPermissionLayout.totalBitmapBytes,
    let base = bitmap.baseAddress
  else { return false }
  var offset = 0
  while offset < X64IOPermissionLayout.bitmapBytes {
    unsafe base.storeBytes(of: UInt64.max, toByteOffset: offset, as: UInt64.self)
    offset += 8
  }
  unsafe base.storeBytes(
    of: UInt8.max, toByteOffset: X64IOPermissionLayout.bitmapBytes, as: UInt8.self)
  return true
}

/// Set one port's permission. `allowed == true` clears the architectural
/// permission bit; `false` sets it and makes the port refuse with #GP. A
/// bitmap whose terminator has been corrupted is malformed and is not
/// partially mutated.
@_semantics("tarwin.context.any")
public func x64SetIOPortPermission(
  in bitmap: UnsafeMutableRawBufferPointer,
  port: UInt16,
  allowed: Bool
) -> Bool {
  unsafe x64SetIOPortRangePermission(in: bitmap, start: port, count: 1, allowed: allowed)
}

/// Set a contiguous port range's permissions in whole bytes where possible.
/// An empty range is a validated no-op. Overflow beyond port 65,535, malformed
/// bitmap storage and a corrupted terminator refuse before any mutation.
/// Permission follows the architecture exactly: clear means allowed, set means
/// refused.
@_semantics("tarwin.context.any")
public func x64SetIOPortRangePermission(
  in bitmap: UnsafeMutableRawBufferPointer,
  start: UInt16,
  count: UInt32,
  allowed: Bool
) -> Bool {
  guard bitmap.count == X64IOPermissionLayout.totalBitmapBytes,
    let base = bitmap.baseAddress,
    unsafe x64IOPermissionTerminatorSet(UnsafeRawPointer(base))
  else { return false }
  if count == 0 { return true }
  guard count <= X64IOPermissionLayout.portCount,
    UInt32(start) + count <= X64IOPermissionLayout.portCount
  else { return false }

  var port = UInt32(start)
  var remaining = count
  while remaining != 0 {
    let byteIndex = Int(port >> 3)
    let bitOffset = port & 7
    let bitsInByte = min(8 - bitOffset, remaining)
    let setMask = bitsInByte == 8
      ? UInt32(0xff)
      : ((UInt32(1) << bitsInByte) - 1) << bitOffset
    let mask = UInt8(setMask)
    let current = unsafe base.loadUnaligned(fromByteOffset: byteIndex, as: UInt8.self)
    let next = allowed ? current & ~mask : current | mask
    unsafe base.storeBytes(of: next, toByteOffset: byteIndex, as: UInt8.self)
    port += bitsInByte
    remaining -= bitsInByte
  }
  return true
}

/// Read one port's effective permission. Nil means the bitmap storage or its
/// terminator is malformed; otherwise true means user mode may use the port
/// (subject to IOPL and the composition's thread policy) and false means the
/// access refuses with #GP.
@_semantics("tarwin.context.any")
public func x64IOPortAllowed(
  in bitmap: UnsafeRawBufferPointer,
  port: UInt16
) -> Bool? {
  guard bitmap.count == X64IOPermissionLayout.totalBitmapBytes,
    let base = bitmap.baseAddress,
    unsafe x64IOPermissionTerminatorSet(base)
  else { return nil }
  let location = X64IOPermissionLayout.byteAndMask(port: port)
  let byte = unsafe base.loadUnaligned(fromByteOffset: location.byte, as: UInt8.self)
  return byte & location.mask == 0
}

/// Read the effective permission of one architectural IN/OUT access. x64
/// checks the permission bit of every port byte the access touches, so a
/// two- or four-byte access is permitted only when the whole contiguous span
/// is clear in the bitmap. Nil means the bitmap is malformed or the requested
/// access itself is not representable in the architectural port space; in
/// particular a wide access may not wrap beyond port 65,535.
@_semantics("tarwin.context.any")
public func x64IOPortAccessAllowed(
  in bitmap: UnsafeRawBufferPointer,
  port: UInt16,
  width: UInt8
) -> Bool? {
  guard x64PortAccessValid(port, width: width),
    bitmap.count == X64IOPermissionLayout.totalBitmapBytes,
    let base = bitmap.baseAddress,
    unsafe x64IOPermissionTerminatorSet(base)
  else { return nil }
  var offset: UInt8 = 0
  while offset < width {
    let location = X64IOPermissionLayout.byteAndMask(port: port &+ UInt16(offset))
    let byte = unsafe base.loadUnaligned(fromByteOffset: location.byte, as: UInt8.self)
    if byte & location.mask != 0 { return false }
    offset += 1
  }
  return true
}

/// Copy one complete validated bitmap into another, for example when a thread
/// switch installs the next thread's port rights in the CPU's TSS. The source
/// must already have the required terminator. Overlapping ranges are refused
/// rather than given unspecified copy direction semantics; copying a bitmap
/// onto itself is unnecessary and therefore not a special case.
@_semantics("tarwin.context.any")
public func x64CopyIOPermissionBitmap(
  from source: UnsafeRawBufferPointer,
  into destination: UnsafeMutableRawBufferPointer
) -> Bool {
  guard source.count == X64IOPermissionLayout.totalBitmapBytes,
    destination.count == X64IOPermissionLayout.totalBitmapBytes,
    let sourceBase = source.baseAddress,
    let destinationBase = destination.baseAddress,
    unsafe x64IOPermissionTerminatorSet(sourceBase)
  else { return false }

  let sourceAddress = UInt(bitPattern: sourceBase)
  let destinationAddress = UInt(bitPattern: destinationBase)
  let distance = sourceAddress < destinationAddress
    ? destinationAddress - sourceAddress
    : sourceAddress - destinationAddress
  guard distance >= UInt(X64IOPermissionLayout.totalBitmapBytes) else { return false }

  var offset = 0
  while offset < X64IOPermissionLayout.bitmapBytes {
    let word = unsafe sourceBase.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
    unsafe destinationBase.storeBytes(of: word, toByteOffset: offset, as: UInt64.self)
    offset += 8
  }
  let terminator = unsafe sourceBase.loadUnaligned(
    fromByteOffset: X64IOPermissionLayout.bitmapBytes, as: UInt8.self)
  unsafe destinationBase.storeBytes(
    of: terminator, toByteOffset: X64IOPermissionLayout.bitmapBytes, as: UInt8.self)
  return true
}

/// Serialize a complete TSS with its I/O permission bitmap in one contiguous
/// caller-pinned image. The bitmap begins at the fixed architectural offset
/// 104 and is initialized fail-closed; composition then clears exactly the
/// ports owned by the thread that may run user code on this CPU. The TSS is
/// not consumed by hardware merely because it is written: publishing requires
/// the matching descriptor limit and TR reload, both owned by composition.
@_semantics("tarwin.context.any")
public func x64WriteTSSWithIOPermissions(
  into storage: UnsafeMutableRawBufferPointer,
  rsp0: UInt64,
  ist: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64),
  la57: Bool = false
) -> Bool {
  guard storage.count >= X64IOPermissionLayout.tssBytesWithBitmap,
    let base = storage.baseAddress
  else { return false }
  // Validate and write the base TSS first. `x64WriteTSS` is non-mutating on
  // an invalid canonical stack or I/O-map base, while the bitmap initializer
  // below cannot fail once the count and base guards above have passed; a
  // refusal therefore never leaves a half-serialized image.
  guard unsafe x64WriteTSS(
    into: storage, rsp0: rsp0, ist: ist,
    ioMapBase: X64IOPermissionLayout.ioMapBase, la57: la57)
  else { return false }
  let bitmap = unsafe UnsafeMutableRawBufferPointer(
    start: base.advanced(by: X64IOPermissionLayout.tssBytes),
    count: X64IOPermissionLayout.totalBitmapBytes)
  return unsafe x64InitializeIOPermissionBitmap(into: bitmap)
}
