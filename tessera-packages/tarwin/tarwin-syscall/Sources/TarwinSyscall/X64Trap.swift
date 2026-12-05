import TarwinABI

/// The control-flow decision produced by the x64 `syscall` dispatcher.
///
/// `resumeUser` returns to user mode after writing the logical result into
/// rax, rdx, rsi and rdi. `stopCaller` means a successful process or thread
/// exit consumed the calling context. `terminateBadOrigin` means the saved
/// return RIP does not prove an in-LibTessera syscall instruction origin, so
/// the process must be terminated.
public enum X64SyscallOutcome {
  case resumeUser, stopCaller, terminateBadOrigin
}

/// User register state saved by the x64 syscall entry body. rcx is the
/// hardware-saved return RIP, so it is also the origin evidence supplied to
/// dispatchCall. rsp is the user stack pointer preserved by the entry body.
public struct X64SyscallFrame {
  /// The first group of captured general-purpose registers.
  ///
  /// `rax` carries the system-call number on entry and the packed status on
  /// return. `rcx` is the hardware-saved return RIP used as origin evidence;
  /// `rdx` becomes the detail result word. `rbx` is preserved across dispatch.
  public var rax: UInt64 = 0, rbx: UInt64 = 0, rcx: UInt64 = 0, rdx: UInt64 = 0
  /// Argument, frame and stack registers preserved by the entry body.
  ///
  /// `rsi` and `rdi` are argument registers on entry and the two general
  /// result words on return. `rbp` and the user `rsp` are preserved.
  public var rsi: UInt64 = 0, rdi: UInt64 = 0, rbp: UInt64 = 0, rsp: UInt64 = 0
  /// The low extended general-purpose registers.
  ///
  /// `r10`, `r8` and `r9` carry logical arguments in the x64 contract. `r11`
  /// is already architecturally clobbered by `syscall` and is not a result
  /// word; all four values remain part of the captured frame.
  public var r8: UInt64 = 0, r9: UInt64 = 0, r10: UInt64 = 0, r11: UInt64 = 0
  /// Callee-preserved extended registers captured and restored unchanged by
  /// the system-call entry body.
  public var r12: UInt64 = 0, r13: UInt64 = 0, r14: UInt64 = 0, r15: UInt64 = 0
  /// Create an all-zero frame for architecture entry code to populate.
  public init() {}
}

// Invariant: The buffers are handed on unchanged under the observed entry's
// contract.
/// Dispatch one x64 `syscall`. Only rax, rdx, rsi and rdi carry results back;
/// every other architectural register in the frame is preserved. rcx/r11 are
/// already defined as clobbered by the instruction and are not result words.
public func dispatchX64Syscall<P: CallProvider>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P
) -> X64SyscallOutcome {
  var observer = NoCallObserver()
  return unsafe dispatchX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider, observer: &observer)
}

// Invariant: `scratch` is the entry's private kernel storage, handed on under
// dispatchCall's contract.
/// `dispatchX64Syscall` with the call reported to `observer` (`CallObserver`).
@inlinable @inline(__always)
public func dispatchX64Syscall<P: CallProvider, O: CallObserver>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O
) -> X64SyscallOutcome {
  let arguments = CallRegisters(frame.rdi, frame.rsi, frame.rdx, frame.r10, frame.r8, frame.r9)
  switch unsafe dispatchCall(
    isa: .x64, savedPC: frame.rcx, libraryCode: libraryCode, userRange: userRange,
    number: frame.rax, registers: arguments, scratch: scratch, provider: &provider,
    observer: &observer)
  {
  case .terminateBadOrigin: return .terminateBadOrigin
  case .stopCaller: return .stopCaller
  case .returned(let result):
    frame.rax = result.status
    frame.rdx = result.detail
    frame.rsi = result.first
    frame.rdi = result.second
    return .resumeUser
  }
}
