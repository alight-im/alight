import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinTaskCore

/// Projection from one pinned architecture trap allocation into the canonical
/// section-11.4 register snapshot owned by TarwinTaskCore. This is the exact
/// architecture join: trap-entry storage remains private to the architecture
/// package, while exception routing, crash reporting and channel senders see
/// one stable word order per ISA. The projection copies only user integer and
/// control evidence; it never exposes kernel stack/control words, PAC key
/// material or lazy extended-vector storage.
///
/// x64's architectural FS base is an explicit input because user FS base is
/// switched through the x64 MSR path rather than stored in the interrupt
/// frame. The caller supplies the exact thread value saved by context switch;
/// a zero value is refused before output mutation because it cannot be a
/// valid user thread-control block for a created thread.
@safe
public enum LifecycleExceptionRegisterProjection {
  // Invariant: The caller checked that `frame` contains the architecture's
  // whole trap allocation and is 8-byte aligned before any use. Every offset
  // passed here is a public layout constant inside that checked allocation,
  // so one word load cannot cross the frame's end or use misaligned memory.
  @_semantics("tarwin.context.any")
  private static func loadWord(_ frame: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    unsafe frame.baseAddress.unsafelyUnwrapped.load(fromByteOffset: offset, as: UInt64.self)
  }

  // Invariant: `frame` is the pinned trap allocation and `output` is pinned
  // caller storage, both alive for the call. `validated` proves count and
  // alignment for every load/store below; all projection paths validate every
  // fallible input before writing the first output word.
  @_semantics("tarwin.context.any")
  private static func validated(
    isa: TaskISA,
    frame: UnsafeRawBufferPointer,
    output: UnsafeMutableBufferPointer<UInt64>,
    x64FSBase: UInt64
  ) -> Bool {
    guard output.count == ExceptionRegisterSnapshotShape.wordCount(for: isa),
      unsafe output.baseAddress != nil, let base = unsafe frame.baseAddress
    else { return false }
    let required: Int
    let alignment: Int
    switch isa {
    case .aarch64:
      required = ArmTrapLayout.allocationSize
      alignment = 16
    case .x64:
      required = X64TrapLayout.allocationSize
      alignment = X64TrapLayout.alignment
    case .rv64:
      required = Rv64TrapLayout.allocationSize
      alignment = Rv64TrapLayout.alignment
    }
    let frameAddress = unsafe UInt(bitPattern: base)
    guard frame.count >= required, frameAddress & UInt(alignment - 1) == 0
    else { return false }
    if isa == .x64, x64FSBase == 0 { return false }
    return true
  }

  /// Copy the exact canonical register evidence for `isa`. False means the
  /// frame shape, output shape or required x64 thread evidence was malformed;
  /// in every false case output is unchanged. The scalar frame pointer and PC
  /// used by trap dispatch can then be compared with the canonical snapshot,
  /// so mixed machine evidence fails closed before backtrace capture.
  // Invariant: `frame` and `output` are pinned caller storage for the call.
  // `validated` is the only admission to word loads/stores; copies use only
  // public architecture layout offsets inside the checked allocation and
  // canonical indexes inside the exact-count output.
  @_semantics("tarwin.context.any")
  @unsafe public static func project(
    isa: TaskISA,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard unsafe validated(isa: isa, frame: frame, output: output, x64FSBase: x64FSBase)
    else { return false }

    switch isa {
    case .aarch64:
      for index in 0..<31 {
        unsafe output[index] = unsafe loadWord(frame, at: index * 8)
      }
      unsafe output[31] = unsafe loadWord(frame, at: ArmTrapLayout.sp)
      unsafe output[32] = unsafe loadWord(frame, at: ArmTrapLayout.elr)
      unsafe output[33] = unsafe loadWord(frame, at: ArmTrapLayout.spsr)
      unsafe output[34] = unsafe loadWord(frame, at: ArmTrapLayout.esr)
      unsafe output[35] = unsafe loadWord(frame, at: ArmTrapLayout.tpidr)
      unsafe output[36] = unsafe loadWord(frame, at: ArmTrapLayout.fpcr)
      unsafe output[37] = unsafe loadWord(frame, at: ArmTrapLayout.fpsr)
      unsafe output[38] = unsafe loadWord(frame, at: ArmTrapLayout.userGCSPointer)
      unsafe output[39] = unsafe loadWord(frame, at: ArmTrapLayout.userPermissionOverlay)

    case .x64:
      for index in 0..<16 {
        unsafe output[index] = unsafe loadWord(frame, at: index * 8)
      }
      unsafe output[16] = unsafe loadWord(frame, at: X64TrapLayout.rip)
      unsafe output[17] = unsafe loadWord(frame, at: X64TrapLayout.rflags)
      unsafe output[18] = unsafe loadWord(frame, at: X64TrapLayout.cs)
      unsafe output[19] = unsafe loadWord(frame, at: X64TrapLayout.ss)
      unsafe output[20] = unsafe loadWord(frame, at: X64TrapLayout.error)
      unsafe output[21] = unsafe loadWord(frame, at: X64TrapLayout.vector)
      unsafe output[22] = unsafe loadWord(frame, at: X64TrapLayout.cr2)
      unsafe output[23] = unsafe loadWord(frame, at: X64TrapLayout.userCET)
      unsafe output[24] = unsafe loadWord(frame, at: X64TrapLayout.userSSP)
      unsafe output[25] = unsafe loadWord(frame, at: X64TrapLayout.xfdError)
      unsafe output[26] = x64FSBase

    case .rv64:
      for index in 0..<31 {
        unsafe output[index] = unsafe loadWord(frame, at: index * 8)
      }
      unsafe output[31] = unsafe loadWord(frame, at: Rv64TrapLayout.sepc)
      unsafe output[32] = unsafe loadWord(frame, at: Rv64TrapLayout.sstatus)
      unsafe output[33] = unsafe loadWord(frame, at: Rv64TrapLayout.scause)
      unsafe output[34] = unsafe loadWord(frame, at: Rv64TrapLayout.stval)
      unsafe output[35] = unsafe loadWord(frame, at: Rv64TrapLayout.fcsr)
      unsafe output[36] = unsafe loadWord(frame, at: Rv64TrapLayout.userSSP)
    }
    return true
  }

  /// Project trap-frame registers and immediately capture the frame-pointer
  /// exception evidence from those same words. The interrupted PC and frame
  /// pointer passed to `ExceptionCapture` are derived from the projected
  /// snapshot rather than supplied as a second authority, so trap-dispatch
  /// transcription cannot mix two register images. `admittedThreadPointer` is
  /// the execution owner proved by lifecycle/context switch; it must equal the
  /// thread-pointer word carried by the frame or x64 FS-base evidence. Nil
  /// means malformed frame, output or thread evidence, leaves the output
  /// storage unwritten and performs no user frame memory read; a nonnil result
  /// preserves `ExceptionCapture`'s own backtrace/message outcome exactly.
  // Invariant: `frame`, `registerStorage` and `backtraceStorage` are pinned
  // caller storage for the whole call; `readWord` is the memory owner's
  // fault-safe exact user-word read. Projection validation precedes output
  // mutation and therefore precedes every user-frame read.
  @_semantics("tarwin.context.any")
  @unsafe public static func capture(
    isa: TaskISA,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    admittedThreadPointer: UInt64,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    readWord: (UInt64) -> UInt64?
  ) -> ExceptionCaptureResult? {
    guard admittedThreadPointer != 0,
      unsafe validated(
        isa: isa, frame: frame, output: registerStorage, x64FSBase: x64FSBase)
    else { return nil }
    // Validate the admitted thread pointer before the first output mutation.
    // The frame/control-switch value is machine evidence for exactly one
    // execution generation; copying it before proving that identity could
    // leave a half-trusted register image behind for a malformed trap.
    let evidenceThreadPointer: UInt64
    switch isa {
    case .aarch64:
      evidenceThreadPointer = unsafe loadWord(frame, at: ArmTrapLayout.tpidr)
    case .x64:
      evidenceThreadPointer = x64FSBase
    case .rv64:
      evidenceThreadPointer = unsafe loadWord(frame, at: Rv64TrapLayout.tp)
    }
    guard evidenceThreadPointer == admittedThreadPointer else { return nil }
    guard unsafe project(
      isa: isa, frame: frame, x64FSBase: x64FSBase, into: registerStorage)
    else { return nil }
    let registers = unsafe UnsafeBufferPointer(
      start: registerStorage.baseAddress, count: registerStorage.count)
    guard let interruptedPC = unsafe ExceptionRegisterSnapshotShape.interruptedPC(isa: isa, words: registers),
      let framePointer = unsafe ExceptionRegisterSnapshotShape.framePointer(isa: isa, words: registers)
    else { return nil }
    return unsafe ExceptionCapture.capture(
      isa: isa,
      kind: kind,
      faultingAddress: faultingAddress,
      interruptedPC: interruptedPC,
      framePointer: framePointer,
      registers: registers,
      backtraceStorage: backtraceStorage,
      readWord: readWord)
  }

  /// Project a pinned trap frame, capture its frame chain and route the
  /// resulting exception through the owning process lifecycle. The core
  /// lifecycle validates process liveness, token generation and running state
  /// before invoking the projection closure, so even kernel trap-frame
  /// projection and every user-frame read are ordered after execution
  /// ownership. Projection uses the admitted thread's ISA supplied by that
  /// lifecycle rather than caller preference, and the frame's thread-pointer
  /// evidence must name that same admitted thread before any output word is
  /// written. Malformed machine evidence becomes `.invalidExceptionEvidence`
  /// with `.captureNotAttempted`; valid evidence follows the ordinary lane
  /// order, handler outcome and crash termination composition exactly.
  ///
  /// `frame`, `registerStorage` and `backtraceStorage` must be pinned for the
  /// whole routing walk. `deliver` must copy any bytes it retains, and every
  /// callback must obey the core lifecycle's non-reentrancy contract.
  // Invariant: the input frame and both output storages are pinned caller
  // allocations. `captureEvidence` runs inside the lifecycle's serialized
  // mutation only after ownership validation; projection validates the frame
  // before mutation and before any user memory read.
  @_semantics("tarwin.context.any")
  @unsafe public static func captureAndDeliver(
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionCaptureDelivery {
    // The channel-only form is lane-typed capture delivery with the lane
    // evidence dropped; zero subject koids never leave this adapter.
    unsafe captureAndDeliverLanes(
      lifecycle: &lifecycle,
      faulting: token,
      kind: kind,
      faultingAddress: faultingAddress,
      frame: frame,
      x64FSBase: x64FSBase,
      registerStorage: registerStorage,
      backtraceStorage: backtraceStorage,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: 0,
      processKoid: 0,
      resources: resources,
      readWord: readWord,
      sendCrashReport: sendCrashReport,
      deliver: { channel, _, laneMessage in deliver(channel, laneMessage) },
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint)
  }

  /// Project, capture and route one synchronous fault with the public lane
  /// facts of each routing attempt reaching `deliver`. The projection and
  /// capture contract is exactly the channel-only form's; `threadKoid` and
  /// `processKoid` are the object owner's nonzero faulting-object identities
  /// a canonical `TarwinException/offer` names, while ancestor job subjects
  /// are streamed from the job table by the core routing walk.
  @_semantics("tarwin.context.any")
  @unsafe public static func captureAndDeliverLanes(
    lifecycle: inout ProcessExecutionLifecycle,
    faulting token: ThreadExecutionToken,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    registerStorage: UnsafeMutableBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    jobs: inout JobTable,
    systemCrashHandler: UInt64?,
    threadKoid: UInt64,
    processKoid: UInt64,
    resources: ProcessResourceSummary,
    readWord: (UInt64) -> UInt64?,
    sendCrashReport: (ExceptionMessage) -> Void = { _ in },
    deliver: (UInt64, ExceptionOfferLane, ExceptionMessage) -> ExceptionHandlerResult,
    recordCrashReport: (ExceptionMessage) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessExceptionCaptureDelivery {
    return unsafe lifecycle.captureAndDeliverExceptionLanes(
      faulting: token,
      jobs: &jobs,
      systemCrashHandler: systemCrashHandler,
      threadKoid: threadKoid,
      processKoid: processKoid,
      resources: resources,
      sendCrashReport: sendCrashReport,
      deliver: deliver,
      recordCrashReport: recordCrashReport,
      alreadyAtSafePoint: alreadyAtSafePoint,
      captureEvidence: { isa, admittedThreadPointer in
        // x64 FS base is the architectural thread-pointer value. Context
        // switch evidence and execution admission must name the same thread
        // control block; a mismatch is malformed machine evidence, not a
        // register image that may be routed.
        guard isa != .x64 || x64FSBase == admittedThreadPointer else { return nil }
        return unsafe capture(
          isa: isa,
          kind: kind,
          faultingAddress: faultingAddress,
          frame: frame,
          x64FSBase: x64FSBase,
          admittedThreadPointer: admittedThreadPointer,
          registerStorage: registerStorage,
          backtraceStorage: backtraceStorage,
          readWord: readWord)
      })
  }

  /// Project and then seal the borrowed words as an owned fixed snapshot.
  /// Returning nil has the same write-nothing behavior for the temporary
  /// output; no partially formed snapshot escapes.
  // Invariant: `frame` and `output` obey `project`'s pinned-storage contract.
  @_semantics("tarwin.context.any")
  @unsafe public static func snapshot(
    isa: TaskISA,
    frame: UnsafeRawBufferPointer,
    x64FSBase: UInt64 = 0,
    using output: UnsafeMutableBufferPointer<UInt64>
  ) -> ExceptionRegisterSnapshot? {
    guard unsafe project(isa: isa, frame: frame, x64FSBase: x64FSBase, into: output)
    else { return nil }
    return unsafe ExceptionRegisterSnapshot(
      isa: isa,
      words: UnsafeBufferPointer(start: output.baseAddress, count: output.count))
  }
}
