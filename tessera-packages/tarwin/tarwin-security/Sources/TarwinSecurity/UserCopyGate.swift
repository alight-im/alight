public enum UserCopyOutcome: Equatable {
  case copied
  case busy
  case invalidRange
  case openFailed
  case copyFailed
}

private func copyIntervalContained(
  address: UInt64, byteCount: UInt64, in range: Range<UInt64>
) -> Bool {
  guard byteCount != 0 else { return true }
  guard address >= range.lowerBound, address <= range.upperBound else { return false }
  return byteCount <= range.upperBound - address
}

private func copyRangesDisjoint(_ left: Range<UInt64>, _ right: Range<UInt64>) -> Bool {
  left.isEmpty || right.isEmpty || left.upperBound <= right.lowerBound
    || right.upperBound <= left.lowerBound
}

/// Serialize and bracket one CPU's user-memory access window.
///
/// PAN, SMAP and rv64 SUM make user memory inaccessible to the kernel by
/// default. The architecture's copy routine opens that window only through
/// this gate, performs the fault-recoverable copy, and restores exactly the
/// prior access state before returning. `openAccess` and `closeAccess` are
/// architecture primitives paired like interrupt state: the token returned by
/// the open is the token consumed by the close, so a copy made while the
/// caller already had user access open restores the outer state rather than
/// closing it.
///
/// One gate is per-CPU or externally serialized. Its busy byte is fixed
/// caller-owned per-CPU storage, so using the gate never allocates. A nested
/// copy is rejected before opening another window. The gate validates the
/// complete user and kernel intervals before opening the window; arithmetic
/// overflow, an end outside its address space, or overlapping user/kernel
/// layouts fail closed. `userRange` is the current process's trusted user
/// address-space boundary and `kernelRange` is the memory owner's trusted
/// kernel-only object extent; neither is evidence supplied by the process.
/// A zero-length copy touches no memory and therefore
/// succeeds without opening the window. `copyBytes` must be the
/// architecture's bounded, fault-recoverable copy primitive and must not
/// retain either pointer. The close primitive runs whether that copy reports
/// success or failure. An open failure means the architecture proves no part
/// of the window was opened; an uncertain partial open is fatal platform
/// evidence, not a recoverable copy error.
public struct UserCopyGate {
  private let busy: UnsafeMutablePointer<Bool>

  /// `busyState` is one byte of fixed per-CPU or externally serialized
  /// storage. It must remain valid, private to this gate, and non-aliasing
  /// for every use. Initialization clears it because boot and CPU bring-up
  /// start with user access prevention active.
  public init(busyState: UnsafeMutablePointer<Bool>) {
    busyState.pointee = false
    busy = busyState
  }

  public func copy<AccessState>(
    userRange: Range<UInt64>, userAddress: UInt64,
    kernelRange: Range<UInt64>, kernelAddress: UInt64,
    byteCount: UInt64,
    openAccess: () -> AccessState?,
    copyBytes: () -> Bool,
    closeAccess: (AccessState) -> Void
  ) -> UserCopyOutcome {
    guard copyRangesDisjoint(userRange, kernelRange),
      copyIntervalContained(address: userAddress, byteCount: byteCount, in: userRange),
      copyIntervalContained(address: kernelAddress, byteCount: byteCount, in: kernelRange)
    else { return .invalidRange }
    if byteCount == 0 { return .copied }
    guard !busy.pointee else { return .busy }
    busy.pointee = true
    guard let state = openAccess() else {
      busy.pointee = false
      return .openFailed
    }
    let copied = copyBytes()
    closeAccess(state)
    busy.pointee = false
    return copied ? .copied : .copyFailed
  }
}
