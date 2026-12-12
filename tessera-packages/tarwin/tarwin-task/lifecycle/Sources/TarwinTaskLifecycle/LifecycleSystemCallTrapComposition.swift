import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinDiagnosticsKernel
import TarwinSyscall
import TarwinSyscallExact

/// Result of one aarch64 system-call entry whose LibTessera range was
/// resolved through the exact live process image association. `dispatched`
/// preserves the architecture dispatcher's own control-flow verdict;
/// `imageAssociationUnavailable` means no live lifecycle generation owns
/// image tables for the process, so the entry cannot honestly prove the
/// instruction origin policy of section 10.1.
public enum LifecycleImageBoundAarch64SystemCallOutcome: Equatable {
  case dispatched(Arm64TrapOutcome)
  case invalidMachineEvidence
  case imageAssociationUnavailable
}

/// Result of one x64 system-call entry whose LibTessera range was resolved
/// through the exact live process image association.
public enum LifecycleImageBoundX64SystemCallOutcome: Equatable {
  case dispatched(X64SyscallOutcome)
  case invalidMachineEvidence
  case imageAssociationUnavailable
}

/// Result of one rv64 system-call entry whose LibTessera range was resolved
/// through the exact live process image association.
public enum LifecycleImageBoundRv64SystemCallOutcome: Equatable {
  case dispatched(Rv64TrapOutcome)
  case invalidMachineEvidence
  case imageAssociationUnavailable
}

extension TaskLifecycleRegistry {
  /// View one pinned architecture trap allocation as the word storage the
  /// entry assembly wrote. The architecture layouts are word-only in the
  /// region this composition reads; the caller owns the frame exclusively
  /// for the duration of dispatch. Nil means size, base or alignment cannot
  /// be the architectural frame evidence claimed by the caller.
  // Invariant: the returned buffer borrows `frame` and never outlives this
  // dispatch. No byte outside the caller-supplied extent is named.
  @_semantics("tarwin.context.any")
  @unsafe private static func trapWords(
    _ frame: UnsafeMutableRawBufferPointer,
    allocationSize: Int,
    alignment: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard frame.count >= allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & UInt(alignment - 1) == 0
    else { return nil }
    return unsafe UnsafeMutableBufferPointer(
      start: base.assumingMemoryBound(to: UInt64.self), count: frame.count / 8)
  }

  /// Resolve the process's immutable LibTessera interval. Absence of the
  /// interval is representable as the empty range because exact dispatch
  /// already defines that input as a guaranteed bad origin; nil here is the
  /// much stronger composition failure of having no live association at all.
  @_semantics("tarwin.context.any")
  @unsafe private func imageBoundLibraryCode(process: UInt64) -> Range<UInt64>? {
    switch unsafe imageSystemCallRange(ofProcess: process) {
    case .range(let range): return range
    case .none: return 0..<0
    case .unavailable: return nil
    }
  }

  /// Decode the aarch64 frame pieces consumed by the syscall dispatcher.
  /// Requiring the lower-AArch64 synchronous vector keeps an interrupt or
  /// kernel synchronous frame from becoming a register source merely because
  /// the caller reached this entry after the wrong architecture outcome.
  @_semantics("tarwin.context.any")
  @unsafe private static func aarch64SystemCallFrame(
    _ frame: UnsafeMutableRawBufferPointer
  ) -> (
    esr: UInt64, spsr: UInt64, elr: UInt64, gprs: UnsafeMutableBufferPointer<UInt64>
  )? {
    guard let words = unsafe trapWords(
      frame, allocationSize: ArmTrapLayout.allocationSize, alignment: 16),
      unsafe words[ArmTrapLayout.vectorSlotKind / 8] == UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue),
      let base = words.baseAddress
    else { return nil }
    let gprs = unsafe UnsafeMutableBufferPointer(start: base, count: 31)
    return unsafe (
      words[ArmTrapLayout.esr / 8], words[ArmTrapLayout.spsr / 8],
      words[ArmTrapLayout.elr / 8], gprs)
  }

  /// Decode and validate the x64 syscall frame evidence. x64 syscall entry
  /// has no hardware exception vector in the IDT, so the architecture port's
  /// synthetic vector word and the user-entry bit are the exact binding that
  /// distinguishes this frame from a general-protection or page-fault frame.
  /// SYSCALL hardware also makes rcx the return RIP; requiring equality with
  /// the frame's machine-return word prevents an independently repaired or
  /// corrupted rcx from becoming instruction-origin evidence.
  @_semantics("tarwin.context.any")
  @unsafe private static func x64SystemCallFrame(
    _ frame: UnsafeMutableRawBufferPointer
  ) -> X64SyscallFrame? {
    guard let words = unsafe trapWords(
      frame, allocationSize: X64TrapLayout.allocationSize,
      alignment: X64TrapLayout.alignment),
      unsafe words[X64TrapLayout.vector / 8] == X64TrapLayout.syscallVector,
      unsafe words[X64TrapLayout.fromUser / 8] == 1,
      unsafe words[X64TrapLayout.rip / 8] == words[X64TrapLayout.rcx / 8]
    else { return nil }
    var result = X64SyscallFrame()
    unsafe result.rax = words[X64TrapLayout.rax / 8]
    unsafe result.rbx = words[X64TrapLayout.rbx / 8]
    unsafe result.rcx = words[X64TrapLayout.rcx / 8]
    unsafe result.rdx = words[X64TrapLayout.rdx / 8]
    unsafe result.rsi = words[X64TrapLayout.rsi / 8]
    unsafe result.rdi = words[X64TrapLayout.rdi / 8]
    unsafe result.rbp = words[X64TrapLayout.rbp / 8]
    unsafe result.rsp = words[X64TrapLayout.rsp / 8]
    unsafe result.r8 = words[X64TrapLayout.r8 / 8]
    unsafe result.r9 = words[X64TrapLayout.r9 / 8]
    unsafe result.r10 = words[X64TrapLayout.r10 / 8]
    unsafe result.r11 = words[X64TrapLayout.r11 / 8]
    unsafe result.r12 = words[X64TrapLayout.r12 / 8]
    unsafe result.r13 = words[X64TrapLayout.r13 / 8]
    unsafe result.r14 = words[X64TrapLayout.r14 / 8]
    unsafe result.r15 = words[X64TrapLayout.r15 / 8]
    return result
  }

  /// Publish the four result registers the x64 syscall contract allows the
  /// dispatcher to change. Every other word of the interrupted frame remains
  /// byte-for-byte the entry evidence.
  // Invariant: `words` is the validated complete x64 trap allocation from
  // `x64SystemCallFrame`; each offset is a public layout word inside it.
  @_semantics("tarwin.context.any")
  @unsafe private static func writeX64SystemCallResults(
    _ frame: UnsafeMutableRawBufferPointer, results: X64SyscallFrame
  ) {
    guard let words = unsafe trapWords(
      frame, allocationSize: X64TrapLayout.allocationSize,
      alignment: X64TrapLayout.alignment)
    else { return }
    unsafe words[X64TrapLayout.rax / 8] = results.rax
    unsafe words[X64TrapLayout.rdx / 8] = results.rdx
    unsafe words[X64TrapLayout.rsi / 8] = results.rsi
    unsafe words[X64TrapLayout.rdi / 8] = results.rdi
  }

  /// Populate the x0...x31 register view required by the rv64 dispatcher
  /// from the architecture frame's x1...x31 storage. `registerStorage` is
  /// caller-pinned 32-word scratch because x0 has no architectural frame
  /// byte; copying through it keeps this composition allocation-free.
  @_semantics("tarwin.context.any")
  @unsafe private static func rv64SystemCallFrame(
    _ frame: UnsafeMutableRawBufferPointer,
    registerStorage: UnsafeMutableBufferPointer<UInt64>
  ) -> (scause: UInt64, sstatus: UInt64, sepc: UInt64)? {
    guard registerStorage.count == 32,
      let words = unsafe trapWords(
        frame, allocationSize: Rv64TrapLayout.allocationSize,
        alignment: Rv64TrapLayout.alignment),
      unsafe words[Rv64TrapLayout.fromUser / 8] == 1
    else { return nil }
    unsafe registerStorage[0] = 0
    for register in 1..<32 {
      unsafe registerStorage[register] = words[register - 1]
    }
    return unsafe (
      words[Rv64TrapLayout.scause / 8], words[Rv64TrapLayout.sstatus / 8],
      words[Rv64TrapLayout.sepc / 8])
  }

  /// Publish the rv64 a0...a3 result words of a dispatch that may resume
  /// user execution. x0 remains absent from the architectural frame by
  /// construction and every non-result register preserves its entry value.
  // Invariant: `registerStorage` is the same validated 32-word view handed
  // to the dispatcher; frame layout offsets are inside the validated frame.
  @_semantics("tarwin.context.any")
  @unsafe private static func writeRv64SystemCallResults(
    _ frame: UnsafeMutableRawBufferPointer,
    registerStorage: UnsafeBufferPointer<UInt64>
  ) {
    guard registerStorage.count == 32,
      let words = unsafe trapWords(
        frame, allocationSize: Rv64TrapLayout.allocationSize,
        alignment: Rv64TrapLayout.alignment)
    else { return }
    unsafe words[Rv64TrapLayout.a0 / 8] = registerStorage[10]
    unsafe words[Rv64TrapLayout.a1 / 8] = registerStorage[11]
    unsafe words[Rv64TrapLayout.a2 / 8] = registerStorage[12]
    unsafe words[Rv64TrapLayout.a3 / 8] = registerStorage[13]
  }

  /// Dispatch one aarch64 lower-EL system-call trap using the exact live
  /// process's registered LibTessera interval. The frame is the pinned
  /// architectural allocation whose scalar evidence the trap classifier
  /// already validated; this entry rereads those words rather than accepting
  /// independently restated registers. A process with no recorded interval
  /// reaches the ordinary dispatcher with an empty interval and therefore
  /// receives the architecture's `terminateBadOrigin` verdict; only a missing
  /// live image association itself is `imageAssociationUnavailable`.
  ///
  /// `userRange` is the machine's user-address interval used for tail-copy
  /// validation, and `scratch` is private fixed kernel storage satisfying
  /// exact dispatch. The provider is entered at most once. `diagnostics` is
  /// the pinned canonical kernel log: if exact dispatch terminates a bad
  /// origin it records TARWIN-S0001 once with this process, CPU slot and
  /// monotonic timestamp source. Reporting is bounded evidence and never
  /// changes the control-flow verdict. This method does not reclassify
  /// independent exceptions: callers reach it only after the architecture
  /// trap composition has classified a system-call entry.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchAarch64SystemCall<P: CallProvider>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundAarch64SystemCallOutcome {
    guard let decoded = unsafe Self.aarch64SystemCallFrame(frame)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    return .dispatched(
      unsafe dispatchExactArm64EL0WithDiagnostics(
        esr: decoded.esr, spsr: decoded.spsr, elr: decoded.elr,
        gprs: decoded.gprs, libraryCode: libraryCode, userRange: userRange,
        scratch: scratch, provider: &provider,
        diagnostics: diagnostics, process: process, cpu: cpu, at: at))
  }

  /// The observed form of `dispatchAarch64SystemCall`, preserving the exact
  /// system-call hook site's entry/exit reports for a composed observer.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchAarch64SystemCall<P: CallProvider, O: CallObserver>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundAarch64SystemCallOutcome {
    guard let decoded = unsafe Self.aarch64SystemCallFrame(frame)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    return .dispatched(
      unsafe dispatchExactArm64EL0WithDiagnostics(
        esr: decoded.esr, spsr: decoded.spsr, elr: decoded.elr,
        gprs: decoded.gprs, libraryCode: libraryCode, userRange: userRange,
        scratch: scratch, provider: &provider, observer: &observer,
        diagnostics: diagnostics, process: process, cpu: cpu, at: at))
  }

  /// Dispatch one x64 syscall frame using the exact live process's
  /// registered LibTessera interval. Register inputs are copied once out of
  /// the pinned architectural trap allocation; only a resumable dispatch's
  /// four architectural result registers are written back. All other frame
  /// state, including rcx/r11 and the callee-preserved registers, remains
  /// the evidence captured by entry. Bad-origin termination writes exactly
  /// one TARWIN-S0001 report to the borrowed diagnostics log without changing
  /// the verdict.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchX64SystemCall<P: CallProvider>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundX64SystemCallOutcome {
    guard var syscallFrame = unsafe Self.x64SystemCallFrame(frame)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    let outcome = unsafe dispatchExactX64SyscallWithDiagnostics(
      frame: &syscallFrame, libraryCode: libraryCode, userRange: userRange,
      scratch: scratch, provider: &provider,
      diagnostics: diagnostics, process: process, cpu: cpu, at: at)
    if case .resumeUser = outcome {
      unsafe Self.writeX64SystemCallResults(frame, results: syscallFrame)
    }
    return .dispatched(outcome)
  }

  /// The observed form of `dispatchX64SystemCall`.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchX64SystemCall<P: CallProvider, O: CallObserver>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundX64SystemCallOutcome {
    guard var syscallFrame = unsafe Self.x64SystemCallFrame(frame)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    let outcome = unsafe dispatchExactX64SyscallWithDiagnostics(
      frame: &syscallFrame, libraryCode: libraryCode, userRange: userRange,
      scratch: scratch, provider: &provider, observer: &observer,
      diagnostics: diagnostics, process: process, cpu: cpu, at: at)
    if case .resumeUser = outcome {
      unsafe Self.writeX64SystemCallResults(frame, results: syscallFrame)
    }
    return .dispatched(outcome)
  }

  /// Dispatch one rv64 user-ecall frame using the exact live process's
  /// registered LibTessera interval. `registerStorage` is caller-pinned
  /// 32-word scratch used because the architectural frame omits hard-wired
  /// x0; it is repopulated from the frame before every dispatch and only the
  /// four architectural result registers are copied back for a resumable
  /// outcome. Bad-origin termination writes exactly one TARWIN-S0001 report
  /// to the borrowed diagnostics log without changing the verdict.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchRv64SystemCall<P: CallProvider>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundRv64SystemCallOutcome {
    guard let decoded = unsafe Self.rv64SystemCallFrame(
      frame, registerStorage: registerStorage)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    let outcome = unsafe dispatchExactRv64EL0WithDiagnostics(
      scause: decoded.scause, sstatus: decoded.sstatus, sepc: decoded.sepc,
      gprs: registerStorage, libraryCode: libraryCode, userRange: userRange,
      scratch: scratch, provider: &provider,
      diagnostics: diagnostics, process: process, cpu: cpu, at: at)
    if case .resumeUser = outcome {
      unsafe Self.writeRv64SystemCallResults(
        frame, registerStorage: UnsafeBufferPointer(registerStorage))
    }
    return .dispatched(outcome)
  }

  /// The observed form of `dispatchRv64SystemCall`.
  @_semantics("tarwin.context.any")
  @unsafe public func dispatchRv64SystemCall<P: CallProvider, O: CallObserver>(
    frame: UnsafeMutableRawBufferPointer,
    process: UInt64,
    userRange: Range<UInt64>,
    scratch: UnsafeMutableBufferPointer<UInt64>,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    provider: inout P,
    observer: inout O,
    diagnostics: borrowing KernelDiagnosticsLog,
    cpu: UInt64,
    at: () -> UInt64
  ) -> LifecycleImageBoundRv64SystemCallOutcome {
    guard let decoded = unsafe Self.rv64SystemCallFrame(
      frame, registerStorage: registerStorage)
    else { return .invalidMachineEvidence }
    guard let libraryCode = unsafe imageBoundLibraryCode(process: process)
    else { return .imageAssociationUnavailable }
    let outcome = unsafe dispatchExactRv64EL0WithDiagnostics(
      scause: decoded.scause, sstatus: decoded.sstatus, sepc: decoded.sepc,
      gprs: registerStorage, libraryCode: libraryCode, userRange: userRange,
      scratch: scratch, provider: &provider, observer: &observer,
      diagnostics: diagnostics, process: process, cpu: cpu, at: at)
    if case .resumeUser = outcome {
      unsafe Self.writeRv64SystemCallResults(
        frame, registerStorage: UnsafeBufferPointer(registerStorage))
    }
    return .dispatched(outcome)
  }
}
