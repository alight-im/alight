import TarwinABI

/// The control-flow decision produced by the AArch64 lower-EL synchronous
/// trap dispatcher.
///
/// `resumeEL0` returns to user mode after writing the logical result into
/// x0...x3. `stopCaller` means a successful process or thread exit consumed
/// the calling context. `terminateBadOrigin` means the entry instruction did
/// not originate in executable LibTessera code. `otherSynchronousException`
/// routes a non-Tarwin trap to the ordinary synchronous-exception path, and
/// `invalidKernelFrame` means the captured register frame does not have the
/// exact architectural shape required by the dispatcher.
public enum Arm64TrapOutcome {
  case resumeEL0, stopCaller, terminateBadOrigin, otherSynchronousException, invalidKernelFrame
}

// Invariant: The buffers are handed on unchanged under the observed entry's
// contract.
/// Called only by the lower-EL synchronous vector, on a private kernel
/// stack. All control registers and the 31 GPRs are hardware-saved or
/// captured by that vector. Other banks, SP, ELR and SPSR are never edited.
/// The RX range belongs to the verified LibTessera in the current process.
public func dispatchArm64EL0<P: CallProvider>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> Arm64TrapOutcome {
  var observer = NoCallObserver()
  return unsafe dispatchArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider, observer: &observer)
}

// Invariant: `gprs` holds exactly 31 registers (the first guard), so indices 0
// to 16 are inside it; `scratch` is handed on under dispatchCall's contract.
/// `dispatchArm64EL0` with the call reported to `observer` (`CallObserver`).
@inlinable @inline(__always)
public func dispatchArm64EL0<P: CallProvider, O: CallObserver>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> Arm64TrapOutcome {
  guard gprs.count == 31 else { return .invalidKernelFrame }
  guard spsr & 31 == 0, (esr >> 26) & 63 == 0x15 else { return .otherSynchronousException }
  // Nonzero SVC immediates are not part of the ABI. They cannot exempt
  // user code from the same instruction-origin policy.
  if esr & 0xffff != 0 || esr & (1 << 25) == 0 {
    return callOriginAllowed(isa: .aarch64, savedPC: elr, libraryCode: libraryCode)
      ? .otherSynchronousException : .terminateBadOrigin
  }
  let regs = unsafe CallRegisters(gprs[0], gprs[1], gprs[2], gprs[3], gprs[4], gprs[5], gprs[6], gprs[7])
  switch unsafe dispatchCall(
    isa: .aarch64, savedPC: elr, libraryCode: libraryCode, userRange: userRange,
    number: gprs[16], registers: regs, scratch: scratch, provider: &provider,
    observer: &observer)
  {
  case .terminateBadOrigin: return .terminateBadOrigin
  case .stopCaller: return .stopCaller
  case .returned(let r):
    unsafe gprs[0] = r.status
    unsafe gprs[1] = r.detail
    unsafe gprs[2] = r.first
    unsafe gprs[3] = r.second
    return .resumeEL0
  }
}
