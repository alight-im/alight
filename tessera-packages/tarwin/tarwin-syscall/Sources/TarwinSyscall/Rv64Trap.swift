import TarwinABI

public enum Rv64TrapOutcome {
  case resumeUser, stopCaller, terminateBadOrigin, otherSynchronousException, invalidKernelFrame
}

/// Dispatch one rv64 user `ecall`. `gprs` is x0...x31 in order as captured by
/// the privileged entry body; x0 is restored to zero before user return.
/// sepc points at the ecall, matching the riscv exception contract.
// Invariant: The buffers are handed on unchanged under the observed entry's
// contract.
public func dispatchRv64EL0<P: CallProvider>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> Rv64TrapOutcome {
  var observer = NoCallObserver()
  return unsafe dispatchRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider, observer: &observer)
}

/// `dispatchRv64EL0` with the call reported to `observer` (`CallObserver`).
// Invariant: `gprs` holds exactly 32 registers (the first guard), so indices 0
// to 17 are inside it; `scratch` is handed on under dispatchCall's contract.
@inlinable @inline(__always)
public func dispatchRv64EL0<P: CallProvider, O: CallObserver>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> Rv64TrapOutcome {
  guard gprs.count == 32 else { return .invalidKernelFrame }
  // Interrupt bit clear, cause 8 (environment call from U-mode), SPP user.
  guard scause == 8, sstatus & (1 << 8) == 0 else { return .otherSynchronousException }
  let arguments = unsafe CallRegisters(gprs[10], gprs[11], gprs[12], gprs[13], gprs[14], gprs[15], gprs[16])
  switch unsafe dispatchCall(
    isa: .rv64, savedPC: sepc, libraryCode: libraryCode, userRange: userRange,
    number: gprs[17], registers: arguments, scratch: scratch, provider: &provider,
    observer: &observer)
  {
  case .terminateBadOrigin: return .terminateBadOrigin
  case .stopCaller: return .stopCaller
  case .returned(let result):
    unsafe gprs[10] = result.status
    unsafe gprs[11] = result.detail
    unsafe gprs[12] = result.first
    unsafe gprs[13] = result.second
    unsafe gprs[0] = 0
    return .resumeUser
  }
}
