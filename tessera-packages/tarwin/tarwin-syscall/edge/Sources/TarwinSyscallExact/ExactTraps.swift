import TarwinABI
import TarwinSyscall

/// Exact aarch64 `svc #0` entry for Tarwin sections 10.1 and 10.2.
///
/// This is the edge-dispatching counterpart of the permissive architecture
/// shim in `TarwinSyscall`: train-unassigned numbers and composition holes
/// keep their distinct errors, malformed argument tails never reach a
/// provider, and every non-result register remains exactly as user code left
/// it. The lower-EL vector owns control-register decoding and kernel-stack
/// switching; this function owns only ABI exactness.
// Invariant: `gprs` holds exactly 31 registers (the first guard), so indices
// 0 through 16 are inside it; `scratch` is handed on under exact dispatch's
// contract.
@inlinable @inline(__always)
public func dispatchExactArm64EL0<P: CallProvider, O: CallObserver>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O
) -> Arm64TrapOutcome {
  guard gprs.count == 31 else { return .invalidKernelFrame }
  guard spsr & 31 == 0, (esr >> 26) & 63 == 0x15 else {
    return .otherSynchronousException
  }
  if esr & 0xffff != 0 || esr & (1 << 25) == 0 {
    guard let instruction = CallISA.aarch64.instruction(savedPC: elr),
      syscallOriginAllowed(
        instruction, CallISA.aarch64.instructionWidth,
        libraryCode.lowerBound, libraryCode.upperBound)
    else { return .terminateBadOrigin }
    return .otherSynchronousException
  }
  let registers = unsafe CallRegisters(
    gprs[0], gprs[1], gprs[2], gprs[3], gprs[4], gprs[5], gprs[6], gprs[7])
  let number = unsafe gprs[16]
  switch unsafe dispatchExactCall(
    isa: .aarch64, savedPC: elr, libraryCode: libraryCode, userRange: userRange,
    number: number, registers: registers, scratch: scratch,
    provider: &provider, observer: &observer)
  {
  case .terminateBadOrigin:
    return .terminateBadOrigin
  case .stopCaller:
    return .stopCaller
  case .returned(let result):
    unsafe gprs[0] = result.status
    unsafe gprs[1] = result.detail
    unsafe gprs[2] = result.first
    unsafe gprs[3] = result.second
    return .resumeEL0
  }
}

/// Unobserved exact aarch64 entry. The statically empty observer compiles
/// away in an uninstrumented kernel.
// Invariant: the buffers are handed on unchanged under the observed entry's
// contract.
public func dispatchExactArm64EL0<P: CallProvider>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P
) -> Arm64TrapOutcome {
  var observer = NoExactCallObserver()
  return unsafe dispatchExactArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider, observer: &observer)
}

/// Exact x64 `syscall` entry. Only rax, rdx, rsi and rdi carry the four
/// result words back; rcx and r11 are already architecturally clobbered by
/// the instruction, and every other register is preserved.
// Invariant: `scratch` is the entry's private kernel storage, handed on
// under exact dispatch's contract.
@inlinable @inline(__always)
public func dispatchExactX64Syscall<P: CallProvider, O: CallObserver>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> X64SyscallOutcome {
  let arguments = CallRegisters(frame.rdi, frame.rsi, frame.rdx, frame.r10, frame.r8, frame.r9)
  switch unsafe dispatchExactCall(
    isa: .x64, savedPC: frame.rcx, libraryCode: libraryCode, userRange: userRange,
    number: frame.rax, registers: arguments, scratch: scratch,
    provider: &provider, observer: &observer)
  {
  case .terminateBadOrigin:
    return .terminateBadOrigin
  case .stopCaller:
    return .stopCaller
  case .returned(let result):
    frame.rax = result.status
    frame.rdx = result.detail
    frame.rsi = result.first
    frame.rdi = result.second
    return .resumeUser
  }
}

/// Unobserved exact x64 entry.
// Invariant: the buffers are handed on unchanged under the observed entry's
// contract.
public func dispatchExactX64Syscall<P: CallProvider>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> X64SyscallOutcome {
  var observer = NoExactCallObserver()
  return unsafe dispatchExactX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider, observer: &observer)
}

/// Exact rv64 user `ecall` entry. `sepc` already names the instruction, in
/// contrast with the other two architectures' return-program-counter trap
/// state; x0 is restored to zero before user return.
// Invariant: `gprs` holds exactly 32 registers (the first guard), so indices
// 0 through 17 are inside it; `scratch` is handed on under exact dispatch's
// contract.
@inlinable @inline(__always)
public func dispatchExactRv64EL0<P: CallProvider, O: CallObserver>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O
) -> Rv64TrapOutcome {
  guard gprs.count == 32 else { return .invalidKernelFrame }
  guard scause == 8, sstatus & (1 << 8) == 0 else {
    return .otherSynchronousException
  }
  let arguments = unsafe CallRegisters(
    gprs[10], gprs[11], gprs[12], gprs[13], gprs[14], gprs[15], gprs[16])
  let number = unsafe gprs[17]
  switch unsafe dispatchExactCall(
    isa: .rv64, savedPC: sepc, libraryCode: libraryCode, userRange: userRange,
    number: number, registers: arguments, scratch: scratch,
    provider: &provider, observer: &observer)
  {
  case .terminateBadOrigin:
    return .terminateBadOrigin
  case .stopCaller:
    return .stopCaller
  case .returned(let result):
    unsafe gprs[10] = result.status
    unsafe gprs[11] = result.detail
    unsafe gprs[12] = result.first
    unsafe gprs[13] = result.second
    unsafe gprs[0] = 0
    return .resumeUser
  }
}

/// Unobserved exact rv64 entry.
// Invariant: the buffers are handed on unchanged under the observed entry's
// contract.
public func dispatchExactRv64EL0<P: CallProvider>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P
) -> Rv64TrapOutcome {
  var observer = NoExactCallObserver()
  return unsafe dispatchExactRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs,
    libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider, observer: &observer)
}
