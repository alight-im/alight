// Physical memory behind a recovery kernel's direct map (Tarwin §30.3).
// `BootDiagnosticSource` decides which artifact addresses are evidence; this
// type is only the bounded machine primitive that turns an already justified
// physical address into bytes. Keeping that primitive here matters because
// every recovery composition otherwise grows its own overflow and mapping
// arithmetic in a place where a wrapped address reads the wrong memory.

/// One contiguous physical-memory extent visible through one contiguous
/// virtual range.
///
/// The composition states the exact physical extent it has made readable and
/// the virtual address at which the extent's first byte appears. The map may
/// be identity (virtual base equal to physical base) or upper-half; no other
/// translation, caching decision or memory-map policy is inferred here. A
/// read is byte-granular, may cross no edge of the extent and performs no
/// allocation. Zero bytes at the end of the extent are a valid empty read.
///
/// The caller's invariant is strong and deliberate: every byte from
/// `physicalBase` for `physicalBytes` must be ordinary readable memory at
/// `virtualBase + (physical - physicalBase)` for the life of the value. Do
/// not include MMIO holes or unmapped physical addresses merely because an
/// architecture entry happens to map a wider span; widen the composition's
/// map only where the memory itself may be read. Artifact provenance remains
/// the boot information block and tarboot's memory map, never this type.
public struct DirectMapDiagnosticMemory: DiagnosticMemory {
  /// First physical byte visible through the map.
  public let physicalBase: UInt64
  /// Number of contiguous physical bytes visible through the map.
  public let physicalBytes: UInt64
  /// Virtual address at which `physicalBase` appears.
  public let virtualBase: UInt64

  /// Make the bounded reader. Nil when either end of the physical or virtual
  /// extent would wrap the 64-bit address space. The last byte, not the
  /// end-exclusive address, is the overflow bound: an extent ending exactly
  /// at the top of the address space is representable.
  public init?(physicalBase: UInt64, physicalBytes: UInt64, virtualBase: UInt64) {
    guard physicalBytes != 0,
      physicalBytes - 1 <= UInt64.max - physicalBase,
      physicalBytes - 1 <= UInt64.max - virtualBase
    else { return nil }
    self.physicalBase = physicalBase
    self.physicalBytes = physicalBytes
    self.virtualBase = virtualBase
  }

  /// The contiguous virtual bytes at which physical `address` appears, or
  /// nil when the requested byte interval is not wholly inside the declared
  /// extent. A zero-length interval at the exact end is valid and has no
  /// bytes, matching `read`.
  ///
  /// This is the no-copy form for boot-chain validators whose input is already
  /// a raw byte buffer. It confers no provenance and widens no mapping: callers
  /// still decide separately whether the physical address may be interpreted,
  /// and the composition's invariant remains that every byte of the declared
  /// physical extent is readable at the corresponding virtual offset.
  // Invariant: the caller guarantees the whole declared physical extent is contiguously mapped and readable for the life of the value at virtualBase plus its physical offset.
  public func view(physical address: UInt64, byteCount: Int) -> UnsafeRawBufferPointer? {
    guard byteCount >= 0, address >= physicalBase else { return nil }
    let offset = address - physicalBase
    let count = UInt64(byteCount)
    guard offset <= physicalBytes, count <= physicalBytes - offset else { return nil }
    // Invariant: a nil-start buffer is empty, so constructing it creates no dereferenceable memory.
    if byteCount == 0 { return unsafe UnsafeRawBufferPointer(start: nil, count: 0) }
    let virtual = virtualBase + offset
    // Invariant: the constructor's bounds proof and the caller's direct-map guarantee make this integer the readable virtual address of the first requested byte.
    guard let bits = UInt(exactly: virtual), let start = unsafe UnsafeRawPointer(bitPattern: bits)
    else { return nil }
    // Invariant: the caller's direct-map guarantee covers every byte of the constructed range for the life of the value.
    return unsafe UnsafeRawBufferPointer(start: start, count: byteCount)
  }

  /// Copy `bytes.count` bytes from physical `address`.
  ///
  /// The arithmetic is subtraction-first so a hostile or corrupt address at
  /// the top of the address space cannot wrap into the beginning of the map.
  /// False means the requested byte interval is not wholly inside the extent
  /// the kernel composition declared readable; nothing is read in that case.
  // Invariant: the caller guarantees the whole declared physical extent is contiguously mapped, readable and non-volatile for each copy at virtualBase plus its physical offset, and `bytes` is valid writable memory for the call.
  public mutating func read(physical address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard let source = view(physical: address, byteCount: bytes.count) else { return false }
    if !source.isEmpty { unsafe bytes.copyMemory(from: source) }
    return true
  }
}
