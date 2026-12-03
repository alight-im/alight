/// rv64 secondary-hart startup. Tarwin §6.7 starts secondary harts through
/// SBI HSM `hart_start`; the freestanding HSM veneer and the privileged
/// `tarwin_rv64_secondary_entry` reset entry consume the exact boot block
/// serialized here. Composition construction, firmware timing and the online
/// handshake remain boot-composition work exactly as on x64 (AX-006).
///
/// HSM hart states (SBI 2.0 §9.2). Values above 6 are not architectural.
public enum RvHartState: UInt64, Equatable, Sendable {
  case started = 0
  case stopped = 1
  case startPending = 2
  case stopPending = 3
  case suspended = 4
  case suspendPending = 5
  case resumePending = 6

  @_semantics("tarwin.context.any")
  public init?(raw: UInt64) { self.init(rawValue: raw) }
}

/// Whether one firmware-reported hart status word carries an architectural
/// state. The SBI veneer reports failure as all-ones, which fails closed here.
@_semantics("tarwin.context.any")
public func rvHartStateValid(_ raw: UInt64) -> Bool { raw <= 6 }

/// Input validation shared by the freestanding `startStoppedRvHart` wrapper
/// and host tests: the target is never the boot hart, and the physical entry
/// is a nonzero instruction-aligned address inside the architectural 56-bit
/// physical space. HSM enters in S-mode, so only the low bits are unusable.
@_semantics("tarwin.context.any")
public func rvHartStartInputValid(hart: UInt64, bootHart: UInt64, physicalEntry: UInt64) -> Bool {
  hart != bootHart && physicalEntry != 0 && physicalEntry & 3 == 0
    && physicalEntry < UInt64(1) << 56
}

/// The five-qword boot block consumed by `tarwin_rv64_secondary_entry`, at
/// 64-byte alignment in physically addressed memory (decision AR-027). The
/// secondary root identity-maps the veneer and boot-block pages; every other
/// mapping is the kernel's higher half.
public enum RvSecondaryBootBlock {
  public static let alignment: UInt64 = 64
  public static let bytes = 64
  public static let satpOffset = 0
  public static let stackTopOffset = 8
  public static let perCPUOffset = 16
  public static let entryOffset = 24
  public static let vlenbOffset = 32

  /// Validate the architectural inputs one boot block publication requires.
  /// `satpValue` must select Sv48 or Sv57 with a nonzero aligned root (a bare
  /// root can never be the kernel's, and a stopped hart must not re-enter the
  /// boot environment's translation state). Kernel-virtual fields must be
  /// nonzero canonical upper-half addresses in the active translation mode;
  /// the stack top is 16-byte aligned per the rv64 ABI. `expectedVLENB` of
  /// zero defers uniformity checking to the composition.
  @_semantics("tarwin.context.any")
  public static func valid(
    satpValue: UInt64, stackTop: UInt64, perCPUBase: UInt64, entry: UInt64,
    expectedVLENB: UInt64, sv57: Bool
  ) -> Bool {
    let mode = satpValue >> 60
    let requiredMode: UInt64 = sv57 ? Rv64Satp.modeSv57 : Rv64Satp.modeSv48
    // The satp PPN field is bits 43...0; a zero PPN is the null root, which
    // can never be the kernel's, whatever the mode.
    guard mode == requiredMode, satpValue & ((UInt64(1) << 44) - 1) != 0
    else { return false }
    guard stackTop != 0, stackTop & 15 == 0, rvCanonicalKernelAddress(stackTop, sv57: sv57),
      perCPUBase != 0, rvCanonicalKernelAddress(perCPUBase, sv57: sv57),
      entry != 0, entry & 3 == 0, rvCanonicalKernelAddress(entry, sv57: sv57)
    else { return false }
    if expectedVLENB != 0 {
      // vlenb is an architectural power of two of at least one byte.
      guard expectedVLENB & (expectedVLENB - 1) == 0 else { return false }
    }
    return true
  }

  /// Serialize one validated boot block into caller-pinned storage. The
  /// caller owns pinning, zeroing of the unused qwords (performed here),
  /// physical-alias publication and release ordering with the HSM start call.
  // Invariant: The guard proved the storage holds `bytes` (64) bytes at a
  // non-nil base. The zero fill covers exactly those, and `write64` is called
  // with the `…Offset` constants, the largest 32; `storeBytes` makes no
  // alignment demand. The caller owns the block until the started hart reads
  // it.
  @_semantics("tarwin.context.any")
  public static func encode(
    into storage: UnsafeMutableRawBufferPointer,
    satpValue: UInt64, stackTop: UInt64, perCPUBase: UInt64, entry: UInt64,
    expectedVLENB: UInt64, sv57: Bool
  ) -> Bool {
    guard storage.count >= bytes, let base = storage.baseAddress,
      valid(
        satpValue: satpValue, stackTop: stackTop, perCPUBase: perCPUBase,
        entry: entry, expectedVLENB: expectedVLENB, sv57: sv57)
    else { return false }
    for i in 0..<bytes { unsafe base.storeBytes(of: UInt8(0), toByteOffset: i, as: UInt8.self) }
    @_semantics("tarwin.context.any")
    func write64(_ value: UInt64, at offset: Int) {
      unsafe base.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
    }
    write64(satpValue, at: satpOffset)
    write64(stackTop, at: stackTopOffset)
    write64(perCPUBase, at: perCPUOffset)
    write64(entry, at: entryOffset)
    write64(expectedVLENB, at: vlenbOffset)
    return true
  }

  /// Decode the architectural fields for tests and boot diagnostics. A zero
  /// qword sequence is representable but never validates.
  // Invariant: The guard proved the storage holds `bytes` (64) bytes at a
  // non-nil base, and `read64` is called with the `…Offset` constants, the
  // largest 32; `loadUnaligned` makes no alignment demand.
  @_semantics("tarwin.context.any")
  public static func decode(
    _ storage: UnsafeRawBufferPointer
  ) -> (satpValue: UInt64, stackTop: UInt64, perCPUBase: UInt64, entry: UInt64, vlenb: UInt64)? {
    guard storage.count >= bytes, let base = storage.baseAddress else { return nil }
    @_semantics("tarwin.context.any")
    func read64(_ offset: Int) -> UInt64 {
      unsafe UInt64(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
    return (read64(satpOffset), read64(stackTopOffset), read64(perCPUOffset), read64(entryOffset), read64(vlenbOffset))
  }
}
