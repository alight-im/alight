/// Register, backtrace and faulting-address evidence of one fatal backing
/// failure. Unlike `ExceptionMessage`, this evidence carries no
/// synchronous-fault kind: backing failure is terminal memory evidence even
/// when the mapping and access rights were valid. The register vector is
/// already owned fixed storage typed by ISA; the backtrace borrows pinned
/// capture storage for the termination composition, so channel senders and
/// crash recorders must copy any backtrace words they retain.
public struct BackingFailureEvidence {
  public let faultingAddress: UInt64
  public let registers: PublicCrashRegisterVector
  public let backtrace: UnsafeBufferPointer<UInt64>

  public init(
    faultingAddress: UInt64,
    registers: PublicCrashRegisterVector,
    backtrace: UnsafeBufferPointer<UInt64>
  ) {
    self.faultingAddress = faultingAddress
    self.registers = registers
    self.backtrace = backtrace
  }

  /// Construct evidence by projecting a kernel diagnostic snapshot where that
  /// projection contains the whole public debugger layout. x64 backing-failure
  /// producers must instead pass the architecture crash collector's public
  /// vector to the initializer above; equal width is not order equality.
  public init?(
    projectingDiagnostic isa: TaskISA,
    faultingAddress: UInt64,
    diagnosticRegisters: UnsafeBufferPointer<UInt64>,
    backtrace: UnsafeBufferPointer<UInt64>
  ) {
    guard let vector = PublicCrashRegisterVector(
      projectingDiagnostic: isa, words: diagnosticRegisters)
    else { return nil }
    self.init(faultingAddress: faultingAddress, registers: vector, backtrace: backtrace)
  }
}

/// Final outcome of terminal backing-failure delivery. Backing failures do not
/// enter exception lanes: no handler can repair a pager, signature,
/// decompression or swap failure by resuming the thread, and treating one as
/// an unhandled synchronous fault would erase the distinction LibTessera's
/// crash report requires.
public enum ProcessBackingFailureTerminationOutcome: Equatable, Sendable {
  /// The process reporter and system crash-record edges ran in that order,
  /// then backing-failure crash won the process death claim.
  case processTerminated(
    effects: ProcessTerminationEffects,
    sweep: ThreadStopSweep,
    crashReportRecorded: Bool
  )
  /// Process death was claimed before the memory owner delivered this
  /// terminal evidence.
  case processAlreadyTerminated
  /// The generationed token does not name the execution slot that trapped.
  case invalidToken
  /// The token is live but not running. Suspended, stopping and ended threads
  /// cannot newly produce a backing-failure trap at this boundary.
  case invalidFaultingState
  /// The typed public register vector does not belong to the faulting
  /// thread's admitted ISA.
  case invalidEvidence
  /// Serialized state changed in a way this composition proves impossible.
  case inconsistentTerminationState
}

extension ProcessExecutionLifecycle {
  /// Terminate a process for memory-owner-proved backing failure. The memory
  /// owner has already resolved demand paging and excluded unmapped-access,
  /// permission, tag-check and guard meaning; this composition must not route
  /// the evidence through exception lanes or rewrite it as one of those user
  /// faults. Reporter and system crash-record edges run before the death
  /// claim in the same order as an unhandled synchronous exception, but the
  /// cause they encode is `memoryError` and the termination code is zero
  /// because backing-failure termination has no TIR runtime diagnostic.
  ///
  /// The faulting thread is already stopped at the backing-failure boundary, so
  /// it is safe-point evidence in the death sweep just as it is for an
  /// unhandled synchronous fault. Every callback must not reenter this
  /// lifecycle and must copy evidence it retains.
  public mutating func terminateForBackingFailure(
    _ evidence: BackingFailureEvidence,
    faulting token: ThreadExecutionToken,
    resources: ProcessResourceSummary,
    jobs: inout JobTable,
    sendCrashReport: (BackingFailureEvidence) -> Void = { _ in },
    recordCrashReport: (BackingFailureEvidence) -> Bool,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> ProcessBackingFailureTerminationOutcome {
    guard !isTerminated else { return .processAlreadyTerminated }
    guard let snapshot = threadSnapshot(of: token) else { return .invalidToken }
    guard snapshot.phase == .running else { return .invalidFaultingState }
    guard evidence.registers.isa == snapshot.isa else { return .invalidEvidence }

    sendCrashReport(evidence)
    let crashReportRecorded = recordCrashReport(evidence)
    let claim = terminate(
      .crashed,
      terminationCode: 0,
      resources: resources,
      jobs: &jobs,
      alreadyAtSafePoint: { candidate in
        candidate == token || alreadyAtSafePoint(candidate)
      })
    switch claim {
    case .claimed(let effects, let sweep):
      return .processTerminated(
        effects: effects, sweep: sweep,
        crashReportRecorded: crashReportRecorded)
    case .alreadyTerminated, .unauthorized, .invalidCause,
      .inconsistentProcessMembership, .inconsistentRealtimeAccounting:
      return .inconsistentTerminationState
    }
  }
}
