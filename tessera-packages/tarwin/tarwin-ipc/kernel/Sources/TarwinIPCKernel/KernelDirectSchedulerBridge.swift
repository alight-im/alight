import TarwinIPCChannels
import TarwinSched
import TarwinSchedKernel

// The kernel scheduler's direct-operation CPU is the production
// implementation of the IPC boundary's direct switch (Tarwin §16.4): the
// operations and tokens have the same meanings, but tarwin-sched is a lower
// layer and cannot name this protocol. Stating the conformance here keeps a
// composing kernel from duplicating the scheduler's audited transition in
// adaptor code. The only witness that is not already spelled the same is
// the fused reply-and-wait: the scheduler's `replyAndWait` returns its own
// result type, which is converted case-for-case into the IPC boundary's.
extension KernelDirectCPU: @retroactive DirectSwitchCPU {
  /// Convert the production scheduler's fused reply-and-wait outcome into
  /// the IPC boundary's result. Every other requirement is witnessed by the
  /// operation of the same name on `KernelDirectCPU`.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWaitResult(
    _ loan: Donation, now: UInt64, deliver: () -> Bool
  ) -> DirectSwitchReplyWait<Receiver> {
    kernelDirectReplyWait(replyAndWait(loan, now: now, deliver: deliver))
  }
}

/// The case-for-case conversion at the composition edge. It is separate
/// from the conformance so tests can exercise it without standing up a
/// processor; the operation producing `outcome` is tested with the
/// production scheduler.
@_semantics("tarwin.context.any")
func kernelDirectReplyWait(
  _ outcome: BootstrapCPU.ReplyWait
) -> DirectSwitchReplyWait<BootstrapCPU.Receiver> {
  switch outcome {
  case .failed:
    return .failed
  case .replied:
    return .replied
  case .parked(let receiver):
    return .parked(receiver)
  }
}

extension KernelScheduler {
  /// `ServiceCallMachine.onCPU` over the production scheduler's direct
  /// operation. `.max` is IPC's no-deadline word and arms no timer. A finite
  /// deadline uses the scheduler's ordinary tolerance choice for the
  /// caller's class. The body receives the processor index in the unsigned
  /// shape the IPC machine boundary uses.
  ///
  /// `direct` refuses only when the composition enters it nested, asks for
  /// a timed wait from idle, or gives a processor too few timer slots for
  /// its threads. All three break the kernel composition's invariant, so
  /// they are the scheduler's timer-refusal fault rather than an IPC error.
  @_semantics("tarwin.context.any")
  public func serviceOnCPU<R>(
    deadline: UInt64, _ body: (inout KernelDirectCPU<Platform>, UInt32) -> R
  ) -> (R, ServiceResume) {
    let outcome = direct(deadline: deadline == .max ? nil : deadline) { queue in
      body(&queue, UInt32(queue.cpu))
    }
    guard let (result, end) = outcome else { Platform.fault(.timerRefused) }
    return (result, kernelServiceResume(end))
  }
}

/// Why a thread returned from the scheduler's direct operation, as IPC's
/// service machine reports it.
@_semantics("tarwin.context.any")
func kernelServiceResume(_ end: KernelDirectEnd) -> ServiceResume {
  switch end {
  case .resumed:
    return .resumed
  case .deadline:
    return .timeout
  case .cancelled:
    return .cancelled
  }
}
