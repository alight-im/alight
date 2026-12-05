import TarwinABI
import TarwinSyscall
import TarwinSyscallExact

/// The admission decision before a thread is put on a wait queue. Poll and
/// already-expired finite deadlines finish without publishing a waiter;
/// `UInt64.max` is LibTessera's infinite deadline and never expires.
public enum SyscallDeadlineAdmission: Equatable, Sendable {
  case expired
  case park
  case parkForever
}

/// Decide whether a deadline admits parking. The exact instant is expired:
/// "deadline passes" admits no ordering in which a thread that first examines
/// it at that instant blocks and then has to be woken for the same instant.
public func syscallDeadlineAdmission(
  deadline: UInt64, now: UInt64
) -> SyscallDeadlineAdmission {
  if deadline == UInt64.max { return .parkForever }
  if deadline == 0 || now >= deadline { return .expired }
  return .park
}

/// The blocking primitive a call number denotes. This is deliberately more
/// precise than merely knowing that a call blocks: section 10 and LibTessera
/// give wait-on-address, sleeping, object/queue conditions and virtual-CPU
/// cancellation different externally visible restart edges.
public enum SyscallBlockingPrimitive: Equatable, Sendable {
  case threadSleep
  case waitOnAddress
  case portWait
  case objectWait
  case portEnter
  case serviceReceive
  case virtualCpuRun
  case fenceWait
  /// `Channel.call` in its blocking form: the port word is zero, so the
  /// caller parks for the reply, its deadline, cancellation or the peer's
  /// close instead of completing on a port (IP-056).
  case channelCall
}

/// `Channel.call` is one call number with two forms chosen by its port word
/// (IP-056): a handle name is never zero, so a zero port word selects the
/// blocking form and anything else the asynchronous one. The blocking
/// primitive is therefore operand-selected and cannot come from the
/// number-only table below; the asynchronous form has no blocking primitive
/// because the call returns once the submission is taken on.
public func syscallChannelCallPrimitive(port: UInt64) -> SyscallBlockingPrimitive? {
  port == 0 ? .channelCall : nil
}

public func syscallBlockingPrimitive(of number: UInt64) -> SyscallBlockingPrimitive? {
  switch number {
  case TarwinCall.threadSleep:
    .threadSleep
  case TarwinCall.syncWait32, TarwinCall.syncWait64:
    .waitOnAddress
  case TarwinCall.portWait:
    .portWait
  case TarwinCall.objectWait:
    .objectWait
  case TarwinCall.portEnter:
    .portEnter
  case TarwinCall.serviceReceive:
    .serviceReceive
  case TarwinCall.virtualCpuRun:
    .virtualCpuRun
  case TarwinCall.fenceWait:
    .fenceWait
  default:
    nil
  }
}

/// The exact action a restartable primitive takes for an external event.
/// `finishCancelledRun` is not the `Cancelled` error: section 23.3 makes a
/// cancelled virtual-CPU run one kind of successful `Exit` result.
public enum SyscallBlockingAction: Equatable, Sendable {
  case remainParked
  case revalidateDeadline
  case revalidateCondition
  case finishSuccess
  case finishWithOperationResult
  case finishCancelledRun
  case finishCancelled
  case finishTimeout
  case terminateNoResult
  case notApplicable
}

/// Kind-aware restart edges. There is no generic "interrupted" result: no
/// signal exists to interrupt a call. Freeze never rewrites the operation.
/// A spurious wake of wait-on-address is allowed to be user-visible (the
/// caller loops), while sleeps and object/queue waits revalidate the reason
/// they were parked. Cancellation is not invented for primitives whose
/// contract defines no cancellation source.
public func syscallBlockingRestartDisposition(
  primitive: SyscallBlockingPrimitive, event: SyscallExternalEvent
) -> SyscallBlockingAction {
  switch event {
  case .freeze:
    return .remainParked
  case .terminateThread, .terminateProcess:
    return .terminateNoResult
  case .objectCompletion:
    return primitive == .threadSleep ? .notApplicable : .finishWithOperationResult
  case .deadline:
    return primitive == .threadSleep ? .finishSuccess : .finishTimeout
  case .spuriousSchedulerWake:
    switch primitive {
    case .threadSleep:
      return .revalidateDeadline
    case .waitOnAddress:
      return .finishSuccess
    default:
      return .revalidateCondition
    }
  case .explicitCancel:
    switch primitive {
    case .virtualCpuRun:
      return .finishCancelledRun
    case .fenceWait, .channelCall:
      // A blocking Channel.call's own contract ends the wait on
      // cancellation (IP-050, IP-056): the reply is still looked for first,
      // so only a cancellation that finds no reply completes as Cancelled.
      return .finishCancelled
    default:
      return .notApplicable
    }
  }
}

/// Admission of `Thread.sleep`. Reaching the deadline is success, including
/// an already expired finite deadline; timeout is not part of this call's
/// completion contract.
public enum ThreadSleepAdmission: Equatable, Sendable {
  case successNow
  case park
  case parkForever
}

public func admitThreadSleep(deadline: UInt64, now: UInt64) -> ThreadSleepAdmission {
  switch syscallDeadlineAdmission(deadline: deadline, now: now) {
  case .expired: .successNow
  case .park: .park
  case .parkForever: .parkForever
  }
}

/// The width of a wait-on-address word. LibTessera requires natural
/// alignment; the access itself is an atomic user-memory operation of this
/// width in the architecture port.
public enum WaitOnAddressWidth: Equatable, Sendable {
  case bits32
  case bits64

  public var byteCount: UInt64 { self == .bits32 ? 4 : 8 }
  public var callNumber: UInt64 {
    self == .bits32 ? TarwinCall.syncWait32 : TarwinCall.syncWait64
  }
}

/// What the pre-park edge of `Sync.wait32`/`wait64` decided. The atomic
/// value comparison happens before the deadline is consulted: a mismatched
/// value is `BadState` even when the caller supplied an expired deadline.
public enum WaitOnAddressAdmission: Equatable, Sendable {
  case invalid(UserSpanRefusal)
  case mismatch
  case timeout
  case park
  case parkForever
}

public func admitWaitOnAddress(
  width: WaitOnAddressWidth,
  address: UInt64,
  userRange: Range<UInt64>,
  valueMatches: Bool,
  deadline: UInt64,
  now: UInt64
) -> WaitOnAddressAdmission {
  switch assessUserByteSpan(
    address: address, byteCount: width.byteCount, userRange: userRange,
    alignment: width.byteCount)
  {
  case .refused(let refusal):
    return .invalid(refusal)
  case .zeroLengthNoAccess:
    // Neither width is zero; this cannot describe user input. Treat it as a
    // malformed internal span rather than silently parking.
    return .invalid(.emptyUserRange)
  case .valid:
    break
  }
  guard valueMatches else { return .mismatch }
  switch syscallDeadlineAdmission(deadline: deadline, now: now) {
  case .expired:
    return .timeout
  case .park:
    return .park
  case .parkForever:
    return .parkForever
  }
}

/// The immediate kernel error of a wait-on-address admission that does not
/// park. All three errors are kernel errors with zero detail.
public func waitOnAddressImmediateError(
  _ admission: WaitOnAddressAdmission
) -> CallResult? {
  switch admission {
  case .invalid:
    return kernelErrorResult(.invalidArgument)
  case .mismatch:
    return kernelErrorResult(.badState)
  case .timeout:
    return kernelErrorResult(.timeout)
  case .park, .parkForever:
    return nil
  }
}
