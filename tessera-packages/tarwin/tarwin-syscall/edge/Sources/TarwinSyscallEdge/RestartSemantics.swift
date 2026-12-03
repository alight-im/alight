import KCore
import TarwinABI
import TarwinSyscall
import TarwinSyscallExact

/// How a call uses time and effects after its arguments have been validated.
/// The shapes are part of the conformance oracle: an asynchronous submission
/// must commit at most once before returning, a blocking call completes
/// exactly once, and a terminal call never resumes the caller after success.
public enum SyscallExecutionShape: Equatable, Sendable {
  case unassigned
  case synchronousNonblocking
  case asynchronousSubmission
  case blocking
  case terminalCaller
}

/// The public calls marked asynchronous in LibTessera's index, plus the
/// private blocking and terminal calls of Tarwin sections 10-11. Private
/// calls not named here are synchronous nonblocking operations unless their
/// own package documents otherwise.
public func syscallExecutionShape(of number: UInt64) -> SyscallExecutionShape {
  guard TarwinCall.isAssigned(number) else { return .unassigned }
  switch number {
  case TarwinCall.objectWaitAsync,
    TarwinCall.timerSet, TarwinCall.timerSetPeriodic,
    TarwinCall.channelCall,
    TarwinCall.processLaunch,
    TarwinCall.nodeLookup, TarwinCall.nodeList, TarwinCall.nodeCreate,
    TarwinCall.nodeDelete, TarwinCall.nodeRename, TarwinCall.nodeInfo,
    TarwinCall.nodeSetAttributes, TarwinCall.nodeDisplayPath,
    TarwinCall.sharedContainerOpen,
    TarwinCall.fileOpen, TarwinCall.fileRead, TarwinCall.fileWrite,
    TarwinCall.fileReadMemory, TarwinCall.fileWriteMemory, TarwinCall.fileSync,
    TarwinCall.fileResize, TarwinCall.fileAllocate, TarwinCall.fileClone,
    TarwinCall.fileLock,
    TarwinCall.grantRequest, TarwinCall.pickerPresent, TarwinCall.grantRestore,
    TarwinCall.grantRelease, TarwinCall.grantList, TarwinCall.grantInfo,
    TarwinCall.authorizationRequest, TarwinCall.settingsRedirect,
    TarwinCall.endpointAccept, TarwinCall.endpointConnect, TarwinCall.endpointSend,
    TarwinCall.endpointReceive, TarwinCall.endpointSendTo, TarwinCall.endpointReceiveFrom,
    TarwinCall.endpointSendMany, TarwinCall.endpointReceiveMany,
    TarwinCall.deviceList,
    TarwinCall.streamOpen, TarwinCall.streamEnqueue, TarwinCall.streamStart,
    TarwinCall.streamStop, TarwinCall.streamFlush, TarwinCall.streamReconfigure,
    TarwinCall.streamControl,
    TarwinCall.wakeLockAcquire, TarwinCall.powerScheduleWake:
    return .asynchronousSubmission

  case TarwinCall.portWait, TarwinCall.threadSleep,
    TarwinCall.syncWait32, TarwinCall.syncWait64,
    TarwinCall.objectWait, TarwinCall.portEnter, TarwinCall.serviceReceive,
    TarwinCall.virtualCpuRun, TarwinCall.fenceWait:
    return .blocking

  case TarwinCall.processExit, TarwinCall.threadExit:
    return .terminalCaller

  default:
    return .synchronousNonblocking
  }
}

/// `Channel.call` is one call number with two forms (IP-056): a handle name
/// is never zero, so a zero port word — the eleventh argument — selects the
/// blocking form and anything else the asynchronous submission. The
/// number-only classification above answers for the asynchronous form, the
/// only shape the number alone can imply; conformance evidence for the call
/// is scored through this operand-aware resolution instead.
public func syscallChannelCallShape(port: UInt64) -> SyscallExecutionShape {
  port == 0 ? .blocking : .asynchronousSubmission
}

/// Events outside the call's own object that can race its sleep. A job freeze
/// is deliberately not cancellation: section 11.1 stops a thread at its next
/// return to user space, so a thread already parked in the kernel remains
/// parked and the freeze gate is applied when a completion eventually returns.
public enum SyscallExternalEvent: Equatable, Sendable {
  case freeze
  case terminateThread
  case terminateProcess
  case explicitCancel
  case deadline
  case objectCompletion
  case spuriousSchedulerWake
}

public enum SyscallRestartDisposition: Equatable, Sendable {
  case remainParked
  case revalidateCondition
  case finishWithOperationResult
  case finishTimeout
  case finishCancelled
  case terminateNoResult
  case notApplicable
}

/// The conservative restart/cancellation fallback for a blocking syscall
/// whose primitive kind is not known. New conformance code uses
/// `syscallBlockingRestartDisposition(primitive:event:)`, which is exact;
/// this shape-only rule never invents a cancellation outcome it cannot prove
/// the primitive admits. A scheduler-defined spurious wake conservatively
/// causes revalidation, and termination has no user-visible error because the
/// calling thread never resumes.
public func syscallRestartDisposition(
  shape: SyscallExecutionShape, event: SyscallExternalEvent
) -> SyscallRestartDisposition {
  guard shape == .blocking else { return .notApplicable }
  switch event {
  case .freeze:
    return .remainParked
  case .terminateThread, .terminateProcess:
    return .terminateNoResult
  case .explicitCancel:
    return .notApplicable
  case .deadline:
    return .finishTimeout
  case .objectCompletion:
    return .finishWithOperationResult
  case .spuriousSchedulerWake:
    return .revalidateCondition
  }
}

/// The end state of one parked syscall. The numeric values are private to
/// this fixed-storage token; the wire-visible errors are produced only by
/// `syscallParkResolution`.
public enum SyscallParkEnd: UInt64, Equatable, Sendable {
  case pending = 0
  case completed = 1
  case timeout = 2
  case cancelled = 3
  case terminated = 4
}

public enum SyscallParkResolution {
  case pending
  case operationResult(CallResult)
  case error(CallResult)
  case terminateNoResult
}

/// Map an exactly-once park end onto the syscall result edge. Timeout and
/// Cancelled are kernel errors with zero detail; termination has no result at
/// all because the caller is not resumed. A completed operation supplies its
/// own result, written and ordered by the winning completer before it claimed
/// the token.
public func syscallParkResolution(
  _ end: SyscallParkEnd, operationResult: CallResult = CallResult()
) -> SyscallParkResolution {
  switch end {
  case .pending:
    .pending
  case .completed:
    .operationResult(operationResult)
  case .timeout:
    .error(kernelErrorResult(.timeout))
  case .cancelled:
    .error(kernelErrorResult(.cancelled))
  case .terminated:
    .terminateNoResult
  }
}

/// Fixed-storage exactly-once completion state for a restartable or blocking
/// syscall. Completion, timeout, cancellation and termination can race on
/// different CPUs; only the first seq-cst transition out of `.pending` wins.
/// The winner owns cleanup and publication of the operation-specific result.
/// Losers perform no user-visible write and cannot complete the call twice.
///
/// The token has no reset operation. Reusing one after an end state would be
/// an ABA hazard for a thread already committed to the old wait epoch; a new
/// wait uses new fixed storage.
public struct SyscallParkToken: ~Copyable {
  private let state = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// Claim the single terminal transition. Returns true exactly for the
  /// winner. `pending` is never a valid terminal claim.
  @_semantics("tarwin.context.any")
  public borrowing func claim(_ end: SyscallParkEnd) -> Bool {
    guard end != .pending else { return false }
    return state.compareExchangeSeqCst(expected: 0, desired: end.rawValue).exchanged
  }

  @_semantics("tarwin.context.any")
  public borrowing func end() -> SyscallParkEnd {
    SyscallParkEnd(rawValue: state.loadSeqCst()) ?? .pending
  }

  @_semantics("tarwin.context.any")
  public borrowing func isPending() -> Bool {
    end() == .pending
  }
}
