/// x64 segmentation tables. Tarwin uses a flat canonical address space, so
/// code/data descriptors are architecture-required metadata rather than memory
/// protection. The layout is fixed by AX-001 and the privileged entry assembly.
public enum X64GDTLayout {
  public static let nullIndex = 0
  public static let kernelCodeIndex = 1
  public static let kernelDataIndex = 2
  public static let userCodeIndex = 3
  public static let userDataIndex = 4
  public static let tssIndex = 5
  public static let entryCount = 7  // the 16-byte TSS descriptor occupies indices 5 and 6
  public static let byteCount = entryCount * 8
  public static let tssSelector: UInt16 = UInt16(tssIndex << 3)
}

@_semantics("tarwin.context.any")
public func x64SegmentDescriptor(base: UInt32, limit: UInt32, access: UInt8, flags: UInt8) -> UInt64 {
  let low = UInt64(limit & 0xffff) | (UInt64(base & 0xffff) << 16)
  let high = (UInt64((base >> 16) & 0xff) << 16)
    | (UInt64(access) << 24)
    | (UInt64((limit >> 16) & 0xf) << 32)
    | (UInt64(flags & 0xf) << 36)
    | (UInt64((base >> 24) & 0xff) << 40)
  return low | (high << 16)
}

@_semantics("tarwin.context.any")
public func x64CodeDescriptor(user: Bool) -> UInt64 {
  // Present, code/data, execute/read; 64-bit L mode with D clear.
  x64SegmentDescriptor(
    base: 0, limit: 0xfffff, access: 0x9a | (user ? 0x60 : 0), flags: 0xa)
}

@_semantics("tarwin.context.any")
public func x64DataDescriptor(user: Bool) -> UInt64 {
  // Present, data, read/write. Flat 32-bit granularity is architecturally inert.
  x64SegmentDescriptor(
    base: 0, limit: 0xfffff, access: 0x92 | (user ? 0x60 : 0), flags: 0xc)
}

/// The low and high qwords of a 64-bit available-TSS system descriptor.
@_semantics("tarwin.context.any")
public func x64TSSDescriptor(base: UInt64, limit: UInt32) -> (low: UInt64, high: UInt64)? {
  guard base != 0, limit >= 103, limit <= 0xfffff else { return nil }
  let access: UInt8 = 0x89  // present, DPL 0, system type 9: available 64-bit TSS
  let low32 = UInt32(truncatingIfNeeded: base)
  let low = x64SegmentDescriptor(base: low32, limit: limit, access: access, flags: 0)
  return (low, base >> 32)
}

/// Mutable writer for the 104-byte x64-64 task state segment. All multi-byte
/// fields are little-endian at their architectural offsets, including the
/// deliberately unaligned RSP/IST slots. The I/O-map base is architectural
/// permission state, not a free field: only the two publishable Tarwin values
/// of `X64TSSIOMapBase` are serialized. The default activates the in-segment
/// bitmap, which a complete-TSS composition initializes fail-closed; the
/// deny-all base serializes a TSS that never consults permission bits.
// Invariant: The first guard proved 104 bytes at a non-nil base. The zero
// fill covers 0...103; `write64` is called with offsets 4...84 and `write16`
// with 100 and 102, so every byte stored is below 104.
@_semantics("tarwin.context.any")
public func x64WriteTSS(
  into storage: UnsafeMutableRawBufferPointer,
  rsp0: UInt64,
  ist: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64),
  ioMapBase: UInt16 = X64TSSIOMapBase.bitmap,
  la57: Bool = false
) -> Bool {
  guard storage.count >= 104, let base = storage.baseAddress else { return false }
  guard x64CanonicalKernelAddress(rsp0, la57: la57),
    x64CanonicalKernelAddress(ist.0, la57: la57),
    x64CanonicalKernelAddress(ist.1, la57: la57),
    x64CanonicalKernelAddress(ist.2, la57: la57),
    x64CanonicalKernelAddress(ist.3, la57: la57),
    x64CanonicalKernelAddress(ist.4, la57: la57),
    x64CanonicalKernelAddress(ist.5, la57: la57),
    x64CanonicalKernelAddress(ist.6, la57: la57),
    X64TSSIOMapBase.publishable(ioMapBase)
  else { return false }
  for i in 0..<104 { unsafe base.storeBytes(of: UInt8(0), toByteOffset: i, as: UInt8.self) }
  @_semantics("tarwin.context.any")
  func write64(_ value: UInt64, at offset: Int) {
    for i in 0..<8 { unsafe base.storeBytes(of: UInt8((value >> UInt64(i * 8)) & 0xff), toByteOffset: offset + i, as: UInt8.self) }
  }
  @_semantics("tarwin.context.any")
  func write16(_ value: UInt16, at offset: Int) {
    unsafe base.storeBytes(of: UInt8(value & 0xff), toByteOffset: offset, as: UInt8.self)
    unsafe base.storeBytes(of: UInt8(value >> 8), toByteOffset: offset + 1, as: UInt8.self)
  }
  write64(rsp0, at: 4)
  write64(0, at: 12)
  write64(0, at: 20)
  write64(ist.0, at: 36)
  write64(ist.1, at: 44)
  write64(ist.2, at: 52)
  write64(ist.3, at: 60)
  write64(ist.4, at: 68)
  write64(ist.5, at: 76)
  write64(ist.6, at: 84)
  write16(0, at: 100)
  write16(ioMapBase, at: 102)
  return true
}

/// Serialize the fixed seven-entry Tarwin GDT into caller-pinned storage.
/// `tssLimit` is architectural publication evidence, not a free descriptor
/// field: Tarwin composes either the 104-byte bitmapless TSS (limit 103,
/// refusing every user port) or the complete TSS plus 8,192 permission bytes
/// and terminator (limit 8,296). Intermediate limits are partial-bitmap
/// shapes this package deliberately cannot publish.
// Invariant: The guard proved `X64GDTLayout.byteCount` bytes at a non-nil
// base, and `write64` is called only with the layout's entry indices, each of
// which ends inside that count.
@_semantics("tarwin.context.any")
public func x64WriteGDT(
  into storage: UnsafeMutableRawBufferPointer,
  tssBase: UInt64,
  tssLimit: UInt32 = 103
) -> Bool {
  guard tssLimit == 103 || tssLimit == 8_296 else { return false }
  guard storage.count >= X64GDTLayout.byteCount, let base = storage.baseAddress,
    let tss = x64TSSDescriptor(base: tssBase, limit: tssLimit)
  else { return false }
  @_semantics("tarwin.context.any")
  func write64(_ value: UInt64, entry: Int) {
    for i in 0..<8 { unsafe base.storeBytes(of: UInt8((value >> UInt64(i * 8)) & 0xff), toByteOffset: entry * 8 + i, as: UInt8.self) }
  }
  write64(0, entry: X64GDTLayout.nullIndex)
  write64(x64CodeDescriptor(user: false), entry: X64GDTLayout.kernelCodeIndex)
  write64(x64DataDescriptor(user: false), entry: X64GDTLayout.kernelDataIndex)
  write64(x64CodeDescriptor(user: true), entry: X64GDTLayout.userCodeIndex)
  write64(x64DataDescriptor(user: true), entry: X64GDTLayout.userDataIndex)
  write64(tss.low, entry: X64GDTLayout.tssIndex)
  write64(tss.high, entry: X64GDTLayout.tssIndex + 1)
  return true
}
