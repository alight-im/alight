import TarwinArchX64
import TarwinTaskCore

/// x64 thread evidence a trap frame cannot carry but the public
/// `user_regs_struct` crash layout requires. These are machine/context-switch
/// facts of the interrupted thread, not policy defaults: the collector copies
/// exactly what the architecture composition supplies and therefore never
/// relabels the kernel diagnostic trap-frame order as the public order.
public struct X64PublicCrashRegisterState: Equatable, Sendable {
  /// The interrupted thread's original system-call number evidence. Exception
  /// entries that have no system-call number carry the architecture's exact
  /// no-call marker here; the collector deliberately does not invent one.
  public let originalRax: UInt64
  /// User GS base saved with the interrupted thread.
  public let gsBase: UInt64
  /// User data and extra segment selector evidence saved with the thread.
  public let ds: UInt64
  public let es: UInt64
  /// User FS and GS selector evidence. These are selectors, not the FS/GS
  /// base addresses carried separately by the public layout.
  public let fs: UInt64
  public let gs: UInt64

  public init(
    originalRax: UInt64,
    gsBase: UInt64,
    ds: UInt64,
    es: UInt64,
    fs: UInt64,
    gs: UInt64
  ) {
    self.originalRax = originalRax
    self.gsBase = gsBase
    self.ds = ds
    self.es = es
    self.fs = fs
    self.gs = gs
  }
}

/// Architecture crash-register collection for the public debugger vector.
/// aarch64 and rv64 can project their canonical diagnostic snapshots because
/// those snapshots contain the public layout; x64 cannot. This boundary makes
/// the x64 transformation explicit: general registers are rearranged from the
/// architectural trap frame into public order, while original-rax, GS-base and
/// segment evidence arrive as exact thread state rather than being fabricated.
@safe
public enum LifecyclePublicCrashRegisterCollection {
  // Invariant: `frame` is the pinned x64 trap allocation. The caller first
  // proves the allocation size and alignment; every load below uses a public
  // X64TrapLayout word offset inside that allocation.
  @_semantics("tarwin.context.any")
  private static func loadX64Word(_ frame: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    unsafe frame.baseAddress.unsafelyUnwrapped.load(fromByteOffset: offset, as: UInt64.self)
  }

  // Invariant: `frame` is pinned for the call. This only proves allocation
  // shape and a nonzero thread-control base; it deliberately places no policy
  // requirement on the explicit segment and original-rax evidence because
  // zero can be a valid architectural selector, base or no-call marker in
  // those fields.
  @_semantics("tarwin.context.any")
  private static func validX64Frame(
    _ frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64
  ) -> Bool {
    guard let base = frame.baseAddress else { return false }
    let address = UInt(bitPattern: base)
    return frame.count >= X64TrapLayout.allocationSize
      && address & UInt(X64TrapLayout.alignment - 1) == 0
      && x64FSBase != 0
  }

  /// Collect x64's canonical public crash-register vector directly from the
  /// interrupted trap frame and explicit thread evidence. The public order is
  /// r15, r14, r13, r12, rbp, rbx, r11, r10, r9, r8, rax, rcx, rdx, rsi, rdi,
  /// original-rax, rip, cs, eflags, rsp, ss, FS base, GS base, ds, es, fs and
  /// gs. Nil means the frame or nonzero FS-base proof is malformed; output is
  /// owned fixed storage and no user memory is read.
  // Invariant: `frame` is the pinned architecture allocation for the call.
  // `validX64Frame` precedes every load and covers the complete set of public
  // X64TrapLayout offsets used below.
  @_semantics("tarwin.context.any")
  @unsafe public static func x64Vector(
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64,
    state: X64PublicCrashRegisterState
  ) -> PublicCrashRegisterVector? {
    guard unsafe validX64Frame(frame, x64FSBase: x64FSBase) else { return nil }
    return PublicCrashRegisterVector(isa: .x64, wordCount: 27) { index in
      switch index {
      case 0: unsafe loadX64Word(frame, at: X64TrapLayout.r15)
      case 1: unsafe loadX64Word(frame, at: X64TrapLayout.r14)
      case 2: unsafe loadX64Word(frame, at: X64TrapLayout.r13)
      case 3: unsafe loadX64Word(frame, at: X64TrapLayout.r12)
      case 4: unsafe loadX64Word(frame, at: X64TrapLayout.rbp)
      case 5: unsafe loadX64Word(frame, at: X64TrapLayout.rbx)
      case 6: unsafe loadX64Word(frame, at: X64TrapLayout.r11)
      case 7: unsafe loadX64Word(frame, at: X64TrapLayout.r10)
      case 8: unsafe loadX64Word(frame, at: X64TrapLayout.r9)
      case 9: unsafe loadX64Word(frame, at: X64TrapLayout.r8)
      case 10: unsafe loadX64Word(frame, at: X64TrapLayout.rax)
      case 11: unsafe loadX64Word(frame, at: X64TrapLayout.rcx)
      case 12: unsafe loadX64Word(frame, at: X64TrapLayout.rdx)
      case 13: unsafe loadX64Word(frame, at: X64TrapLayout.rsi)
      case 14: unsafe loadX64Word(frame, at: X64TrapLayout.rdi)
      case 15: state.originalRax
      case 16: unsafe loadX64Word(frame, at: X64TrapLayout.rip)
      case 17: unsafe loadX64Word(frame, at: X64TrapLayout.cs)
      case 18: unsafe loadX64Word(frame, at: X64TrapLayout.rflags)
      case 19: unsafe loadX64Word(frame, at: X64TrapLayout.rsp)
      case 20: unsafe loadX64Word(frame, at: X64TrapLayout.ss)
      case 21: x64FSBase
      case 22: state.gsBase
      case 23: state.ds
      case 24: state.es
      case 25: state.fs
      case 26: state.gs
      default: 0
      }
    }
  }
}

/// Result of attempting to capture backing-failure evidence. A malformed
/// frame, wrong-shape register storage, thread-pointer mismatch or missing
/// x64 public evidence is invalid machine evidence and preserves whatever
/// backtrace-capture terminator was reached; it is never repaired into a
/// plausible crash report.
public enum LifecycleBackingFailureCaptureAssessment {
  case captured(evidence: BackingFailureEvidence, backtraceCapture: FrameBacktraceCapture)
  case invalidMachineEvidence(FrameBacktraceCapture)
}

/// Final result of backing-failure capture and termination at one trap
/// boundary. Capture failure is distinct from every termination outcome
/// because no reportable typed public evidence exists in that case.
public enum LifecycleBackingFailureTerminationOutcome: Equatable, Sendable {
  case terminated(
    outcome: ProcessBackingFailureTerminationOutcome,
    backtraceCapture: FrameBacktraceCapture)
  case invalidMachineEvidence(FrameBacktraceCapture)
}

extension LifecyclePublicCrashRegisterCollection {
  private static func captureNotAttempted() -> FrameBacktraceCapture {
    FrameBacktraceCapture(frameCount: 0, termination: .captureNotAttempted)
  }

  /// Capture backing-failure evidence from one pinned architecture trap
  /// frame. Register projection and frame-chain capture are exactly the
  /// lifecycle exception projection's machine-validation rules, including
  /// admitted-thread-pointer equality, but the register vector emitted for
  /// the crash report is the public debugger vector rather than the larger
  /// diagnostic snapshot. aarch64 and rv64 use their total diagnostic
  /// projection; x64 requires `x64State` and uses the explicit collector.
  ///
  /// A malformed or truncated frame chain does not suppress termination
  /// evidence: the exact captured prefix is retained and its terminator is
  /// returned beside it. Nil-shaped machine evidence, mismatched thread
  /// identity or absent x64 public state is invalid machine evidence instead.
  // Invariant: `frame`, `registerStorage` and `backtraceStorage` are pinned
  // for the whole evidence lifetime expected by the caller. Projection
  // validates machine evidence before output mutation or user-frame reads;
  // the public vector copies into owned fixed storage before the borrowed
  // backtrace prefix is exposed.
  @_semantics("tarwin.context.any")
  @unsafe public static func captureBackingFailure(
    isa: TaskISA,
    faultingAddress: UInt64,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    x64State: X64PublicCrashRegisterState? = nil,
    admittedThreadPointer: UInt64,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    readWord: (UInt64) -> UInt64?
  ) -> LifecycleBackingFailureCaptureAssessment {
    // x64's missing public-thread evidence is malformed machine input in its
    // own right. Refuse it before projection or frame-chain capture rather
    // than reading user memory for evidence that cannot become a report.
    if isa == .x64, x64State == nil {
      return .invalidMachineEvidence(captureNotAttempted())
    }
    guard let captured = unsafe LifecycleExceptionRegisterProjection.capture(
      isa: isa,
      // Backing failure has no synchronous-fault kind. Permission is used
      // only inside the capture helper's temporary message construction; the
      // evidence returned here carries neither that kind nor the temporary
      // message, while its register and frame-chain validation rules are the
      // exact trap-capture rules.
      kind: .permission,
      faultingAddress: faultingAddress,
      frame: frame,
      x64FSBase: x64FSBase,
      admittedThreadPointer: admittedThreadPointer,
      registerStorage: registerStorage,
      backtraceStorage: backtraceStorage,
      readWord: readWord)
    else {
      return .invalidMachineEvidence(captureNotAttempted())
    }

    let registers = unsafe UnsafeBufferPointer(
      start: registerStorage.baseAddress, count: registerStorage.count)
    let vector: PublicCrashRegisterVector?
    switch isa {
    case .aarch64, .rv64:
      vector = unsafe PublicCrashRegisterVector(projectingDiagnostic: isa, words: registers)
    case .x64:
      guard let x64State else {
        return .invalidMachineEvidence(captured.backtraceCapture)
      }
      vector = unsafe x64Vector(frame: frame, x64FSBase: x64FSBase, state: x64State)
    }
    guard let vector, vector.isa == isa else {
      return .invalidMachineEvidence(captured.backtraceCapture)
    }

    let frameCount = captured.backtraceCapture.frameCount
    guard frameCount >= 0, frameCount <= backtraceStorage.count else {
      return .invalidMachineEvidence(captured.backtraceCapture)
    }
    let backtrace: UnsafeBufferPointer<UInt64>
    if frameCount == 0 {
      unsafe backtrace = UnsafeBufferPointer(start: nil, count: 0)
    } else {
      unsafe backtrace = UnsafeBufferPointer(
        start: backtraceStorage.baseAddress, count: frameCount)
    }
    guard unsafe (backtrace.baseAddress != nil || frameCount == 0) else {
      return .invalidMachineEvidence(captured.backtraceCapture)
    }
    let evidence = unsafe BackingFailureEvidence(
      faultingAddress: faultingAddress,
      registers: vector,
      backtrace: backtrace)
    return .captured(evidence: evidence, backtraceCapture: captured.backtraceCapture)
  }

  /// Capture and terminate one memory-owner-proved backing failure. Execution
  /// ownership is checked before the first trap-frame or user-frame-memory
  /// access; `terminateForBackingFailure` then repeats those checks as the
  /// authoritative serialized mutation edge. This ordering mirrors exception
  /// capture delivery and prevents a stale token from causing even a read of
  /// machine or user memory.
  // Invariant: all pinned-storage and non-reentrancy contracts are those of
  // `captureBackingFailure` and `ProcessExecutionLifecycle
  // .terminateForBackingFailure`.
  @_semantics("tarwin.context.any")
  @unsafe public static func captureAndTerminateBackingFailure(
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    faultingAddress: UInt64,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    x64State: X64PublicCrashRegisterState? = nil,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    sendCrashReport: (BackingFailureEvidence) -> Void = { _ in },
    recordCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleBackingFailureTerminationOutcome {
    let notAttempted = captureNotAttempted()
    guard !lifecycle.isTerminated else {
      return .terminated(outcome: .processAlreadyTerminated, backtraceCapture: notAttempted)
    }
    guard let snapshot = lifecycle.threadSnapshot(of: token) else {
      return .terminated(outcome: .invalidToken, backtraceCapture: notAttempted)
    }
    guard snapshot.phase == .running else {
      return .terminated(outcome: .invalidFaultingState, backtraceCapture: notAttempted)
    }

    switch unsafe captureBackingFailure(
      isa: snapshot.isa,
      faultingAddress: faultingAddress,
      frame: frame,
      x64FSBase: x64FSBase,
      x64State: x64State,
      admittedThreadPointer: snapshot.threadPointer,
      registerStorage: registerStorage,
      backtraceStorage: backtraceStorage,
      readWord: readWord)
    {
    case .invalidMachineEvidence(let capture):
      return .invalidMachineEvidence(capture)
    case .captured(let evidence, let capture):
      guard evidence.faultingAddress == faultingAddress else {
        return .invalidMachineEvidence(capture)
      }
      let outcome = lifecycle.terminateForBackingFailure(
        evidence,
        faulting: token,
        resources: resources,
        jobs: &jobs,
        sendCrashReport: sendCrashReport,
        recordCrashReport: recordCrashReport,
        alreadyAtSafePoint: alreadyAtSafePoint)
      return .terminated(outcome: outcome, backtraceCapture: capture)
    }
  }
}
