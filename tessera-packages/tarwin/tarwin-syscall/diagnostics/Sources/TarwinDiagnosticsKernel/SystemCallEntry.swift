import TarwinABI
import TarwinSyscall
import TarwinSyscallExact

/// Exact system-call entry with the diagnostics composition attached.
///
/// Tarwin §10.1 makes a system-call instruction outside executable
/// LibTessera code `TARWIN-S0001`, and §28 requires the diagnostic to reach
/// the canonical kernel log rather than remain a trap-path side effect known
/// only to the process teardown path. These adapters close that composition:
/// architecture entry code supplies the process koid, CPU slot and monotonic
/// clock it already owns, then receives exactly the underlying dispatcher's
/// outcome. Ordinary calls, terminal exits and non-system synchronous
/// exceptions are passed through without touching the log; only the exact
/// `terminateBadOrigin` edge writes one report.
///
/// The timestamp function is non-escaping kernel clock access. The report is
/// synchronous bounded-ring work on the trapping CPU; allocation or blocking
/// would make the mandatory termination path depend on optional services.
/// The instruction address named by TARWIN-S0001 evidence.
///
/// Trap architectures differ in whether their saved program counter names the
/// entry instruction or the return address. Diagnostics must use the same
/// instruction address the origin proof tested; when that PC is so malformed
/// that no instruction address can be reconstructed, the raw saved PC is the
/// only honest remaining evidence.
@usableFromInline
@inlinable
func systemCallDiagnosticPC(_ isa: CallISA, savedPC: UInt64) -> UInt64 {
  isa.instruction(savedPC: savedPC) ?? savedPC
}

/// Dispatch an exact aarch64 `svc #0` and publish its bad-origin diagnostic.
///
/// The arguments, origin proof, observer reports and return outcome are the
/// unmodified `dispatchExactArm64EL0` contract. This function adds only the
/// mandated kernel-log record when that outcome is `terminateBadOrigin`. A
/// full ring does not alter termination: reporting is best-effort bounded
/// evidence while process termination remains mandatory.
// Invariant: `gprs` and `scratch` are handed on under the exact entry's
// contract. The trap-frame words are never retained beyond the dispatch.
@inlinable @inline(__always)
public func dispatchExactArm64EL0WithDiagnostics<P: CallProvider, O: CallObserver>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> Arm64TrapOutcome {
  let outcome = unsafe dispatchExactArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.aarch64, savedPC: elr), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved exact aarch64 entry with bad-origin diagnostics attached.
// Invariant: the buffers are handed on unchanged under the observed adapter's
// contract.
public func dispatchExactArm64EL0WithDiagnostics<P: CallProvider>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, diagnostics: borrowing KernelDiagnosticsLog,
  process: UInt64, cpu: UInt64, at: () -> UInt64
) -> Arm64TrapOutcome {
  let outcome = unsafe dispatchExactArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.aarch64, savedPC: elr), cpu: cpu, at: at)
  }
  return outcome
}

/// Dispatch an exact x64 `syscall` and publish its bad-origin diagnostic.
///
/// Only the `terminateBadOrigin` outcome writes a report. The frame mutation,
/// observer reports and result-register contract remain those of
/// `dispatchExactX64Syscall`, so composing diagnostics cannot hide or change
/// ordinary system-call behavior.
// Invariant: `scratch` is private kernel storage under the exact entry's
// contract; no user integer is converted into a pointer here.
@inlinable @inline(__always)
public func dispatchExactX64SyscallWithDiagnostics<P: CallProvider, O: CallObserver>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> X64SyscallOutcome {
  let pc = frame.rcx
  let outcome = unsafe dispatchExactX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.x64, savedPC: pc), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved exact x64 entry with bad-origin diagnostics attached.
// Invariant: `scratch` is handed on unchanged under the observed adapter's
// contract.
public func dispatchExactX64SyscallWithDiagnostics<P: CallProvider>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> X64SyscallOutcome {
  let pc = frame.rcx
  let outcome = unsafe dispatchExactX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.x64, savedPC: pc), cpu: cpu, at: at)
  }
  return outcome
}

/// Dispatch an exact rv64 `ecall` and publish its bad-origin diagnostic.
///
/// `sepc` is both the origin evidence and the diagnostic detail because rv64
/// trap state names the excepting instruction itself. All other outcomes are
/// exactly the underlying dispatcher's outcomes and never write a report.
// Invariant: `gprs` and `scratch` are handed on under the exact entry's
// contract. The trap-frame words are never retained beyond the dispatch.
@inlinable @inline(__always)
public func dispatchExactRv64EL0WithDiagnostics<P: CallProvider, O: CallObserver>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> Rv64TrapOutcome {
  let outcome = unsafe dispatchExactRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs,
    libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.rv64, savedPC: sepc), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved exact rv64 entry with bad-origin diagnostics attached.
// Invariant: the buffers are handed on unchanged under the observed adapter's
// contract.
public func dispatchExactRv64EL0WithDiagnostics<P: CallProvider>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, diagnostics: borrowing KernelDiagnosticsLog,
  process: UInt64, cpu: UInt64, at: () -> UInt64
) -> Rv64TrapOutcome {
  let outcome = unsafe dispatchExactRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs,
    libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.rv64, savedPC: sepc), cpu: cpu, at: at)
  }
  return outcome
}

/// Dispatch a production aarch64 `svc #0` and publish its bad-origin
/// diagnostic. This is the same composition edge as the exact-entry adapter,
/// retained for the production trap decoder used by the current bootstrap and
/// user-trap evidence while compositions migrate to `TarwinSyscallExact`.
// Invariant: `gprs` and `scratch` are handed on under the production entry's
// contract. The trap-frame words are never retained beyond the dispatch.
@inlinable @inline(__always)
public func dispatchArm64EL0WithDiagnostics<P: CallProvider, O: CallObserver>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> Arm64TrapOutcome {
  let outcome = unsafe dispatchArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.aarch64, savedPC: elr), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved production aarch64 entry with bad-origin diagnostics attached.
// Invariant: the buffers are handed on unchanged under the observed adapter's
// contract.
public func dispatchArm64EL0WithDiagnostics<P: CallProvider>(
  esr: UInt64, spsr: UInt64, elr: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, diagnostics: borrowing KernelDiagnosticsLog,
  process: UInt64, cpu: UInt64, at: () -> UInt64
) -> Arm64TrapOutcome {
  let outcome = unsafe dispatchArm64EL0(
    esr: esr, spsr: spsr, elr: elr, gprs: gprs, libraryCode: libraryCode,
    userRange: userRange, scratch: scratch, provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.aarch64, savedPC: elr), cpu: cpu, at: at)
  }
  return outcome
}

/// Dispatch a production x64 `syscall` and publish its bad-origin diagnostic.
/// Frame mutation, observer reports and result-register behavior remain the
/// production entry's; only the terminal bad-origin edge touches the log.
// Invariant: `scratch` is handed on under the production entry's contract; no
// user integer is converted into a pointer here.
@inlinable @inline(__always)
public func dispatchX64SyscallWithDiagnostics<P: CallProvider, O: CallObserver>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> X64SyscallOutcome {
  let pc = frame.rcx
  let outcome = unsafe dispatchX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.x64, savedPC: pc), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved production x64 entry with bad-origin diagnostics attached.
// Invariant: `scratch` is handed on unchanged under the observed adapter's
// contract.
public func dispatchX64SyscallWithDiagnostics<P: CallProvider>(
  frame: inout X64SyscallFrame, libraryCode: Range<UInt64>, userRange: Range<UInt64>,
  scratch: UnsafeMutableBufferPointer<UInt64>, provider: inout P,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> X64SyscallOutcome {
  let pc = frame.rcx
  let outcome = unsafe dispatchX64Syscall(
    frame: &frame, libraryCode: libraryCode, userRange: userRange,
    scratch: scratch, provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.x64, savedPC: pc), cpu: cpu, at: at)
  }
  return outcome
}

/// Dispatch a production rv64 `ecall` and publish its bad-origin diagnostic.
/// `sepc` is both the origin evidence and diagnostic detail because it names
/// the excepting instruction itself.
// Invariant: `gprs` and `scratch` are handed on under the production entry's
// contract. The trap-frame words are never retained beyond the dispatch.
@inlinable @inline(__always)
public func dispatchRv64EL0WithDiagnostics<P: CallProvider, O: CallObserver>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, observer: inout O,
  diagnostics: borrowing KernelDiagnosticsLog, process: UInt64, cpu: UInt64,
  at: () -> UInt64
) -> Rv64TrapOutcome {
  let outcome = unsafe dispatchRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs,
    libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider, observer: &observer)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.rv64, savedPC: sepc), cpu: cpu, at: at)
  }
  return outcome
}

/// Unobserved production rv64 entry with bad-origin diagnostics attached.
// Invariant: the buffers are handed on unchanged under the observed adapter's
// contract.
public func dispatchRv64EL0WithDiagnostics<P: CallProvider>(
  scause: UInt64, sstatus: UInt64, sepc: UInt64,
  gprs: UnsafeMutableBufferPointer<UInt64>, libraryCode: Range<UInt64>,
  userRange: Range<UInt64>, scratch: UnsafeMutableBufferPointer<UInt64>,
  provider: inout P, diagnostics: borrowing KernelDiagnosticsLog,
  process: UInt64, cpu: UInt64, at: () -> UInt64
) -> Rv64TrapOutcome {
  let outcome = unsafe dispatchRv64EL0(
    scause: scause, sstatus: sstatus, sepc: sepc, gprs: gprs,
    libraryCode: libraryCode, userRange: userRange, scratch: scratch,
    provider: &provider)
  if case .terminateBadOrigin = outcome {
    _ = diagnostics.reportSystemCallOutsideLibTessera(
      process: process, pc: systemCallDiagnosticPC(.rv64, savedPC: sepc), cpu: cpu, at: at)
  }
  return outcome
}
