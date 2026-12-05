/// A byte range whose written instructions must become executable on rv64.
///
/// `FENCE.I` is not address-shaped: it synchronizes the executing hart's
/// instruction and data streams as a whole. The range is still explicit at
/// this boundary because empty or overflowing ranges are not synchronization
/// operations and because composition must prove which bytes it wrote before
/// asking any hart to execute them. Mapping lifetime, write permission,
/// publication to other processors and debugger stop/restart discipline
/// remain composition responsibilities.
public struct RvInstructionCacheRange: Equatable, Sendable {
  /// First byte written with instructions.
  public let base: UInt64
  /// Exact byte count written. Zero is not a synchronization operation.
  public let byteCount: UInt64

  /// Nil for an empty range or one whose last byte is not representable.
  @_semantics("tarwin.context.any")
  public init?(base: UInt64, byteCount: UInt64) {
    guard byteCount != 0 else { return nil }
    let (_, overflow) = base.addingReportingOverflow(byteCount - 1)
    guard !overflow else { return nil }
    self.base = base
    self.byteCount = byteCount
  }
}

/// Whether the arguments form a representable nonempty instruction range.
@_semantics("tarwin.context.any")
public func rvInstructionCacheRangeValid(base: UInt64, byteCount: UInt64) -> Bool {
  RvInstructionCacheRange(base: base, byteCount: byteCount) != nil
}

/// The target encoding of one SBI RFENCE call. `base` is the first hart ID
/// and each set bit of `mask` names the ID that is its bit index above the
/// base. The architecture's broadcast form is separate because the mask is
/// ignored when the base is all ones.
public struct RvRemoteInstructionFenceHarts: Equatable, Sendable {
  public let mask: UInt64
  public let base: UInt64

  /// Every supervisor-available hart. The mask is architecturally ignored;
  /// zero is the canonical value this port supplies.
  public static let everyHart = Self(uncheckedMask: 0, base: UInt64.max)

  private init(uncheckedMask mask: UInt64, base: UInt64) {
    self.mask = mask
    self.base = base
  }

  /// One nonempty mask of up to 64 harts. Nil when the mask is empty, the
  /// base is the broadcast marker, or adding the highest set bit's index to
  /// the base would overflow the hart-ID representation. Firmware still owns
  /// whether each representable ID exists and is available to supervisor
  /// mode; this validation rejects only encodings that cannot be a hart list.
  @_semantics("tarwin.context.any")
  public init?(mask: UInt64, base: UInt64) {
    guard mask != 0, base != UInt64.max else { return nil }
    let highestIndex = UInt64(63 - UInt64(mask.leadingZeroBitCount))
    guard base <= UInt64.max - highestIndex else { return nil }
    self.mask = mask
    self.base = base
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_fence_i") private func instructionFence()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_rfence_present") private func remoteFencePresent() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_sbi_remote_fence_i")
  private func remoteInstructionFence(_ mask: UInt64, _ base: UInt64) -> Int64

  /// Whether firmware offers the SBI RFENCE extension needed to synchronize
  /// instruction fetch on other harts. Absence is never replaced by a guessed
  /// firmware interface.
  @_semantics("tarwin.context.any")
  public func rv64RemoteInstructionFenceAvailable() -> Bool {
    remoteFencePresent() == 1
  }

  /// Synchronize this hart's instruction fetch with instruction bytes it has
  /// already written. RISC-V's local operation is `FENCE.I`; it is complete
  /// when the instruction returns, covers the hart rather than one cache-line
  /// range and performs no cross-hart publication.
  ///
  /// False means the byte range was empty or arithmetic-overflowing and no
  /// fence executed. True means the local architectural synchronization ran.
  @_semantics("tarwin.context.any")
  public func rv64SynchronizeInstructionCacheLocally(base: UInt64, byteCount: UInt64) -> Bool {
    guard rvInstructionCacheRangeValid(base: base, byteCount: byteCount) else { return false }
    instructionFence()
    return true
  }

  /// Instruct the target harts to execute `FENCE.I` through SBI RFENCE.
  /// False means firmware has no RFENCE extension or returned an error; no
  /// result is inferred from an unsupported or partial remote operation.
  @_semantics("tarwin.context.any")
  public func rv64SynchronizeRemoteInstructionFetch(
    _ harts: RvRemoteInstructionFenceHarts
  ) -> Bool {
    guard rv64RemoteInstructionFenceAvailable() else { return false }
    return remoteInstructionFence(harts.mask, harts.base) == 0
  }

  /// Complete the debugger/loader publication sequence for written
  /// instructions: synchronize the executing hart locally and, when `remoteHarts`
  /// is supplied, every named remote hart through firmware. The composition
  /// chooses the remote set and owns stopping or excluding harts whose state
  /// could observe the bytes between the two halves. A false result means the
  /// machine-wide proof did not complete; the local half may already have run.
  @_semantics("tarwin.context.any")
  public func rv64SynchronizeInstructionCache(
    base: UInt64, byteCount: UInt64,
    remoteHarts: RvRemoteInstructionFenceHarts? = nil
  ) -> Bool {
    guard rv64SynchronizeInstructionCacheLocally(base: base, byteCount: byteCount)
    else { return false }
    guard let remoteHarts else { return true }
    return rv64SynchronizeRemoteInstructionFetch(remoteHarts)
  }
#endif
